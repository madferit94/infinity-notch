"""Render the native views against a new MOCK ledger, then repeat without bundled artwork."""
import json
import math
import os
import sqlite3
import struct
from PIL import Image, ImageChops, ImageStat
import subprocess
import tempfile
from itertools import groupby
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo


PROJECT = Path(__file__).resolve().parents[1]
BUILD = PROJECT / "build"
APP = BUILD / "InfinityNotch.app"


def check_depth(frames, root):
    depth = frames / "depth"
    report = json.loads((depth / "scene.json").read_text())
    timeline = report["timeline"]
    assert report["origin"] == "개발용 예시(MOCK)" and report["renderer"] == "SceneKit Metal"
    with sqlite3.connect((root / "Brain/memory.db").as_uri() + "?mode=ro", uri=True) as db:
        assert db.execute("""SELECT count(*) FROM snapshots s JOIN snapshot_ranges r ON r.snap_id=s.snap_id
                             WHERE s.snap_id=? AND s.status='verified' AND r.session_key=?""",
                          (report["snapID"],report["session"])).fetchone()[0] == 1
    assert len(timeline) == 80
    assert all(row["verified"] for row in timeline if row["phase"] in ("release","flash","returning","complete"))
    assert "hold" in [r["phase"] for r in timeline if not r["verified"]]
    surge = [(i,r) for i,r in enumerate(timeline) if r["energy"] is not None]
    assert surge and all(r["phase"] == "hold" and not r["verified"] for _,r in surge)
    assert list(range(surge[0][0], surge[-1][0]+1)) == [i for i,_ in surge]
    assert all(a[1]["energy"] < b[1]["energy"] for a,b in zip(surge,surge[1:]))
    assert all(0 <= r["energy"] < 1 for _,r in surge)
    with Image.open(depth/"six-stone-flow.gif") as flow:
        assert flow.n_frames == 30 and flow.info["loop"] == 0 and flow.size == (512,544)
    # Use the same joint and wrist transforms for the lit and unlit passes.
    centers = []
    for i in (25,31,36):
        with Image.open(depth/f"energy-{i}.png") as lit, Image.open(depth/f"unlit-{i}.png") as base:
            unlit = base.convert("RGB").crop((0,0,560,560))
            diff = ImageChops.difference(lit.convert("RGB").crop((0,0,560,560)), unlit)
        r,g,b = diff.split()
        mask = ImageChops.lighter(ImageChops.lighter(r,g),b).point(lambda v: max(0,v-35))
        rows = [ImageStat.Stat(mask.crop((120,y,415,y+1))).sum[0] for y in range(120,520,3)]
        assert sum(rows) > 5000
        centers.append(sum(y*w for y,w in zip(range(120,520,3),rows))/sum(rows))
    assert centers[0]+28 < centers[1] < centers[2]-25, centers
    assert max(r["hingeGap"] for r in timeline) < 0.0001
    held = [r for r in timeline if r["phase"] == "hold" and r["grip"] == 1]
    assert held and max(r["padDistance"] for r in held) < 0.001
    opened = [r for r in timeline if r["phase"] == "hold" and r["grip"] == 0]
    assert len(opened) >= 12 and min(r["padDistance"] for r in opened) > 1
    for r in timeline:
        if r["phase"] not in ("gather", "receive"):
            assert len(r["mountedOffsets"]) == 6 and max(r["mountedOffsets"]) < 0.0001
    # Across the four long fingers there must be three visible gaps. Lower down
    # the thumb is a separate silhouette to their right in the same exposure.
    with Image.open(depth/"seated-open.png") as opened_hand:
        rgb = opened_hand.convert("RGB").crop((0,0,768,768))
        bg = Image.new("RGB", rgb.size, rgb.getpixel((0,0)))
        outline = ImageChops.difference(rgb,bg).convert("L")
        def runs(y):
            row = list(outline.crop((0,y,768,y+1)).getdata())
            spans = (list(values) for on,values in groupby(enumerate(row),lambda v:v[1]>30) if on)
            return [(span[0][0],span[-1][0]) for span in spans if len(span)>12]
        for y in (172,184,198):
            fingers = runs(y)
            assert len(fingers) == 4 and all(b[0]-a[1]>9 for a,b in zip(fingers,fingers[1:])), fingers
        for y in (276,289):
            palm, thumb = runs(y)
            assert thumb[0]-palm[1]>24 and thumb[1]-thumb[0]>22
    # Finger pads oppose each other; the two metal cap tips remain distinct.
    assert all(r["padNormalDot"] < -0.70 and r["tipDistance"] > 0.20 for r in held)
    with Image.open(depth/"contact.png") as pose, Image.open(depth/"snap-3d.gif") as film:
        assert pose.size == (768,800) and timeline[45]["phase"] == "hold" and not timeline[45]["verified"]
        film.seek(45)
        scaled = pose.crop((0,0,768,768)).convert("RGB").resize((384,384),Image.Resampling.LANCZOS)
        diff = ImageChops.difference(scaled,film.convert("RGB").crop((0,0,384,384)))
        assert max(ImageStat.Stat(diff.crop((90,30,295,350))).mean) < 5
    with Image.open(depth/"contact-front.png") as front, Image.open(depth/"contact-thumb.png") as thumb:
        assert front.size == thumb.size == (560,592)
        assert ImageChops.difference(front.convert("RGB"), thumb.convert("RGB")).crop((90,30,480,530)).getbbox()
    assert max(r["padDistance"] for r in timeline if r["phase"] == "flash") > 0.8
    closing = [r["padDistance"] for r in timeline if r["phase"] == "hold"]
    assert all(b <= a+0.001 for a,b in zip(closing, closing[1:]))
    # Units match the rig. The wrist travels less than one proximal middle phalanx on entry.
    entry = [r["wrist"] for r in timeline if r["phase"] in ("gather","receive","hold")]
    assert math.dist(entry[0],entry[-1]) < 0.94
    assert max(math.dist(a,b) for a,b in zip(entry,entry[1:])) < 0.10
    with Image.open(depth/"snap-3d.gif") as gif:
        assert gif.n_frames==80 and gif.size==(384,416)
        with Image.open(depth/"snap-flick.gif") as slow:
            assert slow.n_frames == 19 and slow.info["loop"] == 0
            start = next(i for i, row in enumerate(timeline) if row["verified"]) - 5
            for i in range(slow.n_frames):
                gif.seek(start+i)
                slow.seek(i)
                assert slow.info["duration"] == (450 if i == slow.n_frames-1 else 100)
                # Separate GIF palettes quantize the same source CGImage differently.
                hand = (90, 25, 300, 320)
                delta = ImageChops.difference(gif.convert("RGB").crop(hand), slow.convert("RGB").crop(hand))
                assert max(ImageStat.Stat(delta).mean) < 2
    with Image.open(depth/"three-quarter.png") as full, Image.open(depth/"profile.png") as side, Image.open(depth/"four.png") as four:
        # Different projections must change the silhouette, while a partial
        # session changes only mounted stones and their local reflections.
        def art(im): return im.convert("RGB").crop((0,0,560,560))
        def silhouette(im):
            rgb=art(im)
            bg=Image.new("RGB",rgb.size,rgb.getpixel((0,0)))
            return ImageChops.difference(rgb,bg).convert("L").point(lambda v: 255 if v>25 else 0)
        mask_delta=ImageChops.difference(silhouette(full),silhouette(side))
        assert mask_delta.histogram()[255] > 7000
        def hues(im):
            hsv=art(im).convert("HSV")
            counts=[0,0]
            for h,s,v in hsv.getdata():
                if s>96 and v>68:
                    if 135<h<167: counts[0]+=1
                    if 65<h<113: counts[1]+=1
            return counts
        blue_green=hues(full)
        assert all(a>b+70 for a,b in zip(blue_green,hues(four))), blue_green
    for stone in ["space","mind","reality","time","soul","power"]:
        with Image.open(depth/("crystal-"+stone+".png")) as strip:
            assert strip.size==(864,72)
            assert strip.convert("RGBA").getchannel("A").getextrema()==(0,255)
            frames_differ=ImageChops.difference(strip.crop((0,0,72,72)).convert("RGB"),
                            strip.crop((216,0,288,72)).convert("RGB"))
            assert frames_differ.getbbox()
    assert (depth/"orbit.png").stat().st_size>20000


def render(fallback=False):
    stamp = datetime.now(ZoneInfo("Asia/Seoul")).strftime("%Y%m%d-%H%M%S")
    root = Path(tempfile.mkdtemp(prefix=f"visual-{stamp}-" + ("fallback-" if fallback else ""), dir=BUILD))
    env = dict(INOTCH_SUPPORT=str(root / "Support"), INOTCH_BRAIN=str(root / "Brain"))
    frames = root / "frames"
    args = ["--render-visuals", str(frames)]
    print(root, flush=True)
    if fallback:
        binary = Path(subprocess.check_output([PROJECT / "scripts/build.sh", "--show-bin-path"], text=True).strip())
        cmd = [binary / "InfinityNotch", *args]
    else:
        cmd = ["/usr/bin/open", "-n", "-g", "-W", "--env", "INOTCH_SUPPORT=" + env["INOTCH_SUPPORT"],
               "--env", "INOTCH_BRAIN=" + env["INOTCH_BRAIN"], "--stderr", str(root / "app-errors.log"),
               APP, "--args", *args]
    with (root / "launch.log").open("w") as log:
        subprocess.run(cmd, cwd=PROJECT, env=os.environ | env, stdout=log, stderr=log, check=True, timeout=60)
    report = json.loads((frames / "frames.json").read_text())
    assert report["origin"] == "개발용 예시(MOCK)"
    with Image.open(frames / "notch-activation.gif") as rail:
        assert rail.n_frames == 86 and rail.info["loop"] == 0
        first = rail.convert("RGB")
        rail.seek(rail.n_frames - 1)
        delta = ImageChops.difference(first, rail.convert("RGB"))
        # The physical notch remains empty. Both wings change independently of the captions below.
        assert not delta.crop((200, 8, 480, 58)).getbbox()
        assert delta.crop((34, 8, 158, 58)).getbbox()
        assert delta.crop((530, 8, 652, 58)).getbbox()
    assert set(report["participants"]) == {"mind", "reality", "soul", "power"}
    if fallback:
        assert not report["loadedResources"], report["loadedResources"]
    else:
        # Verify each present artist asset against its source, including full and micro stones.
        stems = ["connection", "knowledge", "verification", "time", "intent", "execution"]
        wanted = [f"stones/{s}{suffix}" for s in stems for suffix in ["", "-micro"]]
        wanted += ["gauntlet/pose-" + pose for pose in ["rest", "receive", "hold", "release"]]
        wanted += ["brain/second-brain@2x"]
        present = set()
        for stem in wanted:
            original = PROJECT / "assets/graphics" / (stem + ".png")
            bundled = APP / "Contents/Resources" / original.name
            if original.exists():
                assert original.read_bytes() == bundled.read_bytes()
                present.add(original.stem)
            else:
                assert not bundled.exists()
        assert set(report["loadedResources"]) == present, report["loadedResources"]
    full_set = {"space", "mind", "reality", "time", "soul", "power"}
    assert set(report["fullParticipants"]) == full_set
    poses = ["closing", "flick", "hold", "receive", "release", "rest"]
    assert report["gauntletPoses"] == ([] if fallback else poses)
    if not fallback:
        art = PROJECT / "Sources/GauntletArt"
        for name in ["sockets.json","gesture.json"] + [f"{p}-{state}.png" for p in poses for state in ("empty", "set")]:
            assert (art / name).read_bytes() == (APP / "Contents/Resources/GauntletArt" / name).read_bytes()
    sequence = ["gather", "receive", "hold", "release", "flash", "returning", "complete", "noop", "failed", "attention"]
    assert [f["phase"] for f in report["frames"] if not f["reduced"]] == sequence
    assert [f["phase"] for f in report["frames"] if f["reduced"]] == ["hold", "complete"]
    with sqlite3.connect((root / "Brain/memory.db").as_uri() + "?mode=ro", uri=True) as db:
        statuses = dict(db.execute("SELECT snap_id,status FROM snapshots"))
        assert set(statuses.values()) == {"verified", "needs_attention"}
        assert list(db.execute("SELECT DISTINCT origin FROM events")) == [("dev_mock",)]
        full_receipt = report["fullPlayback"][-1]["snapID"]
        linked = db.execute("""SELECT DISTINCT es.stone FROM snapshot_ranges r
            JOIN events e ON e.session_key=r.session_key AND e.seq>r.from_seq AND e.seq<=r.to_seq
            JOIN event_stones es ON es.seq=e.seq WHERE r.snap_id=? AND r.session_key=?""",
                            (full_receipt,report["fullSession"]))
        assert {row[0] for row in linked} == full_set
    playback = report["playbackFrames"]
    gif = (frames / "snap-playback.gif").read_bytes()
    assert gif[:6] in {b"GIF87a", b"GIF89a"} and gif[-1:] == b";"
    assert len(playback) == 34 and all(item["file"] == "snap-playback.gif" for item in playback)
    assert list(dict.fromkeys(item["phase"] for item in playback)) == sequence[:7]
    for i, item in enumerate(playback):
        assert abs(item["time"] - i * 0.05) < 1e-6
        assert (item.get("outcome") == "verified") == (item["time"] >= 1)
    full_playback = report["fullPlayback"]
    assert len(full_playback) == 34 and all(f["file"] == "gauntlet-six.gif" for f in full_playback)
    assert [f["phase"] for f in full_playback] == [f["phase"] for f in playback]
    with Image.open(frames / "gauntlet-six.gif") as film:
        assert film.n_frames == 34 and "loop" not in film.info
        film.seek(19)
        idle = film.convert("RGB").crop((220,115,575,495))
        for i in (11,14,17):
            film.seek(i)
            diff = ImageChops.difference(film.convert("RGB").crop((220,115,575,495)), idle)
            assert sum(diff.convert("L").histogram()[25:]) > 80, (fallback,i)
    assert [f["pose"] for f in report["contactFrames"]] == ["hold", "flick", "release"]
    assert list(dict.fromkeys(f["pose"] for f in full_playback)) == ["receive","closing","hold","flick","release","rest"]
    assert all(f["outcome"] == "verified" for f in full_playback if f["pose"] in {"flick","release"})
    assert [f["phase"] for f in report["contactFrames"]] == ["hold", "release", "flash"]
    for item in report["frames"] + playback + full_playback + report["contactFrames"]:
        status = item.get("outcome")
        phase = item["phase"]
        if phase in {"release", "flash", "returning", "complete"}:
            assert status == "verified" and statuses[item["snapID"]] == "verified"
        elif phase in {"gather", "receive", "hold"}:
            assert status is None and item.get("snapID") is None
        elif phase == "attention":
            assert status == "needs_attention" and statuses[item["snapID"]] == status
        elif phase == "failed":
            assert status == "failed" and item["snapID"] not in statuses
        else:
            assert status == "noop"
    expected = {item["file"] for item in report["frames"]}
    expected.add("panel-context-high.png")
    assert (frames / "panel-context-high.png").read_bytes() != (frames / "panel.png").read_bytes()
    expected.update(["stones.png", "stones-later.png", "reduced-stones.png", "reduced-stones-later.png",
                     "panel.png", "gauntlet-four.png", "gauntlet-six.png", "gauntlet-contact.png", "sources-pending.png", "sources-verified.png", "notch.png", "virtual-notch.png", "micro-states.png", "snap-sequence.png", "settings-project-row.png", "settings-unlisted-row.png", "settings-presentation.png"])
    assert {p.name for p in frames.glob("*.png")} == expected
    # The project row must keep the panel's width: a row of buttons too wide for it grows the rendered image.
    assert struct.unpack(">II", (frames / "settings-project-row.png").read_bytes()[16:24])[0] == 840
    assert struct.unpack(">II", (frames / "settings-unlisted-row.png").read_bytes()[16:24])[0] == 840
    assert struct.unpack(">II", (frames / "settings-presentation.png").read_bytes()[16:24])[0] == 840
    for name in expected:
        data = (frames / name).read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n" and all(struct.unpack(">II", data[16:24])), name
    physical = struct.unpack(">II", (frames / "notch.png").read_bytes()[16:24])
    virtual = struct.unpack(">II", (frames / "virtual-notch.png").read_bytes()[16:24])
    # Native macOS capture uses the current backing scale (usually 1x or 2x).
    assert physical[0] * 33 == physical[1] * 313
    assert virtual[0] * 24 == virtual[1] * 140
    for name, equal in [("stones", False), ("reduced-stones", True)]:
        assert ((frames / (name + ".png")).read_bytes() == (frames / (name + "-later.png")).read_bytes()) == equal
    if not fallback:
        # These two final native frames have identical framing and lighting.
        # The two additional occupied settings must change; the other four must match.
        with Image.open(frames / "gauntlet-four.png") as four, Image.open(frames / "gauntlet-six.png") as six:
            side = (340 - 19) * 2
            left, top = (six.width - side) / 2, six.height - (340+12)*2
            sockets = json.loads((art / "sockets.json").read_text())
            for pose in poses:
                assert set(sockets[pose]) == full_set
                bounds = list(sockets[pose].values())
                for i,(x,y,w,h) in enumerate(bounds):
                    assert all(x+w <= a or a+c <= x or y+h <= b or b+d <= y for a,b,c,d in bounds[i+1:])
            for start,between,end in [("receive","closing","hold"), ("hold","flick","release")]:
                # The projected thumb travels on an arc. Check progress in the
                # direction of travel and bound the excursion along both axes.
                def thumb_center(pose):
                    x, y, w, h = sockets[pose]["time"]
                    return (x+w/2, y+h/2)
                a, b, c = map(thumb_center, [start,between,end])
                travel = math.dist(a,c)
                assert 0 < math.dist(a,b) < travel and 0 < math.dist(b,c) < travel, (a,b,c)
            for stone,(x,y,w,h) in sockets["rest"].items():
                box = (int(left+(x+w*.30)*side), int(top+(y+h*.30)*side),
                       int(left+(x+w*.70)*side), int(top+(y+h*.70)*side))
                a, b = four.crop(box).convert("RGB"), six.crop(box).convert("RGB")
                delta = sum(ImageStat.Stat(ImageChops.difference(a,b)).mean) / 3
                if stone in {"space","time"}:
                    assert delta > 24, (stone, delta)
                else:
                    assert delta < 1.0, (stone, delta)
                hsv = b.convert("HSV").split()[1]
                assert ImageStat.Stat(hsv).mean[0] > 68, stone
    else:
        # With no images installed, both empty settings must still lie on the SF hand.
        with Image.open(frames / "gauntlet-four.png") as four, Image.open(frames / "gauntlet-six.png") as six:
            side = (340 - 19)*2
            left, top = (six.width-side)/2, six.height-(340+12)*2
            for x,y,channel in [(0.45,0.43,2),(0.75,0.55,1)]:
                point = (round(left+x*side), round(top+y*side))
                r,g,b = four.convert("RGB").getpixel(point)
                color = six.convert("RGB").getpixel(point)
                assert r > g > b and r > 90, (point,r,g,b)
                assert color[channel] > color[0]+50, (point,color)
    if fallback:
        assert not (frames / "depth").exists()
    else:
        check_depth(frames, root)
        rig = json.loads((art/"rig.json").read_text())
        for pose in ("rest","receive","hold","release"):
            anchors = rig["poses"][pose]["anchors"]
            # Dorsal view of the left hand. Four knuckles run from little to
            # index, Time sits on the thumb, Mind sits below the central pair.
            knuckles = [anchors[s] for s in ("soul","reality","space","power")]
            assert all(a[0] < b[0] for a,b in zip(knuckles,knuckles[1:]))
            assert knuckles[-1][0] < anchors["time"][0]
            assert knuckles[1][0] < anchors["mind"][0] < knuckles[2][0]
            assert anchors["mind"][1] < anchors["time"][1] < min(p[1] for p in knuckles)
            for finger, seat in enumerate(knuckles):
                root = rig["poses"][pose]["joints"][f"joint{3*finger:02d}"][0]
                assert 0.28 < root[1] - seat[1] < 0.60
                assert seat == rig["poses"]["rest"]["anchors"][("soul","reality","space","power")[finger]]
        for asset in ["rig.json","rig.bin","studio.hdr","brushed-normal.png","brushed-rough.png"]:
            assert (art/asset).read_bytes() == (APP/"Contents/Resources/GauntletArt"/asset).read_bytes()
        for stem in ["space","mind","reality","time","soul","power"]:
            icon = "crystal-"+stem+".png"
            assert (art/icon).read_bytes() == (APP/"Contents/Resources/GauntletArt"/icon).read_bytes()
    print(f"{len(expected)} PNG · {len(playback)}프레임 GIF 2개 · {len(report['loadedResources'])}개 자산 · 원장과 연출 일치", flush=True)
    return frames


if __name__ == "__main__":
    normal = render()
    bare = render(fallback=True)
    if json.loads((normal / "frames.json").read_text())["loadedResources"]:
        assert any((normal / name).read_bytes() != (bare / name).read_bytes()
                   for name in ["stones.png", "snap-sequence.png", "panel.png"])
