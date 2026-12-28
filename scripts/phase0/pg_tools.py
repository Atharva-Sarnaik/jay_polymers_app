"""Cross-platform PostgreSQL CLI executable resolution for verification scripts."""
from __future__ import annotations

import os
from pathlib import Path
from typing import Iterable


DEFAULT_PG_TOOLS = ('initdb', 'pg_ctl', 'psql')


def pg_executable_name(tool: str, platform_name: str | None = None) -> str:
    """Return the platform-appropriate PostgreSQL binary filename."""
    clean = tool.strip()
    if not clean or '/' in clean or '\\' in clean:
        raise ValueError(f'Invalid PostgreSQL tool name: {tool!r}')
    if clean.lower().endswith('.exe'):
        clean = clean[:-4]
    plat = os.name if platform_name is None else platform_name.lower()
    if plat in ('nt', 'win32', 'windows'):
        return f'{clean}.exe'
    return clean


def resolve_pg_tool(
    bin_dir: Path | str,
    tool: str,
    *,
    platform_name: str | None = None,
    check_exists: bool = True,
) -> Path:
    """Resolve a PostgreSQL executable inside ``bin_dir`` cleanly across OSes."""
    directory = Path(bin_dir)
    if check_exists and not directory.is_dir():
        raise FileNotFoundError(
            f'PostgreSQL bin directory does not exist: {directory}. Pass a valid --pg-bin path.'
        )
    candidate = directory / pg_executable_name(tool, platform_name=platform_name)
    if check_exists and not candidate.is_file():
        raise FileNotFoundError(
            f'Required PostgreSQL executable not found: {candidate}. '
            f'Ensure PostgreSQL server utilities (initdb, pg_ctl, psql) are installed in {directory}.'
        )
    return candidate


def verify_pg_tools(
    bin_dir: Path | str,
    tools: Iterable[str] = DEFAULT_PG_TOOLS,
    *,
    platform_name: str | None = None,
) -> dict[str, Path]:
    """Validate that all required PostgreSQL tools exist inside ``bin_dir``."""
    directory = Path(bin_dir)
    if not directory.is_dir():
        raise FileNotFoundError(
            f'PostgreSQL bin directory does not exist: {directory}. Pass a valid --pg-bin path.'
        )
    resolved: dict[str, Path] = {}
    missing: list[Path] = []
    for tool in tools:
        path = resolve_pg_tool(
            directory,
            tool,
            platform_name=platform_name,
            check_exists=False,
        )
        if not path.is_file():
            missing.append(path)
        else:
            resolved[tool] = path
    if missing:
        names = ', '.join(p.name for p in missing)
        raise FileNotFoundError(
            f'Missing required PostgreSQL executable(s) in {directory}: {names}. '
            'Verify PostgreSQL server binaries are installed.'
        )
    return resolved


def pg_ctl_start_options(port: str | int, platform_name: str | None = None) -> str:
    """Return loopback-only pg_ctl -o options safe for Windows and Unix."""
    plat = os.name if platform_name is None else platform_name.lower()
    opts = f'-h 127.0.0.1 -p {port}'
    if plat not in ('nt', 'win32', 'windows'):
        opts += " -c unix_socket_directories=''"
    return opts
