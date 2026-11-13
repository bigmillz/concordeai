import sys,subprocess,os,re,json,base64,time
lvl=sys.argv[1];out=sys.argv[2]
chrome=os.path.expanduser("~/Library/Caches/ms-playwright/chromium-1254/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing")
ud="/tmp/skypage-profile-%d"%os.getpid()
r=subprocess.run([chrome,"--headless=new","--use-mock-keychain","--no-first-run","--user-data-dir="+ud,"--use-angle=metal","--window-size=1600,1000","--force-device-scale-factor=1",
 "--virtual-time-budget=40000","--dump-dom","http://127.0.0.1:9896/?lvl=%s&frames=25%s"%(lvl,(sys.argv[3] if len(sys.argv)>3 else ""))],capture_output=True,text=True,timeout=180)
subprocess.run(["rm","-rf",ud])
m=re.search(r'<pre id="cap">(.*?)</pre>',r.stdout,re.S)
if not m:print("no capture",r.stdout[-400:],r.stderr[-300:]);sys.exit(1)
t=m.group(1).replace("&quot;",'"').replace("&amp;","&").replace("&lt;","<").replace("&gt;",">")
if t.startswith("TIMEOUT"):print(t);sys.exit(1)
j=json.loads(t)
open(out+".png","wb").write(base64.b64decode(j["png"].split(",",1)[1]))
st={"scene":"sky","show":j["show"],"aur":j["aur"],"feed":0,"blur":0,"stars":j.get("stars","")}
if j.get("pv"):
    import struct;st["pv"]=base64.b64encode(struct.pack("<%df"%len(j["pv"]),*j["pv"])).decode();st["css"]=[j["iw"],j["ih"]]
json.dump(st,open(out+".json","w"));json.dump({k:j[k] for k in("W","H","iw","ih","drawn","state","lvl","home")},open(out+".meta.json","w"))
print("captured",j["W"],j["H"],j["lvl"],"home",j["home"],"draws",j["state"]["draws"])
