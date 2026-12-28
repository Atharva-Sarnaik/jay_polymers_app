# Phase 8 — Catalog publication and bulk changes

[Migration 039](supabase/migrations/039_catalog_publication.sql) adds a catalog revision, publication previews, recorded changes and retirement. [The validation report](scripts/phase8/catalog_report.json) covers all 21 bundled CSV files.

## CSV format

Use UTF-8, a header row and comma-separated fields. Double-quote fields that contain commas, quotes or line breaks. Escape a quote within a quoted field by doubling it.

```csv
brand,series,sku,variant_name,size,unit,mrp,std_pkg_qty,box_pkg_qty,hsn_code,gst_rate_pct
Example Brand,Reducer Fittings,EX-09075,"Threaded tee, heavy duty",90x75mm,Nos,207.50,4,20,3917,18
```

Supply a verified SKU, brand, series, name, unit and positive MRP. The `product_name` and `Product Name` adapters support legacy headers. The app accepts an explicit fallback brand for files without a brand column. Brand values in a source column always take precedence. Blank or generic brands require review.

Optional package, GST, size and HSN fields preserve existing settings on update. For additions, package counts default to one, and omitted GST uses the saved business default. `source_file` and `original_name` are accepted provenance fields. The preview records the selected filename, adapter version, original fields and CSV record number. Existing products without a verified SKU can be assigned one in the editor before import. Existing SKUs keep their identity, series and unit. Resolve conflicting historical brand or series identities before publishing.

Open **Review catalog CSV** from the admin area. Inspect row errors, additions, changes and unchanged products. When the file passes validation, confirm the preview to publish its complete set in one transaction. A catalog change requires a fresh preview. Reimporting identical confirmed records produces zero product changes.

## Findings from the bundled files

| Source | Validation results |
| --- | --- |
| Consolidated inventory | 1,315 records, 22 source brand values and five zero prices. Generic entries require classification. |
| Final Kisan file | Records 909 and 912 list ₹207.50 and ₹281.50 for the same threaded reducer tee. Both remain flagged for business review. |
| Older Kisan file | 936 blank series and 189 distinct keys with conflicting prices. |
| Master inventory | 5,280 zero prices. |

Supplier rows require verified prices, units and SKU assignments before publication. An administrator can approve an intentionally free item in the variant editor by entering a reason. Migration 039 marks existing zero-price variants inactive for review.

## Pricing, search and retirement

Single-item, series and bulk pricing actions share the same preview and publication commands. Confirmation binds the exact active IDs, scope, values and revision. The server records the effective time and author. Catalog search matches names, brands, series, SKU and specs in pages of 50, ordered by brand, series, product and ID.

Archive a brand, series or product to remove its variants from new orders. Its IDs, Tally mappings, historic prices, order lines and PDFs are retained. The audit records the actor, time and before and after data. Cancel an unpublished preview by discarding it. Apply a reviewed compensating change to correct a published catalog.

## Supported maintenance and verification

Run the dry run from the app directory with the normal Flutter dependencies installed.

```powershell
Set-Location jay_polymers_app
dart tool/catalog_review.dart --dry-run --root ..
flutter test --no-pub --dart-define-from-file=config/test.example.json
flutter analyze --no-pub --no-fatal-infos
```

The dry run reads only local files. Its root selects the input directory. Use the app's authorized admin session for audited imports into the selected environment. Older catalog rewrite and direct-upload entry points now exit with a retirement message. Historic sample credentials require verification through authorized account administration.

From the repository root, run the disposable PostgreSQL harness with `python scripts/phase6/verify_phase6.py --pg-bin <postgres-bin>`. It runs the Phase 8 checks after creating Phase 6 orders and applying the Phase 7 tests. It covers mixed brands, atomic publication, concurrent retries, conflicting and stale previews, transactional spec changes, a 1,100-row import with a zero-change reimport, 1,431-product updates, deterministic pagination, and preservation of sold products and issued documents.
