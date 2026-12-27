from pathlib import Path
import os, subprocess, sys, tempfile

root = Path(__file__).resolve().parents[1]
profiles = root / "tools" / "test_profile"
profiles.mkdir(exist_ok=True, parents=True)
app = tempfile.mkdtemp(prefix="flow-", dir=profiles)
exe = os.environ.get("GODOT_PATH", r"C:\Games\Godot_4.8\Godot_v4.8-stable_win64_console.exe")

mod_id = sys.argv[1] if len(sys.argv) > 1 else "tld_frame"
target_ver = sys.argv[2] if len(sys.argv) > 2 else "2.1.0"
rollback_ver = sys.argv[3] if len(sys.argv) > 3 else "2.0.0"

pack = None
pristine = None
for phase in ["external", "install", "corrupt", "start", "off", "removed"]:
    if phase == "corrupt":
        pack = next((Path(app) / "TLD" / "mods" / mod_id).glob("*/mod.pck"))
        pristine = pack.read_bytes()
        pack.write_bytes(b"GDPC truncated")
    if phase == "start":
        pack.write_bytes(pristine)
    cmd = [exe, "--headless", "--path", ".", "--script", "res://tests/flow.gd", "--", phase, mod_id, target_ver, rollback_ver]
    r = subprocess.run(cmd, cwd=root, env=dict(os.environ, APPDATA=app), timeout=90, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (Path(app) / (phase + ".log")).write_bytes(r.stdout)
    print(r.stdout.decode("utf8", errors="replace")[:3500], flush=True)
    if r.returncode or b"SCRIPT ERROR" in r.stdout or b"DONE " not in r.stdout:
        sys.exit(1)
