"""
Regenerates the artwork in assets/:
  remove_icon.png, help_icon.png  (1024 px)
  background.png, background@2x.png  (660x400 and 1320x800)

Needs Pillow (pip install pillow) and the DejaVu fonts
(Linux: apt install fonts-dejavu; macOS: brew install --cask font-dejavu).

Run:  python3 tools/make_assets.py
"""
import math
import os
import sys
import textwrap
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ASSETS = Path(__file__).resolve().parent.parent / "assets"
FONT_DIRS = ["/usr/share/fonts/truetype/dejavu/", os.path.expanduser("~/Library/Fonts/"),
             "/Library/Fonts/", "/opt/homebrew/share/fonts/"]
D = next((d for d in FONT_DIRS if os.path.exists(os.path.join(d, "DejaVuSans-Bold.ttf"))), None)
if D is None:
    sys.exit("DejaVu fonts not found. Install them (see the top of this file).")
def rounded_bg(size, top, bottom):
    img=Image.new("RGBA",(size,size),(0,0,0,0))
    grad=Image.new("RGBA",(size,size))
    g=ImageDraw.Draw(grad)
    for y in range(size):
        t=y/size; g.line([(0,y),(size,y)],fill=tuple(int(top[i]+(bottom[i]-top[i])*t) for i in range(3))+(255,))
    m=int(size*0.1); mask=Image.new("L",(size,size),0)
    ImageDraw.Draw(mask).rounded_rectangle([m,m,size-m,size-m],radius=int(size*0.18),fill=255)
    shadow=Image.new("RGBA",(size,size),(0,0,0,0))
    ImageDraw.Draw(shadow).rounded_rectangle([m,m+size*0.015,size-m,size-m+size*0.015],radius=int(size*0.18),fill=(0,0,0,90))
    img=Image.alpha_composite(img,shadow.filter(ImageFilter.GaussianBlur(size*0.015)))
    img.paste(grad,(0,0),mask); return img

def remove_icon(size=1024):
    img=rounded_bg(size,(255,120,90),(200,40,40)); d=ImageDraw.Draw(img)
    c=size/2; r=size*0.2; w=int(size*0.055); white=(255,255,255,255)
    # two circular "update" arrows
    for start,end in ((200,340),(20,160)):
        d.arc([c-r,c-r,c+r,c+r],start,end,fill=white,width=w)
        a=math.radians(end); tip=(c+r*math.cos(a),c+r*math.sin(a))
        tang=a+math.pi/2; L=size*0.07
        pts=[(tip[0]+L*math.cos(tang),tip[1]+L*math.sin(tang)),
             (tip[0]+L*0.9*math.cos(a),tip[1]+L*0.9*math.sin(a)),
             (tip[0]-L*0.9*math.cos(a),tip[1]-L*0.9*math.sin(a))]
        d.polygon(pts,fill=white)
    # "no" slash
    k=size*0.27
    d.line([(c-k,c-k),(c+k,c+k)],fill=(255,255,255,255),width=int(size*0.075))
    d.line([(c-k,c-k),(c+k,c+k)],fill=(200,40,40,255),width=int(size*0.03))
    return img

def help_icon(size=1024):
    img=rounded_bg(size,(90,170,255),(30,90,210)); d=ImageDraw.Draw(img)
    f=ImageFont.truetype(D+"DejaVuSerif-Bold.ttf",int(size*0.52))
    d.text((size/2,size/2+size*0.02),"i",font=f,fill="white",anchor="mm")
    return img

remove_icon().save(ASSETS / "remove_icon.png")
help_icon().save(ASSETS / "help_icon.png")

QUOTE=("Don't ever back an opponent into a corner. You'll never know what one is "
       "willing to do once they realize they have nothing to lose. Always provide an exit by design.")
def background(scale):
    W,H=660*scale,400*scale
    img=Image.new("RGB",(W,H)); d=ImageDraw.Draw(img)
    for y in range(H):
        t=y/H; v=(int(250-12*t),int(250-10*t),int(252-6*t)); d.line([(0,y),(W,y)],fill=v)
    ft=ImageFont.truetype(D+"DejaVuSans-Bold.ttf",24*scale)
    d.text((W/2,46*scale),"Microsoft AutoUpdate Remover",font=ft,fill=(35,38,48),anchor="mm")
    d.line([(W/2-60*scale,72*scale),(W/2+60*scale,72*scale)],fill=(200,60,50),width=2*scale)
    fq=ImageFont.truetype(D+"DejaVuSerif-Italic.ttf",13*scale)
    lines=textwrap.wrap(QUOTE,62); y=318*scale
    for ln in lines:
        d.text((W/2,y),ln,font=fq,fill=(85,90,105),anchor="mm"); y+=20*scale
    return img
background(1).save(ASSETS / "background.png")
background(2).save(ASSETS / "background@2x.png")
print("Assets written to", ASSETS)
