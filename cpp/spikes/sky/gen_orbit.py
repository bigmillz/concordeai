# gen_orbit.py <outdir> [fps]: scene json per frame of the orbital sunrise's arrival (the page's own curves, 6b731), for sky_spike --still
import json,sys,math,os
DAY=float(sys.argv[3]) if len(sys.argv)>3 else 0
out=sys.argv[1];fps=float(sys.argv[2]) if len(sys.argv)>2 else 12;os.makedirs(out,exist_ok=True)
IN,HOLD,OUT=300,250,4600
ss5=lambda u:u*u*u*(u*(u*6-15)+10)
cl=lambda x:max(0,min(1,x))
def pull(ms): return 0 if ms<=0 else ss5(ms/IN) if ms<IN else 1 if ms<IN+HOLD else 1-ss5(cl((ms-IN-HOLD)/OUT)) if ms<IN+HOLD+OUT else 0
def haze(ms): return 0 if ms<=0 else max(0,min(ss5(min(1,ms/520)),1-ss5(min(1,(ms-520)/3000))))
def crest(ms): return ss5(cl((ms-(IN+HOLD+OUT*.5))/(OUT*.5+500)))
base=json.load(open("scenes/ultra.json"))
N=int(7.0*fps)
for i in range(N):
    ms=i/fps*1000;p=pull(ms);h=haze(ms)
    s=json.loads(json.dumps(base));sh=s["show"]
    sh.update(pcam=[1+.2*p,1+.13*p,1+.07*p,1+.05*p],pcm2=[.0105*p,.028*1000*p,h,1+.09*p],film=[.045,.2,0,0],
        orb=[1,p,crest(ms),1.9+ms/1000*.004],orb2=[1,-.6,DAY,0],time=2222.25+ms/1000)
    json.dump(s,open("%s/f%04d.json"%(out,i),"w"))
print(N)
