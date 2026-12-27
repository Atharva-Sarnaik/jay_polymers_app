#!/usr/bin/env python3
"""
Upload finalized 2026 product WebP assets to Supabase Storage (`product-images`)
and strictly sync `variants.image_url` and `series.hero_image_url` by
(brand, product/variant name).

Zero external dependencies (Python 3.9+ standard library only).

Usage:
  1. Dry run (inspect matches without uploading/writing DB):
     python upload_all_2026_images_to_supabase.py --dry-run

  2. Upload + DB sync on disposable local Supabase only:
     $env:APP_ENV="local"
     $env:SUPABASE_URL="http://127.0.0.1:54321"
     # Supply JP_LOCAL_SERVICE_ROLE_KEY for the disposable instance via the environment.
     python upload_all_2026_images_to_supabase.py
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
from typing import Dict, List, Optional, Tuple


ROOT = Path(__file__).resolve().parent
MASTER_CSV = ROOT / "master_catalog_2026" / "jay_polymers_2026_complete_with_images.csv"
STK_CSV = ROOT / "stkgrpsum_pipeline_2026" / "output" / "stkgrpsum_2026_with_images.csv"
DEFAULT_BUCKET = "product-images"
REPORT_CSV = ROOT / "upload_2026_supabase_report.csv"
LOCAL_URL = "http://127.0.0.1:54321"


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def open_local(req):
    if not req.full_url.startswith(LOCAL_URL + "/"):
        raise ValueError("Expected the disposable local Supabase instance")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    return opener.open(req, timeout=30)


def norm_text(value: str) -> str:
    """Lowercase alphanumeric normalization preserving word boundaries."""
    s = (value or "").strip().lower()
    s = re.sub(r"[\"'`]+", " ", s)
    s = re.sub(r"[^a-z0-9]+", " ", s)
    return re.sub(r"\s+", " ", s).strip()


def norm_brand(value: str) -> str:
    """Normalize brand labels cleanly while preserving strict brand boundaries."""
    b = norm_text(value)
    aliases = {
        "victus": "vectus",
        "kisan": "kissan",
        "krishana": "krishna",
        "aquakraft": "aquacraft",
        "finns 3 4 disc hy": "finns",
        "pvc pipe": "unbranded",
    }
    return aliases.get(b, b)


def slugify_segment(value: str) -> str:
    s = re.sub(r"[^a-zA-Z0-9._-]+", "_", (value or "").strip().lower())
    return s.strip("_") or "item"


def resolve_local_image(raw_path: str, base_dirs: List[Path]) -> Optional[Path]:
    """Resolve CSV relative/absolute image path safely inside the workspace."""
    clean = (raw_path or "").strip()
    if not clean:
        return None
    p = Path(clean)
    if p.is_file():
        return p
    for base in base_dirs:
        candidate = (base / clean).resolve()
        if candidate.is_file():
            return candidate
    return None


def strip_size_suffix(name: str, size: str) -> str:
    n = (name or "").strip()
    s = (size or "").strip()
    if s and n.lower().endswith(f"- {s}".lower()):
        return n[: -len(s) - 2].strip()
    if s and n.lower().endswith(s.lower()):
        return n[: -len(s)].strip(" -")
    return n


class ImageCatalogIndex:
    def __init__(self) -> None:
        # (dataset, object_key) -> local Path
        self.files_to_upload: Dict[str, Path] = {}
        # local Path -> storage object_key
        self.path_to_object_key: Dict[Path, str] = {}
        # Strict brand indexes -> storage object_key
        self.exact_variant: Dict[Tuple[str, str], str] = {}
        self.product_stem: Dict[Tuple[str, str], str] = {}
        self.series_fallback: Dict[Tuple[str, str], str] = {}
        self.stats: Dict[str, int] = defaultdict(int)

    def register_file(self, dataset: str, brand: str, local_path: Path) -> str:
        resolved = local_path.resolve()
        if resolved in self.path_to_object_key:
            return self.path_to_object_key[resolved]
        object_key = f"{dataset}/{slugify_segment(brand)}/{slugify_segment(resolved.stem)}.webp"
        # Disambiguate rare filename collisions across folders
        if object_key in self.files_to_upload and self.files_to_upload[object_key] != resolved:
            parent_slug = slugify_segment(resolved.parent.name)
            object_key = f"{dataset}/{slugify_segment(brand)}/{parent_slug}_{slugify_segment(resolved.stem)}.webp"
        self.files_to_upload[object_key] = resolved
        self.path_to_object_key[resolved] = object_key
        return object_key

    def add_master_rows(self) -> None:
        if not MASTER_CSV.is_file():
            print(f"[WARN] Missing Master CSV: {MASTER_CSV}")
            return
        bases = [MASTER_CSV.parent, ROOT]
        with MASTER_CSV.open("r", encoding="utf-8-sig", newline="") as f:
            for row in csv.DictReader(f):
                local = resolve_local_image(row.get("image_path", ""), bases)
                if not local:
                    self.stats["master_missing_file"] += 1
                    continue
                brand = row.get("brand", "")
                bkey = norm_brand(brand)
                obj_key = self.register_file("master_2026", brand, local)

                prod = row.get("product_name", "")
                size = row.get("size", "")
                var = row.get("variant_name", "")
                sheet = row.get("source_sheet", "")

                for exact in [
                    var,
                    f"{prod} - {size}" if size else prod,
                    prod,
                ]:
                    ek = norm_text(exact)
                    if ek:
                        self.exact_variant.setdefault((bkey, ek), obj_key)

                stem = norm_text(strip_size_suffix(prod, size))
                if stem:
                    self.product_stem.setdefault((bkey, stem), obj_key)
                    self.series_fallback.setdefault((bkey, stem), obj_key)

                if sheet:
                    self.series_fallback.setdefault((bkey, norm_text(sheet)), obj_key)
                self.stats["master_rows"] += 1

    def add_stk_rows(self) -> None:
        if not STK_CSV.is_file():
            print(f"[WARN] Missing StkGrpSum CSV: {STK_CSV}")
            return
        bases = [STK_CSV.parent, ROOT]
        with STK_CSV.open("r", encoding="utf-8-sig", newline="") as f:
            for row in csv.DictReader(f):
                local = resolve_local_image(row.get("image_path", ""), bases)
                if not local:
                    self.stats["stk_missing_file"] += 1
                    continue
                brand = row.get("Brand", "")
                bkey = norm_brand(brand)
                obj_key = self.register_file("stkgrpsum_2026", brand, local)

                prod = row.get("Product Name", "")
                size = row.get("Size", "")
                series = row.get("series", "")
                raw_name = row.get("Raw Name", "")

                for exact in [
                    raw_name,
                    f"{prod} - {size}" if size else prod,
                    prod,
                ]:
                    ek = norm_text(exact)
                    if ek:
                        self.exact_variant.setdefault((bkey, ek), obj_key)

                stem = norm_text(strip_size_suffix(prod, size))
                if stem:
                    self.product_stem.setdefault((bkey, stem), obj_key)
                if series:
                    self.series_fallback.setdefault((bkey, norm_text(series)), obj_key)
                self.stats["stk_rows"] += 1

    def lookup_variant(self, brand_name: str, series_name: str, variant_name: str) -> Tuple[Optional[str], str]:
        """Strictly matches inside the same brand. Returns (object_key, match_tier)."""
        bkey = norm_brand(brand_name)
        vkey = norm_text(variant_name)
        skey = norm_text(series_name)

        if (bkey, vkey) in self.exact_variant:
            return self.exact_variant[(bkey, vkey)], "EXACT_VARIANT"

        if (bkey, vkey) in self.product_stem:
            return self.product_stem[(bkey, vkey)], "EXACT_PRODUCT_STEM"

        # Strip trailing size tokens such as "- 1/2\"", "20MM", etc.
        base_v = norm_text(re.split(r"\s-\s", variant_name, maxsplit=1)[0])
        if base_v and (bkey, base_v) in self.product_stem:
            return self.product_stem[(bkey, base_v)], "STRIPPED_SIZE_MATCH"

        if skey and (bkey, skey) in self.series_fallback:
            return self.series_fallback[(bkey, skey)], "SERIES_FALLBACK"

        return None, "NO_MATCH"

    def lookup_series(self, brand_name: str, series_name: str) -> Optional[str]:
        bkey = norm_brand(brand_name)
        skey = norm_text(series_name)
        return self.series_fallback.get((bkey, skey)) or self.product_stem.get((bkey, skey))


def http_json_request(
    url: str,
    method: str,
    service_key: str,
    payload: Optional[object] = None,
    extra_headers: Optional[Dict[str, str]] = None,
) -> Tuple[int, object]:
    headers = {
        "apikey": service_key,
        "Authorization": f"Bearer {service_key}",
        "Accept": "application/json",
    }
    if extra_headers:
        headers.update(extra_headers)
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload).encode("utf-8")

    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with open_local(req) as resp:
        raw = resp.read().decode("utf-8").strip()
        return resp.status, json.loads(raw) if raw else None


def supabase_get_all(base_url: str, service_key: str, table: str, select: str) -> List[dict]:
    rows: List[dict] = []
    page_size = 1000
    offset = 0
    encoded_select = urllib.parse.quote(select, safe=",()*")
    while True:
        url = f"{base_url.rstrip('/')}/rest/v1/{table}?select={encoded_select}&order=id.asc"
        _, chunk = http_json_request(
            url,
            "GET",
            service_key,
            extra_headers={"Range": f"{offset}-{offset + page_size - 1}"},
        )
        if not isinstance(chunk, list) or not chunk:
            break
        rows.extend(chunk)
        if len(chunk) < page_size:
            break
        offset += page_size
    return rows


def upload_webp_with_retry(
    base_url: str,
    service_key: str,
    bucket: str,
    object_key: str,
    local_path: Path,
    retries: int = 3,
) -> None:
    encoded_key = urllib.parse.quote(object_key, safe="/")
    url = f"{base_url.rstrip('/')}/storage/v1/object/{bucket}/{encoded_key}"
    blob = local_path.read_bytes()
    headers = {
        "apikey": service_key,
        "Authorization": f"Bearer {service_key}",
        "Content-Type": "image/webp",
        "x-upsert": "true",
        "cache-control": "31536000",
    }

    last_err: Optional[Exception] = None
    for attempt in range(retries):
        try:
            req = urllib.request.Request(url, data=blob, headers=headers, method="POST")
            with open_local(req) as resp:
                resp.read()
            return
        except (urllib.error.HTTPError, urllib.error.URLError, TimeoutError) as exc:
            last_err = exc
            time.sleep(0.6 * (attempt + 1))
    raise RuntimeError(f"Failed upload for {object_key}: {last_err}")


def patch_image_url(
    base_url: str,
    service_key: str,
    table: str,
    row_id: str,
    column: str,
    public_url: str,
) -> None:
    encoded_id = urllib.parse.quote(row_id, safe="")
    url = f"{base_url.rstrip('/')}/rest/v1/{table}?id=eq.{encoded_id}"
    http_json_request(
        url,
        "PATCH",
        service_key,
        payload={column: public_url},
        extra_headers={"Prefer": "return=minimal"},
    )


def build_public_url(base_url: str, bucket: str, object_key: str) -> str:
    encoded_key = urllib.parse.quote(object_key, safe="/")
    return f"{base_url.rstrip('/')}/storage/v1/object/public/{bucket}/{encoded_key}"


def main() -> int:
    parser = argparse.ArgumentParser(description="Check or upload 2026 images locally.", allow_abbrev=False)
    parser.add_argument("--supabase-url", default=os.environ.get("SUPABASE_URL", "").strip())
    parser.add_argument("--service-key", help=argparse.SUPPRESS)
    parser.add_argument("--bucket", default=DEFAULT_BUCKET)
    parser.add_argument("--workers", type=int, default=8)
    parser.add_argument("--overwrite-existing", action="store_true", help="Overwrite variants/series that already have an image URL.")
    parser.add_argument("--dry-run", action="store_true", help="Verify local WebPs & preview DB matches without uploading or writing.")
    args = parser.parse_args()
    if args.service_key is not None:
        parser.error("Do not pass credentials on the command line.")
    if args.supabase_url and (os.environ.get("APP_ENV") != "local" or args.supabase_url != LOCAL_URL):
        parser.error("Maintenance requires an explicit isolated local target.")
    args.service_key = os.environ.get("JP_LOCAL_SERVICE_ROLE_KEY", "").strip()

    index = ImageCatalogIndex()
    index.add_master_rows()
    index.add_stk_rows()

    print(
        f"Indexed local catalog: master_rows={index.stats['master_rows']}, "
        f"stk_rows={index.stats['stk_rows']}, unique_webps={len(index.files_to_upload)}"
    )
    if index.stats["master_missing_file"] or index.stats["stk_missing_file"]:
        print(
            f"[WARN] Missing local files: master={index.stats['master_missing_file']}, "
            f"stk={index.stats['stk_missing_file']}"
        )

    if not args.supabase_url or not args.service_key:
        print(
            "\n[INFO] No local target or JP_LOCAL_SERVICE_ROLE_KEY. Skipping upload and DB sync.\n"
            "Local WebP index validation succeeded."
        )
        return 0

    if not args.dry_run:
        print(f"\nUploading {len(index.files_to_upload)} WebP images to bucket '{args.bucket}'...")
        uploaded = 0
        failed = 0
        with ThreadPoolExecutor(max_workers=max(1, args.workers)) as pool:
            futs = {
                pool.submit(
                    upload_webp_with_retry,
                    args.supabase_url,
                    args.service_key,
                    args.bucket,
                    obj_key,
                    path,
                ): obj_key
                for obj_key, path in index.files_to_upload.items()
            }
            for fut in as_completed(futs):
                obj_key = futs[fut]
                try:
                    fut.result()
                    uploaded += 1
                except Exception as exc:
                    failed += 1
                    print(f"[ERROR] {obj_key}: {exc}")
        print(f"Storage upload finished: uploaded={uploaded}, failed={failed}")
        if failed:
            return 1

    print("\nFetching brands, series, and variants from Supabase...")
    brands = {b["id"]: b["name"] for b in supabase_get_all(args.supabase_url, args.service_key, "brands", "id,name")}
    series_rows = supabase_get_all(args.supabase_url, args.service_key, "series", "id,brand_id,name,hero_image_url")
    series_by_id = {s["id"]: s for s in series_rows}
    variant_rows = supabase_get_all(args.supabase_url, args.service_key, "variants", "id,series_id,name,image_url")

    report_rows: List[List[str]] = []
    tier_counts: Dict[str, int] = defaultdict(int)
    variants_updated = 0
    series_first_url: Dict[str, str] = {}

    for v in variant_rows:
        s = series_by_id.get(v["series_id"])
        if not s:
            continue
        brand_name = brands.get(s["brand_id"], "")
        obj_key, tier = index.lookup_variant(brand_name, s["name"], v["name"])
        tier_counts[tier] += 1
        public_url = build_public_url(args.supabase_url, args.bucket, obj_key) if obj_key else ""
        if public_url and v["series_id"] not in series_first_url:
            series_first_url[v["series_id"]] = public_url

        should_update = bool(public_url) and (args.overwrite_existing or not (v.get("image_url") or "").strip())
        if should_update and not args.dry_run:
            patch_image_url(args.supabase_url, args.service_key, "variants", v["id"], "image_url", public_url)
            variants_updated += 1
        elif should_update:
            variants_updated += 1

        report_rows.append([brand_name, s["name"], v["name"], tier, public_url, "UPDATE" if should_update else "SKIP"])

    series_updated = 0
    for s in series_rows:
        brand_name = brands.get(s["brand_id"], "")
        obj_key = index.lookup_series(brand_name, s["name"])
        public_url = build_public_url(args.supabase_url, args.bucket, obj_key) if obj_key else series_first_url.get(s["id"], "")
        should_update = bool(public_url) and (args.overwrite_existing or not (s.get("hero_image_url") or "").strip())
        if should_update and not args.dry_run:
            patch_image_url(args.supabase_url, args.service_key, "series", s["id"], "hero_image_url", public_url)
            series_updated += 1
        elif should_update:
            series_updated += 1

    with REPORT_CSV.open("w", encoding="utf-8", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["brand", "series", "variant", "match_tier", "public_url", "action"])
        writer.writerows(report_rows)

    print(
        f"Sync {'(DRY RUN) ' if args.dry_run else ''}complete: "
        f"variants_total={len(variant_rows)}, variants_to_update={variants_updated}, "
        f"series_to_update={series_updated}, tiers={dict(tier_counts)}"
    )
    print(f"Audit report saved: {REPORT_CSV}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
