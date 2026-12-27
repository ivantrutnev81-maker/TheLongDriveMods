import subprocess,os,sys,shutil
from pathlib import Path
base=Path(__file__).resolve().parents[1]
game=base.parents[1]
size=sys.argv[1]
profile=base/"tools"/"test_profile"/("game"+size)
home=profile/"TLD"
(home/"tld_library").mkdir(parents=True,exist_ok=True)
shutil.copyfile(base/"addons/tld_library/boot.gd",home/"tld_library/boot.gd")
shutil.copyfile(base/"tests/retail.gd",home/"probe.gd")
cfg='[autoload]\nTldLibrary="*user://tld_library/boot.gd"\nTldProbe="*user://probe.gd"\n'
if (base.parent/"localization/ru.translation").is_file():
    shutil.copyfile(base.parent/"localization/ru.translation",home/"ru.translation")
    cfg+='[internationalization]\nlocale/fallback="ru"\nlocale/translations=PackedStringArray("user://ru.translation")\n'
(home/"override.cfg").write_text(cfg,encoding="utf8")
log=profile/"test.log"
args=["--headless"] if size=="headless" else ["--windowed","--resolution",size,"--rendering-method","gl_compatibility","--rendering-driver","opengl3","--position","20,20"]
p=subprocess.Popen([str(game/"TheLongDrive.exe"),*args,"--audio-driver","Dummy","--log-file",str(log),"--max-fps","60"],cwd=game,env=dict(os.environ,APPDATA=str(profile)),stdout=subprocess.DEVNULL,stderr=subprocess.STDOUT)
try:p.wait(100)
except subprocess.TimeoutExpired:p.kill();p.wait()
data=log.read_text(encoding="utf8",errors="replace")
print("\n".join(line for line in data.splitlines() if any(s in line for s in ("[TEST]","[Library]","ERROR","boot.gd","probe.gd")))[:2200])
assert "[TEST] DONE" in data
