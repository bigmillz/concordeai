# gen_dayfoot.py <srcdir> <scenedir>: the day Ultra arrival over real aerial footage (one extracted frame per scene), the page's own curves
import json,sys,os
S="/private/tmp/claude-501/-Users-patrickmiller-My-Drive-Projects-Concorde-ConcordeAI/b2cba696-73a2-4ea8-b3e7-2d49db11356a/scratchpad/"
src,out=sys.argv[1],sys.argv[2];GLIT=float(sys.argv[3]) if len(sys.argv)>3 else 1.;os.makedirs(out,exist_ok=True)
IN,HOLD,OUT=300,250,4600
ss5=lambda u:u*u*u*(u*(u*6-15)+10);cl=lambda x:max(0,min(1,x))
def pull(ms): return 0 if ms<=0 else ss5(ms/IN) if ms<IN else 1 if ms<IN+HOLD else 1-ss5(cl((ms-IN-HOLD)/OUT)) if ms<IN+HOLD+OUT else 0
def haze(ms): return 0 if ms<=0 else max(0,min(ss5(min(1,ms/520)),1-ss5(min(1,(ms-520)/3000))))
base=json.load(open("scenes/day_foot.json"))
fs=sorted(os.listdir(src))[:140]
for i,f in enumerate(fs):
    ms=i*50.0;p=pull(ms);h=haze(ms);ue=1.0
    j=json.loads(json.dumps(base));sh=j["show"]
    sh.update(pcam=[1+.2*p,1+.13*p,1+.07*p,(1+.05*p)*1.012],pcm2=[.0105*p,.028*1000*p,h,1+.09*p],mon=1,film=[.045,.2,.15,.35],orb=[1,p,1,1.9],orb2=[1,-.6,0,1],
      vmap=[1/1.06,1/1.06,.5-.5/1.06,.5-.5/1.06],pan=[0,0,GLIT,0],gx=[1,1.28,0],dbl=0,blim=0,time=2222.25+ms/1000,foot=1.0)
    j["vidImage"]=src+"/"+f
    json.dump(j,open("%s/f%04d.json"%(out,i),"w"))
print(len(fs))
