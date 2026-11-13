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
sc=open(scene).read()
html="""<!doctype html><meta charset=utf-8><body style="margin:0"><pre id=o>pending</pre><script>
"use strict";
%s
const SC=%s,W=%d,H=%d;
function run(){
 const cv=document.createElement('canvas');cv.width=W;cv.height=H;
 const gl=cv.getContext('webgl',{alpha:false,antialias:false,premultipliedAlpha:false,preserveDrawingBuffer:true});
 if(!gl){document.getElementById('o').textContent='NOGL';return;}
 %s
 const pS=hzProgram(gl,SHOW),pA=hzProgram(gl,AUR),quad=hzQuad(gl);
 const black=(t,r,g,b,a)=>{gl.bindTexture(gl.TEXTURE_2D,t);gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,1,1,0,gl.RGBA,gl.UNSIGNED_BYTE,new Uint8Array([r,g,b,a]));};
 const T=[];for(let i=0;i<8;i++){T.push(hzTex(gl));}
 black(T[0],0,0,0,255);black(T[6],0,0,0,255);[1,2,3,4,7].forEach(i=>black(T[i],0,0,0,0));
 const au=hzTarget(gl,Math.max(2,W>>1),Math.max(2,H>>1));
 function setU(p,d){for(const k in d){const loc=p.U[k];if(loc===undefined)continue;const v=d[k];
   if(typeof v==='number')gl.uniform1f(loc,v);else if(v.length===2)gl.uniform2f(loc,v[0],v[1]);else if(v.length===3)gl.uniform3f(loc,v[0],v[1],v[2]);else gl.uniform4f(loc,v[0],v[1],v[2],v[3]);}}
 gl.useProgram(pA);quad(pA);gl.bindFramebuffer(gl.FRAMEBUFFER,au.f);gl.viewport(0,0,au.w,au.h);setU(pA,SC.aur);gl.drawArrays(gl.TRIANGLE_STRIP,0,4);
 gl.useProgram(pS);quad(pS);gl.bindFramebuffer(gl.FRAMEBUFFER,null);gl.viewport(0,0,W,H);
 const names=['vid','trail','bl1','bl2','stk','aur','hold','stars'];
 for(let i=0;i<8;i++){gl.activeTexture(gl.TEXTURE0+i);gl.bindTexture(gl.TEXTURE_2D,i===5?au.t:T[i]);gl.uniform1i(pS.U[names[i]],i);}
 setU(pS,SC.show);gl.drawArrays(gl.TRIANGLE_STRIP,0,4);
 const c2=document.createElement('canvas');c2.width=W;c2.height=H;const x=c2.getContext('2d');x.drawImage(cv,0,0);
 document.getElementById('o').textContent=c2.toDataURL('image/png');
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
