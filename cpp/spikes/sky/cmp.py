import sys,numpy as np
from PIL import Image
ref,raw,W,H,out=sys.argv[1],sys.argv[2],int(sys.argv[3]),int(sys.argv[4]),sys.argv[5]
r=np.asarray(Image.open(ref).convert('RGB')).astype(np.int32)
n=np.fromfile(raw,dtype=np.uint8).reshape(H,W,4)[:,:,[2,1,0]].astype(np.int32)   # BGRA -> RGB
d=np.abs(r-n)
print("%s: mean|d|=%.3f  p99=%d  max=%d  >8: %.3f%%  mean ref=%.2f native=%.2f"%(out,d.mean(),np.percentile(d,99),d.max(),100*(d.max(axis=2)>8).mean(),r.mean(),n.mean()))
# side by side: ref | native | amplified diff (x8)
dd=np.clip(d*8,0,255).astype(np.uint8)
side=np.concatenate([r.astype(np.uint8),n.astype(np.uint8),dd],axis=1)
Image.fromarray(side).save(out)
Image.fromarray(n.astype(np.uint8)).save(out.replace('.png','_native.png'))
