import json,re,sys,subprocess,base64,os
# the page's own shader text (the block between HEAD and the program build), run through the page's own helper code
SK=sys.argv[1]; scene=sys.argv[2]; out=sys.argv[3]; W,H=int(sys.argv[4]),int(sys.argv[5])
src=open(SK+"/millenai.py").read()
a=src.index('  const HEAD="precision highp float')
b=src.index('  let pF,pS,pA,pB;')
block=src[a:b]
# the helpers
h0=src.index('const HZ_VS="attribute vec2 p')
h1=src.index('// the sky\'s colours and the footage\'s grade by the local hour')
helpers=src[h0:h1]
p0=src.index('const HZ_PFX_VS=');p1=src.index('const hzHexRGB');helpers+=src[p0:p1]
scj=json.load(open(scene))
if scj.get('snapImage'):
    scj['snapData']='data:image/png;base64,'+base64.b64encode(open(scj['snapImage'],'rb').read()).decode()   # the level change's kept frame (6b769)
if scj.get('vidImage'):
    scj['vidData']='data:image/png;base64,'+base64.b64encode(open(scj['vidImage'],'rb').read()).decode()
sc=json.dumps(scj)
html="""<!doctype html><meta charset=utf-8><body style="margin:0"><pre id=o>pending</pre><script>
"use strict";
%s
const SC=%s,W=%d,H=%d;
function run(){
 const cv=document.createElement('canvas');cv.width=W;cv.height=H;
 const gl=cv.getContext('webgl',{alpha:false,antialias:false,premultipliedAlpha:false,preserveDrawingBuffer:true});
 if(!gl){document.getElementById('o').textContent='NOGL';return;}
 %s
 const pS=hzProgram(gl,SHOW),pA=hzProgram(gl,AUR),pF=hzProgram(gl,FEED),pB=hzProgram(gl,HZ_BLUR_FS),quad=hzQuad(gl);
 gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL,true);
 const black=(t,r,g,b,a)=>{gl.bindTexture(gl.TEXTURE_2D,t);gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,1,1,0,gl.RGBA,gl.UNSIGNED_BYTE,new Uint8Array([r,g,b,a]));};
 const T=[];for(let i=0;i<9;i++){T.push(hzTex(gl));}
 black(T[0],0,0,0,255);black(T[8],0,0,0,255);black(T[6],0,0,0,255);[1,2,3,4,7].forEach(i=>black(T[i],0,0,0,0));
 const vtex=T[0];let vw=1,vh=1;
 const frames=SC.frames||1,dt=SC.dt||1/60;
 const run2=()=>{
 const au=hzTarget(gl,Math.max(2,W>>1),Math.max(2,H>>1));
 let A=hzTarget(gl,W,H),B=hzTarget(gl,W,H);const w2=Math.max(2,W>>1),h2=Math.max(2,H>>1),w4=Math.max(2,W>>2),h4=Math.max(2,H>>2);
 const h1=hzTarget(gl,w2,h2),v1=hzTarget(gl,w2,h2),h2t=hzTarget(gl,w4,h4),v2=hzTarget(gl,w4,h4),sk=hzTarget(gl,w4,h4);
 function setU(p,d){for(const k in d){const loc=p.U[k];if(loc===undefined)continue;const v=d[k];
   if(typeof v==='number')gl.uniform1f(loc,v);else if(v.length===2)gl.uniform2f(loc,v[0],v[1]);else if(v.length===3)gl.uniform3f(loc,v[0],v[1],v[2]);else gl.uniform4f(loc,v[0],v[1],v[2],v[3]);}}
 for(let f=0;f<frames;f++){
  if(SC.feed){gl.useProgram(pF);quad(pF);gl.bindFramebuffer(gl.FRAMEBUFFER,B.f);gl.viewport(0,0,W,H);
   gl.activeTexture(gl.TEXTURE0);gl.bindTexture(gl.TEXTURE_2D,vtex);gl.uniform1i(pF.U.vid,0);
   gl.activeTexture(gl.TEXTURE1);gl.bindTexture(gl.TEXTURE_2D,A.t);gl.uniform1i(pF.U.prev,1);
   gl.uniform4fv(pF.U.vmap,SC.show.vmap);gl.uniform2f(pF.U.vpx,1.2/vw,1.2/vh);gl.uniform2f(pF.U.tpx,1/W,1/H);
   gl.uniform1f(pF.U.decay,Math.pow(.955,dt*60));gl.uniform1f(pF.U.edecay,Math.pow(.86,dt*60));gl.uniform1f(pF.U.hiT,SC.show.hiT);gl.uniform1f(pF.U.atk,Math.min(.1,dt*.8));
   gl.drawArrays(gl.TRIANGLE_STRIP,0,4);
   if(SC.blur){hzBlur(gl,pB,quad,B.t,W,H,h1,2.4,0);hzBlur(gl,pB,quad,h1.t,h1.w,h1.h,v1,0,1.2);hzBlur(gl,pB,quad,v1.t,v1.w,v1.h,h2t,2.4,0);hzBlur(gl,pB,quad,h2t.t,h2t.w,h2t.h,v2,0,1.6);hzBlur(gl,pB,quad,v2.t,v2.w,v2.h,sk,7,0);}}
  gl.useProgram(pA);quad(pA);gl.bindFramebuffer(gl.FRAMEBUFFER,au.f);gl.viewport(0,0,au.w,au.h);setU(pA,SC.aur);gl.drawArrays(gl.TRIANGLE_STRIP,0,4);
  gl.useProgram(pS);quad(pS);gl.bindFramebuffer(gl.FRAMEBUFFER,null);gl.viewport(0,0,W,H);
  const names=['vid','trail','bl1','bl2','stk','aur','hold','stars'];
  const tex=[vtex,SC.feed?B.t:T[1],SC.blur?v1.t:T[2],SC.blur?v2.t:T[3],SC.blur?sk.t:T[4],au.t,vtex,T[7]];
  for(let i=0;i<8;i++){gl.activeTexture(gl.TEXTURE0+i);gl.bindTexture(gl.TEXTURE_2D,tex[i]);gl.uniform1i(pS.U[names[i]],i);}
  gl.activeTexture(gl.TEXTURE8);gl.bindTexture(gl.TEXTURE_2D,T[8]);if(pS.U.snap!==undefined)gl.uniform1i(pS.U.snap,8);gl.activeTexture(gl.TEXTURE0);
  setU(pS,SC.show);gl.drawArrays(gl.TRIANGLE_STRIP,0,4);
  if(SC.pfxSt){const pf=hzPfxProgram(gl);for(let i=0;i+8<=SC.pfxSt.length;i+=8){const a=SC.pfxSt;pf.star(a[i],a[i+1],a[i+2],[a[i+3],a[i+4],a[i+5]],a[i+6],a[i+7]);}
   for(let i=0;i+10<=SC.pfxLn.length;i+=10){const a=SC.pfxLn;pf.line(a[i],a[i+1],a[i+2],a[i+3],a[i+4],[a[i+5],a[i+6],a[i+7]],a[i+8],a[i+9]);}
   gl.bindFramebuffer(gl.FRAMEBUFFER,null);gl.viewport(0,0,W,H);pf.draw(1600,1000,true);}
  if(SC.feed){const t=A;A=B;B=t;}
 }
 const c2=document.createElement('canvas');c2.width=W;c2.height=H;const x=c2.getContext('2d');x.drawImage(cv,0,0);
 document.getElementById('o').textContent=c2.toDataURL('image/png');};
 const go=()=>{if(SC.vidData){const im=new Image();im.onload=()=>{gl.bindTexture(gl.TEXTURE_2D,vtex);gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,im);vw=im.width;vh=im.height;run2();};im.src=SC.vidData;}else run2();};
 if(SC.snapData){const sm=new Image();sm.onload=()=>{gl.bindTexture(gl.TEXTURE_2D,T[8]);gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,sm);go();};sm.src=SC.snapData;}else go();
}
try{run();}catch(e){document.getElementById('o').textContent='ERR '+e.message;}
</script>""" % (helpers, sc, W, H, block)
os.makedirs(os.path.dirname(out) or ".",exist_ok=True)
open(out+".html","w").write(html)
chrome=os.path.expanduser("~/Library/Caches/ms-playwright/chromium-1254/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing")
ud="/tmp/skyref-profile-%d"%os.getpid()
r=subprocess.run([chrome,"--headless=new","--use-mock-keychain","--no-first-run","--disable-gpu-sandbox","--user-data-dir="+ud,"--allow-file-access-from-files",
  "--use-angle=metal","--virtual-time-budget=4000","--dump-dom","file://"+os.path.abspath(out+".html")],capture_output=True,text=True,timeout=120)
m=re.search(r'<pre id="o">(.*?)</pre>',r.stdout,re.S)
if not m: print(r.stdout[:500],r.stderr[-800:]);sys.exit(1)
t=m.group(1)
if not t.startswith('data:image/png;base64,'): print("page said:",t[:600]);sys.exit(1)
open(out,"wb").write(base64.b64decode(t.split(',',1)[1]))
subprocess.run(["rm","-rf",ud])
print("ok",out)
