(function(){
 const q=new URLSearchParams(location.search);
 try{localStorage.setItem("millen.fxlevel",q.get("lvl")||"balanced");}catch(e){}
 Object.defineProperty(window,"pywebview",{value:{platform:"test",api:{api_token:function(){return Promise.resolve("__TOK__");}}}});
 document.addEventListener("DOMContentLoaded",function(){window.dispatchEvent(new Event("pywebviewready"));});
 const R={show:{},aur:{}};let drawn={},lastPV=null;
 window.__R=R;
 const kindOf=s=>s.indexOf("uniform sampler2D vid,trail,bl1")>=0?"show":s.indexOf("uniform float time,asp,neon")>=0?"aur":s.indexOf("uniform sampler2D vid,prev")>=0?"feed":s.indexOf("uniform vec2 stp")>=0?"blur":"other";
 const orig=HTMLCanvasElement.prototype.getContext;
 HTMLCanvasElement.prototype.getContext=function(t,o){
  if(t==="webgl")o=Object.assign({},o,{preserveDrawingBuffer:true});
  const g=orig.call(this,t,o);if(t!=="webgl"||!g)return g;let cur=null;
  const arr=v=>Array.prototype.slice.call(v);
  const rec=(l,v)=>{if(l&&l.__p&&R[l.__p._k]!==undefined)R[l.__p._k][l.__n]=v;};
  const H={shaderSource(sh,s){sh.__s=s;},attachShader(p,sh){p.__src=(p.__src||"")+sh.__s;},linkProgram(p){p._k=kindOf(p.__src||"");},
   useProgram(p){cur=p;},drawArrays(){if(cur&&cur._k)drawn[cur._k]=1;if(cur&&cur._k==="other"&&(cur.__src||"").indexOf("attribute vec4 c")>=0)drawn.pfx=1;},bufferData(tg,d){if(d&&d.length&&d.length%9===0&&cur&&(cur.__src||"").indexOf("attribute vec4 c")>=0)lastPV=Array.prototype.slice.call(d);},
   uniform1f(l,v){rec(l,v);},uniform2f(l,a,b){rec(l,[a,b]);},uniform3f(l,a,b,c){rec(l,[a,b,c]);},uniform4f(l,a,b,c,d){rec(l,[a,b,c,d]);},uniform4fv(l,v){rec(l,arr(v));},uniform3fv(l,v){rec(l,arr(v));}};
  return new Proxy(g,{get(t2,k){const v=t2[k];if(typeof v!=="function")return v;
    if(k==="getUniformLocation")return (p,n)=>{const l=v.call(t2,p,n);if(l){l.__p=p;l.__n=n;}return l;};
    return function(){const a=arguments;if(H[k])H[k].apply(null,a);return v.apply(t2,a);};}});
 };
 const want=parseInt(q.get("frames")||"90");
 const iv=setInterval(function(){
  try{
   if(typeof hzS==="undefined"||!hzS||!hzS.sky||typeof hzS.sky==="string")return;
   const S=hzS.sky;if(!S||!S.state||S.state().draws<want)return;
   if(q.get("chat")==="1"&&!window.__chat){window.__chat=1;const h=document.getElementById("hero");if(h)h.remove();window.__chatAt=performance.now();}
   if(window.__chatAt&&performance.now()-window.__chatAt<1500)return;   // the working view's fade (workF, footMul) settles
   if(q.get("ultra")==="1"){if(!window.__uAt){window.__uAt=performance.now();S.ultra(true,innerWidth*.5,innerHeight*.78,true);return;}if(performance.now()-window.__uAt<(+q.get("uat")||1200))return;}
   clearInterval(iv);
   if(S.raf){cancelAnimationFrame(S.raf);S.raf=0;}
   drawn={};lastPV=null;hzS.mediaOn=true;S.frame(performance.now());if(S.raf){cancelAnimationFrame(S.raf);S.raf=0;}
   const out={png:S.cv.toDataURL("image/png"),show:R.show,aur:Object.assign({},R.aur),W:S.W,H:S.H,iw:innerWidth,ih:innerHeight,drawn:drawn,state:S.state(),lvl:(typeof hzFxLevel==="function"?hzFxLevel():"?"),home:!!document.getElementById("hero"),pv:lastPV,stars:(hzS.starCv?hzS.starCv.toDataURL("image/png"):"")};
   if(!drawn.aur)out.aur.neon=0;
   const pre=document.createElement("pre");pre.id="cap";pre.textContent=JSON.stringify(out);document.body.appendChild(pre);
  }catch(e){window.__err=String(e);}
 },200);
 setTimeout(function(){if(!document.getElementById("cap")){const pre=document.createElement("pre");pre.id="cap";pre.textContent="TIMEOUT "+(window.__err||"")+" "+(typeof hzS!=="undefined"?("hzS keys "+(hzS?Object.keys(hzS).slice(0,40).join(","):"null")+" sky="+typeof (hzS&&hzS.sky)+" gpuErr="+(hzS&&hzS.gpuErr)+" media="+(hzS&&hzS.mediaOn)+" draws="+(hzS.sky&&hzS.sky.state?hzS.sky.state().draws:"-")+" err="+window.__err):"hzS undefined")+" cls="+document.documentElement.className+" url="+location.href+" body="+document.body.innerText.slice(0,200).replace(/\n/g," ");document.body.appendChild(pre);}},20000);
})();
