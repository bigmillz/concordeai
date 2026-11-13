# gen_journey.py <srcdir> <outdir>: the day arrival (no orbit since 6b731 follow-up 13: a high sky, the dive through clouds, the sea, the pull-back hang), the page's own curves, one scene per 50 ms
import json,sys,os
src,out=sys.argv[1],sys.argv[2];os.makedirs(out,exist_ok=True)
ss5=lambda u:u*u*u*(u*(u*6-15)+10);cl=lambda x:max(0,min(1,x))
DIVE,FADE0,FADE,CAM0,PUSH,OUT=3300,2000,900,2000,250,1900
def hazeAt(ms): return 0 if ms<=0 else max(0,min(ss5(min(1,ms/520)),1-ss5(min(1,(ms-520)/3000))))
base=json.load(open("scenes/day_foot.json"))
fs=sorted(os.listdir(src))
for i in range(140):
    ms=i*50.0;m2=ms-CAM0
    p=0 if m2<=0 else ss5(m2/PUSH) if m2<PUSH else 1-ss5((m2-PUSH)/OUT) if m2<PUSH+OUT else 0
    e=ss5(cl(ms/DIVE)) if ms<5900 else 1;fade=ss5(cl((ms-FADE0)/FADE));cld=.6*ss5(cl((ms-150)/650))*(1-ss5(cl((ms-FADE0)/900)))
    if ms>FADE0+OUT+100: p=0;e=1;fade=1;cld=0
    h=hazeAt(m2)
    j=json.loads(json.dumps(base));sh=j["show"]
    sh.update(pcam=[1+.2*p,1+.13*p,1+.07*p,(1+.05*p)*1.012],pcm2=[.0105*p,.028*1000*p,h,1+.09*p],mon=1,film=[.045,.2,.15,.35],orb=[0,e,0,(1-fade)],orb2=[1,cld,0,1],pan=[0,0,1,fade],
      vmap=[1/1.06,1/1.06,.5-.5/1.06,.5-.5/1.06],time=2222.25+ms/1000,foot=1.0*fade,gx=[1,1.28,0],dbl=0,blim=0)
    j["vidImage"]=src+"/"+fs[i%len(fs)]
    json.dump(j,open("%s/f%04d.json"%(out,i),"w"))
