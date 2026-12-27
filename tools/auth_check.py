import requests, subprocess, os
owner="ivantrutnev81-maker"
repo=owner+"/tld-mod-optimizer"
def github():
    data=subprocess.run(["git","credential","fill"],input="protocol=https\nhost=github.com\nusername="+owner+"\n\n",env=dict(os.environ,GCM_INTERACTIVE="never",GIT_TERMINAL_PROMPT="0"),capture_output=True,text=True,check=True)
    cred=dict(line.split("=",1) for line in data.stdout.splitlines() if "=" in line)
    s=requests.Session()
    s.headers.update(Authorization="Bearer "+cred["password"])
    r=s.get("https://api.github.com/user",timeout=12)
    assert r.json().get("login")==owner, "No matching GitHub session"
    return s
if __name__=="__main__":
    s=github()
    r=s.get("https://api.github.com/repos/"+repo,timeout=10)
    print(r.status_code,r.json().get("permissions"),r.json().get("default_branch"))
