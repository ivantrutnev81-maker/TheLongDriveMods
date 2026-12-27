"""Parameterized pack, verify, and GitHub Release publisher for any TLD Library mod.

Defaults to local build + verification WITHOUT publishing. Pass --publish to create
a GitHub Release and upload assets after inspecting the attachment list and target repo.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import struct
import subprocess
import sys
import zipfile
from pathlib import Path

from auth_check import github

SECRET_RE = re.compile(
    rb"(?i)(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|-----BEGIN [A-Z ]+PRIVATE KEY-----|C:\\Users\\[^\\\"\s]+)"
)
GODOT_DEFAULT = Path(r"C:\Games\Godot_4.8\Godot_v4.8-stable_win64_console.exe")
PACK_GD = Path(__file__).resolve().with_name("pack.gd")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def verify_pck_v4(pck_bytes: bytes, mod_id: str) -> list[str]:
    """Mirror TLD Library valid_pack() checks in Python before publishing."""
    n = len(pck_bytes)
    assert 104 <= n <= 134217728, f"Invalid PCK size: {n}"
    assert pck_bytes[:4] == b"GDPC", "Not a GDPC PCK"
    ver, major, minor, _patch, flags = struct.unpack_from("<5I", pck_bytes, 4)
    assert ver == 4 and major == 4 and minor <= 8 and flags == 2, f"Bad PCK header: {(ver, major, minor, flags)}"
    base, dir_pos = struct.unpack_from("<2Q", pck_bytes, 24)
    assert base >= 96 and dir_pos >= base and dir_pos <= n - 4, "Bad PCK offsets"
    (count,) = struct.unpack_from("<I", pck_bytes, dir_pos)
    assert 1 <= count <= 8192, f"Bad entry count: {count}"
    pos = dir_pos + 4
    paths: list[str] = []
    seen: set[str] = set()
    prefix = f"mods/{mod_id}/"
    for _ in range(count):
        (length,) = struct.unpack_from("<I", pck_bytes, pos)
        pos += 4
        raw_path = pck_bytes[pos : pos + length].decode("utf-8").rstrip("\x00")
        pos += length
        assert raw_path.startswith(prefix), f"Disallowed path outside {prefix}: {raw_path}"
        assert ".." not in raw_path and "\\" not in raw_path and ":" not in raw_path
        assert raw_path not in seen, f"Duplicate path: {raw_path}"
        seen.add(raw_path)
        offset, size = struct.unpack_from("<2Q", pck_bytes, pos)
        md5_stored = pck_bytes[pos + 16 : pos + 32]
        (eflags,) = struct.unpack_from("<I", pck_bytes, pos + 32)
        pos += 36
        assert eflags == 0 and 0 <= offset <= dir_pos - base and 0 <= size <= dir_pos - base - offset
        if size > 0:
            actual_md5 = hashlib.md5(pck_bytes[base + offset : base + offset + size]).digest()
            assert actual_md5 == md5_stored, f"MD5 mismatch for {raw_path}"
        paths.append(raw_path)
    assert f"mods/{mod_id}/boot.gd" in seen, f"Missing mods/{mod_id}/boot.gd"
    return paths


def verify_zip_strict(zip_bytes: bytes, mod_id: str, version: str) -> tuple[dict, bytes]:
    """Mirror TLD Library zip_ok() checks strictly (2 root files, no comment)."""
    assert len(zip_bytes) <= 134217728
    assert zip_bytes[-22:-18] == b"PK\x05\x06", "ZIP must have zero comment (EOCD at end-22)"
    with zipfile.ZipFile(Path_or_bytes(zip_bytes)) as z:
        assert z.testzip() is None
        names = z.namelist()
        assert len(names) == 2 and "mod.json" in names, f"Expected strictly [mod.json, <pck>], got {names}"
        assert all("/" not in nm and "\\" not in nm for nm in names)
        manifest = json.loads(z.read("mod.json").decode("utf-8"))
        assert manifest["id"] == mod_id and manifest["version"] == version
        assert manifest["entry_script"] == f"res://mods/{mod_id}/boot.gd"
        pck_name = manifest["entry_pck"]
        assert pck_name in names
        pck_bytes = z.read(pck_name)
        assert sha256_bytes(pck_bytes) == manifest["sha256"]
        verify_pck_v4(pck_bytes, mod_id)
        return manifest, pck_bytes


def Path_or_bytes(b: bytes):
    import io
    return io.BytesIO(b)


def scan_sources(src_dir: Path) -> None:
    for f in src_dir.rglob("*"):
        if not f.is_file() or f.name.startswith(".") or "__pycache__" in f.parts:
            continue
        if f.suffix.lower() in (".gd", ".json", ".md", ".txt", ".py", ".cs", ".cfg", ".ps1"):
            m = SECRET_RE.search(f.read_bytes())
            assert m is None, f"Blocked sensitive pattern in {f}: {m.group(0)!r}"


def build_and_verify(args: argparse.Namespace) -> tuple[Path, Path, Path, dict]:
    src_dir = Path(args.src_dir).resolve()
    out_dir = Path(args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    scan_sources(src_dir)

    pck_path = out_dir / "mod.pck"
    if args.existing_pck:
        pck_path.write_bytes(Path(args.existing_pck).resolve().read_bytes())
    else:
        cmd = [str(args.godot), "--headless", "--script", str(PACK_GD), "--", args.id, str(src_dir), str(pck_path)]
        r = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
        print(r.stdout.strip())
        if r.returncode != 0:
            print(r.stderr, file=sys.stderr)
            raise SystemExit(r.returncode)

    pck_bytes = pck_path.read_bytes()
    pck_entries = verify_pck_v4(pck_bytes, args.id)
    pck_sha = sha256_bytes(pck_bytes)

    manifest = {
        "id": args.id,
        "name": args.name,
        "version": args.version,
        "min_game_version": args.min_game_version,
        "entry_pck": "mod.pck",
        "entry_script": f"res://mods/{args.id}/boot.gd",
        "dependencies": args.dependencies,
        "sha256": pck_sha,
    }
    manifest_path = out_dir / "mod.json"
    manifest_bytes = (json.dumps(manifest, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
    manifest_path.write_bytes(manifest_bytes)

    zip_path = out_dir / f"{args.id}-{args.version}.zip"
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_STORED) as z:
        z.writestr(zipfile.ZipInfo("mod.json"), manifest_bytes)
        z.writestr(zipfile.ZipInfo("mod.pck"), pck_bytes)

    zip_bytes = zip_path.read_bytes()
    verify_zip_strict(zip_bytes, args.id, args.version)
    zip_sha = sha256_bytes(zip_bytes)

    sums_lines = [f"{zip_sha}  {zip_path.name}"]
    if args.exe:
        exe_p = Path(args.exe).resolve()
        assert exe_p.is_file(), f"Missing EXE: {exe_p}"
        sums_lines.append(f"{sha256_bytes(exe_p.read_bytes())}  {exe_p.name}")
    sums_lines.append(f"{pck_sha}  mod.pck")
    sums_path = out_dir / "SHA256SUMS.txt"
    sums_path.write_text("\n".join(sums_lines) + "\n", encoding="ascii")

    print(f"[VERIFY] OK repo={args.repo} tag=v{args.version} pck_entries={len(pck_entries)}")
    for line in sums_lines:
        print("  " + line)
    return zip_path, manifest_path, sums_path, manifest


def publish_release(args: argparse.Namespace, zip_path: Path, sums_path: Path) -> None:
    assert args.repo and "/" in args.repo, "--repo owner/name required for --publish"
    attachments = [zip_path]
    if args.exe:
        attachments.append(Path(args.exe).resolve())
    attachments.append(sums_path)
    zip_count = sum(1 for a in attachments if a.suffix.lower() == ".zip")
    assert zip_count == 1, f"GitHub Release must have strictly 1 ZIP attachment, got {zip_count}"

    zip_sha = sha256_bytes(zip_path.read_bytes())
    tag = "v" + args.version
    body = args.body or f"{args.name} {args.version} (Godot 4.8 · new-test)\n\nSHA-256: {zip_sha}"
    if args.body_file:
        body = Path(args.body_file).read_text(encoding="utf-8").replace("{{ZIP_SHA256}}", zip_sha)
    assert zip_sha in body, "Release body must contain ZIP SHA-256"

    print(f"[PUBLISH] Target repo={args.repo} tag={tag} attachments={[a.name for a in attachments]}")
    s = github()
    api = f"https://api.github.com/repos/{args.repo}"
    payload = {
        "tag_name": tag,
        "name": f"{args.name} {args.version}",
        "draft": True,
        "prerelease": False,
        "body": body,
    }
    if args.target_commitish:
        payload["target_commitish"] = args.target_commitish
    r = s.post(api + "/releases", json=payload, timeout=30)
    r.raise_for_status()
    rid = str(r.json()["id"])

    for asset in attachments:
        data = asset.read_bytes()
        ctype = "application/zip" if asset.suffix == ".zip" else ("application/octet-stream" if asset.suffix == ".exe" else "text/plain")
        ur = s.post(
            f"https://uploads.github.com/repos/{args.repo}/releases/{rid}/assets",
            params={"name": asset.name},
            headers={"Content-Type": ctype},
            data=data,
            timeout=120,
        )
        ur.raise_for_status()
        exp_digest = "sha256:" + sha256_bytes(data)
        got_digest = ur.json().get("digest", exp_digest)
        assert got_digest == exp_digest, f"Upload digest mismatch for {asset.name}: {got_digest} != {exp_digest}"
        print(f"  uploaded {asset.name} ({len(data)} bytes) {exp_digest}")

    pr = s.patch(api + "/releases/" + rid, json={"draft": False, "make_latest": "true"}, timeout=30)
    pr.raise_for_status()
    print("[PUBLISHED]", pr.json()["html_url"], "ZIP_SHA256=", zip_sha)


def main() -> None:
    ap = argparse.ArgumentParser(description="Build, verify, and optionally publish a TLD Library mod release.")
    ap.add_argument("--id", required=True)
    ap.add_argument("--name", required=True)
    ap.add_argument("--version", required=True)
    ap.add_argument("--repo", required=True)
    ap.add_argument("--src-dir", required=True)
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--min-game-version", default="2026/12/25")
    ap.add_argument("--dependencies", nargs="*", default=[])
    ap.add_argument("--existing-pck", help="Use prebuilt PCK instead of invoking pack.gd")
    ap.add_argument("--exe", help="Optional standalone Windows EXE installer to attach alongside the single mod ZIP")
    ap.add_argument("--body", help="Release notes text (must contain ZIP SHA-256)")
    ap.add_argument("--body-file", help="Path to markdown release notes template supporting {{ZIP_SHA256}}")
    ap.add_argument("--target-commitish", help="Optional branch or commit SHA for release tag")
    ap.add_argument("--godot", default=str(GODOT_DEFAULT))
    ap.add_argument("--publish", action="store_true", help="Publish to GitHub (default is local build+verify only)")
    args = ap.parse_args()

    zip_path, _manifest_path, sums_path, _manifest = build_and_verify(args)
    if args.publish:
        publish_release(args, zip_path, sums_path)


if __name__ == "__main__":
    main()
