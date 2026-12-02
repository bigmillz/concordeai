# meas.py <img>: the list's title/day and the greeting's contrast measured on a real rendered frame (1440x900 css px, any scale)
import sys,numpy as np
from PIL import Image
im=np.asarray(Image.open(sys.argv[1]).convert("RGB")).astype(float);H,W=im.shape[:2];sx=W/1440.;sy=H/900.
lin=lambda c:np.where(c/255.<=.04045,c/255./12.92,((c/255.+.055)/1.055)**2.4)
Lm=lambda a:.2126*lin(a[...,0])+.7152*lin(a[...,1])+.0722*lin(a[...,2])
def box(x0,y0,x1,y1,name):
    r=im[int(y0*sy):int(y1*sy),int(x0*sx):int(x1*sx)];l=Lm(r);ink=np.percentile(l,99.7);bg=np.percentile(l[l<ink*.55],90) if (l<ink*.55).any() else np.median(l)
    print("%-22s ink %.3f  bg(brighter 10%%) %.3f  contrast %.2f:1"%(name,ink,bg,(ink+.05)/(bg+.05)))
box(326,522,520,544,"list row 1 title");box(1030,522,1115,544,"list row 1 day label");box(326,602,510,624,"list row 3 title")
box(440,185,1000,290,"greeting")
