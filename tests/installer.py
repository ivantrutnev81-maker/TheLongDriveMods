import tempfile, os, subprocess, hashlib, base64
from pathlib import Path

base = Path(__file__).resolve().parents[1]
game = base.parents[1]
app = Path(tempfile.mkdtemp(prefix="setup-", dir=base / "tools/test_profile"))
p = app / "TLD"
p.mkdir()
cfg = p / "override.cfg"
mod = p / "tld_library"


def digest_b64(b: bytes) -> str:
    return base64.b64encode(hashlib.sha256(b).digest()).decode("ascii")


def run(op, path=game, expected=0):
    r = subprocess.run([base / "dist/TLD_Library_Setup.exe", "--" + op, path], env=dict(os.environ, APPDATA=str(app)), timeout=12)
    assert r.returncode == expected, (op, r.returncode)


run("install", app, 2)
assert not cfg.exists()
run("install")
assert cfg.read_bytes().count(b'TldLibrary="*user://tld_library/boot.gd"') == 1
assert (mod / "boot.gd").read_bytes() == (base / "addons/tld_library/boot.gd").read_bytes()
assert (mod / ".installed").read_text(encoding="utf-8").startswith("TLD ModLibrary 1.1 / 4.8\n")
run("install")
run("uninstall")
assert not cfg.exists() and not mod.exists()

# Coexistence with all standalone autoloads + BOM/CRLF + upgrade from 1.0 -> 1.1 + exact rollback
data = (
    b'\xef\xbb\xbf[internationalization]\r\nlocale/fallback="ru"\r\n\r\n[autoload]\r\n'
    b'TldFrame="*user://tld_frame/boot.gd"\r\n'
    b'CsShopMod="*user://cs_shop_mod_pack/boot.gd"\r\n'
    b'AP33="*user://ap33/boot.gd"\r\n'
    b'RoadRescue="*user://rescue.gd"\r\n'
)
cfg.write_bytes(data)
run("install")
assert (mod / "override.before").read_bytes() == data and cfg.read_bytes().startswith(data)

# Simulate 1.0 installation and verify seamless upgrade to 1.1 preserves override.before/after
after_bytes = cfg.read_bytes()
(mod / "boot.gd").write_bytes(b"-- old 1.0 boot.gd --")
(mod / ".installed").write_bytes(f"TLD ModLibrary 1.0 / 4.8\n{digest_b64(data)}\n{digest_b64(after_bytes)}\nexisting".encode("utf-8"))
run("install")
assert (mod / "boot.gd").read_bytes() == (base / "addons/tld_library/boot.gd").read_bytes()
assert (mod / ".installed").read_text(encoding="utf-8").startswith("TLD ModLibrary 1.1 / 4.8\n")

run("rollback")
assert cfg.read_bytes() == data
run("install")
cfg.write_bytes(cfg.read_bytes() + b'\r\n[unrelated]\r\nanswer=42\r\n')
run("rollback")
assert b'answer=42' in cfg.read_bytes() and b'TldLibrary' not in cfg.read_bytes()
for token in (b'TldFrame', b'CsShopMod', b'AP33', b'RoadRescue'):
    assert token in cfg.read_bytes()
print("PASS installer 1.1: invalid target, clean, 1.0->1.1 upgrade, BOM+CRLF, exact rollback, later edits, coexistence")
