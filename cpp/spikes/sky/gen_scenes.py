import json,sys,math
W,H=1600,1000
def base():
    show=dict(vmap=[1,1,0,0],mrect=[0,0,0,0],mw0=[1,0,-9999,0],mw1=[1,0,-9999,0],marr=[0,0,0,0],
      skyTop=[3/255,3/255,5/255],skyMid=[4/255,4/255,6/255],skyLow=[7/255,7/255,10/255],
      gS=[6/255,6/255,8/255],gM=[62/255,63/255,78/255],gH=[232/255,234/255,240/255],gx=[.64,1.45,0],wv=[0,0,0],
      px=[1/W,1/H],res=[W,H],mpos=[1.08*W,-.12*H],ctw=[W*.5,H*.12],cam=[2.1,-1.4],mup=[-9999,0],
      mon=0,time=1234.5,boost=0,expo=.83,moon=.39,mrad=max(W,H)*.9,dscale=1,foot=0,rise=.56,calm=1,fw=.85,tw=1,twist=0,arc=0,
      starB=1,glint=0,wa=0,ww=7,vg=0,hiT=.36,hmix=1,lim=0,starsOn=0,dbl=.65,blim=.9,
      pcam=[1,1,1,1],pcm2=[0,0,0,1],film=[0,0,0,0],pan=[0,0,0,0])
    aur=dict(grt=[.3,.62,.7,.78],time=31.7,asp=W/H,neon=.1,c2=0,rich=0,cool=0,acx=.5,awd=.3,tph=2.1,tam=.225,spl=0,lt=3.4,hb=1,rch=.3,flo=.2,
      wam=.5,ft=211,fa=.6,tws=0,sgx=.5,sga=0,c3=0,c4=0)
    return show,aur
def bal():
    s,a=base();return dict(scene="sky",show=s,aur=a)
def ultra():
    s,a=base()
    s.update(calm=0,fw=1,boost=1,twist=-5.5*math.pi/180,starB=1.3,glint=1,vg=.04,dbl=.35,mon=1,mrect=[560,340,1040,400],mw0=[1,0,700,1],time=2222.25,moon=.39,expo=.83*1.08)
    a.update(neon=1.084,c2=1,rich=.55,cool=1,tam=.6075,tws=.098,hb=1.3,fa=1,wam=1,rch=.3,spl=0,time=57.3,ft=480,lt=6.1)
    return dict(scene="sky",show=s,aur=a)
def film():
    # 6b730: the pull-back at its start (close, rolled, raised, hazy) and the resting film (grain, vignette, warm, pan), by day
    s,a=base();sc=ultra()["show"];a=ultra()["aur"]
    sc.update(pcam=[1.2,1.13,1.07,1.05],pcm2=[.0105,25,.8,1.09],film=[.045,.2,.7,0],pan=[9,4.4,0,0],gM=[150/255,178/255,206/255],gx=[.86,1.28,0],blim=.3)
    return dict(scene="sky",show=sc,aur=a)
def rest():
    sc=ultra()["show"];a=ultra()["aur"]
    sc.update(pcam=[1,1,1,1.012],pcm2=[0,0,0,1.006],film=[.045,.2,.0,0],pan=[6,-3,0,0])
    return dict(scene="sky",show=sc,aur=a)
def folds():
    d=ultra();d["aur"].update(c3=.5,c4=.38,awd=.5);return d
for n,f in (("bal",bal),("ultra",ultra),("film",film),("rest",rest),("folds",folds)):
    json.dump(f(),open(f"scenes/{n}.json","w"))
