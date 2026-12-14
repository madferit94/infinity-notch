"""Bake the engraved graph plate and optically sized copies of the project's stone artwork."""
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "Sources/InfinityNotchApp/GraphView"


def plate():
    w, h = 1440, 900
    y, x = np.mgrid[:h, :w]
    u, v = x/w, y/h
    rng = np.random.default_rng(44)

    def grain(sw, sh):
        field = rng.integers(0, 256, (sh, sw), dtype=np.uint8)
        return np.asarray(Image.fromarray(field).resize((w, h), Image.Resampling.BICUBIC))/127.5-1

    brushed = grain(30, 820)*1.7 + grain(100, 330)*1.1 + grain(w, h)*1.2
    def bloom(cx, cy, rx, ry):
        return np.exp(-((u-cx)/rx)**2-((v-cy)/ry)**2)

    light = 6*bloom(.30,.37,.55,.46) + 3.5*np.cos((u*.9+v)*np.pi*2)
    warm = bloom(.01,.02,.55,.45) + .6*bloom(1,.96,.32,.32)
    rgb = np.stack([base + light + tint*warm + brushed for base,tint in
                    ((20,28),(24,13),(28,1))], axis=-1)
    # An incised lemniscate in the graphite. Model both bevels from the engraving height.
    groove = Image.new("L",(w,h))
    pen = ImageDraw.Draw(groove)
    t = np.linspace(0,2*np.pi,1500)
    cx, cy = .51*w, .54*h
    a, b = .405*w, .48*h
    px, py = a*np.cos(t), b*np.sin(t)*np.cos(t)
    angle = -.17
    path = list(zip(cx+px*np.cos(angle)-py*np.sin(angle),cy+px*np.sin(angle)+py*np.cos(angle)))
    pen.line(path,fill=220,width=34,joint="curve")
    pen.line(path,fill=95,width=25,joint="curve")
    pen.line(path,fill=155,width=8,joint="curve")
    carved = np.asarray(groove.filter(ImageFilter.GaussianBlur(2.2)),dtype=float)/255
    dy, dx = np.gradient(carved)
    relief = (dx*.72+dy)*90
    rgb += relief[:,:,None]*np.array([1.22,1.02,.78])
    rgb += carved[:,:,None]*np.array([4.,1.,-2.])

    # Chamfered corner plates are kept outside the central reading area.
    diagonal = np.minimum((x*.8+y)-85, ((w-x)*.70+(h-y))-86)
    for offset, weight in [(0,1),(12,.72),(20,.32)]:
        d = diagonal-offset
        rgb += (np.exp(-((d+2)/1.6)**2)*weight)[:,:,None]*np.array([72,50,25])
        rgb -= (np.exp(-((d-2)/2.2)**2)*weight)[:,:,None]*np.array([19,16,12])
    rgb += np.clip(-diagonal/13,0,1)[:,:,None]*np.stack(
        [19+brushed*1.3,13+brushed,6+brushed*.8],axis=-1)
    return Image.fromarray(np.uint8(np.clip(rgb,0,255)))


def main():
    plate().save(OUT/"graphite.webp", quality=87, method=6)
    for name, stem in {"space":"connection", "mind":"knowledge", "power":"execution", "reality":"verification"}.items():
        with Image.open(ROOT/"assets/graphics/stones"/(stem+".png")) as source:
            gem = source.crop(source.getchannel("A").getbbox())
            gem.thumbnail((200,200),Image.Resampling.LANCZOS)
            gem.save(OUT/(name+".webp"),quality=96,method=6)


if __name__ == "__main__":
    main()
