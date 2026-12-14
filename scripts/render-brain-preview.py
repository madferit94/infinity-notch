"""Draw the proposed document view from an isolated check-sessions.py run."""
import json
import sqlite3
import sys
from datetime import datetime
from functools import lru_cache
from pathlib import Path
from zoneinfo import ZoneInfo

from PIL import Image, ImageDraw, ImageFont

repo = Path(__file__).resolve().parents[1]
run = Path(sys.argv[1]).resolve()
if not run.is_relative_to(repo / "build"):
    raise ValueError("Expected a development example inside build/")
brain = run / "Brain"
with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
    db.row_factory = sqlite3.Row
    assert db.execute("SELECT count(*) FROM events WHERE origin!='dev_mock'").fetchone()[0] == 0
    snapshot, = db.execute("SELECT * FROM snapshots WHERE status='verified'").fetchall()
    decision, = db.execute("SELECT * FROM decision_versions WHERE topic_key='storage'").fetchall()
    others = db.execute("SELECT kind,statement FROM decision_versions WHERE project_id=? AND topic_key!='storage' ORDER BY kind",
                        (decision["project_id"],)).fetchall()
    project = Path(db.execute("SELECT root_path FROM projects WHERE project_id=?", (decision["project_id"],)).fetchone()[0]).name
    names = [Path(row[0]).name for row in db.execute("SELECT root_path FROM projects ORDER BY root_path")]
    sources = []
    for delivery in json.loads(decision["sources_json"]):
        row = db.execute("""SELECT e.event_json, EXISTS(SELECT 1 FROM paseo_links l WHERE l.session_key=e.session_key)
                            FROM events e WHERE delivery_id=?""", (delivery,)).fetchone()
        event = json.loads(row[0])
        raw = Path("raw") / event["agentType"] / (event["sessionId"] + ".jsonl")
        lines = (brain/"snapshots"/snapshot["gen_dir"]/raw).read_text().splitlines()
        n, = [n for n,line in enumerate(lines,1) if json.loads(line)["deliveryId"] == delivery]
        assert decision["statement"] in json.loads(lines[n-1])["payload"]["text"]
        sources.append((event["agentType"], bool(row[1]), event["payload"]["text"].splitlines()[0], raw, n))
sources.sort(reverse=True)
assert len(sources) == 2 and len(others) == 2
clock = datetime.fromisoformat(snapshot["created_at"]).astimezone(ZoneInfo("Asia/Seoul")).strftime("%m.%d  %H:%M")
count = json.loads(snapshot["counts_json"])["events"]
scale = 2
im = Image.new("RGB", (1360*scale, 800*scale), "#1c1e22")
d = ImageDraw.Draw(im)
ink, body, dim, quiet = "#f0eee9", "#cbcbd0", "#a2a3ab", "#94969e"
line, accent = "#37393e", "#a5d4bc"

def box(x,y,w,h,fill,stroke=None,r=0):
    d.rounded_rectangle(tuple(int(n*scale) for n in (x,y,x+w,y+h)),radius=r*scale,fill=fill,outline=stroke,width=scale)

def path(points, color=dim, width=1):
    d.line([(round(x*scale),round(y*scale)) for x,y in points],fill=color,width=round(width*scale),joint="curve")

@lru_cache(None)
def font(sz,weight,mono):
    if mono:
        return ImageFont.truetype("/System/Library/Fonts/SFNSMono.ttf",sz*scale)
    return ImageFont.truetype("/System/Library/Fonts/AppleSDGothicNeo.ttc",sz*scale,index={0:2,1:4,2:6}[weight])

def text(x,y,s,sz=16,c=ink,w=0,mono=False):
    d.text((int(x*scale),int(y*scale)),s,font=font(sz,w,mono),fill=c,anchor="lt")

def ico(x,y,kind,c=dim):
    def draw(*pts): path([(x+a,y+b) for a,b in pts],c,1.6)
    if kind=="folder": draw((1,4),(7,4),(9,6),(17,6),(17,15),(1,15),(1,4))
    if kind=="file":
        draw((4,1),(11,1),(15,5),(15,17),(4,17),(4,1));draw((11,1),(11,5),(15,5));draw((7,10),(12,10))
    if kind=="clock":
        d.ellipse(((x+1)*scale,(y+1)*scale,(x+16)*scale,(y+16)*scale),outline=c,width=2*scale);draw((9,4),(9,9),(12,11))
    if kind=="search":
        d.ellipse((x*scale,y*scale,(x+11)*scale,(y+11)*scale),outline=c,width=2*scale);draw((10,10),(16,16))
    if kind=="arrow": draw((4,14),(14,4),(6,4));draw((14,4),(14,12))
    if kind=="check": draw((2,8),(6,12),(15,3))
    if kind=="todo": box(x+2,y+2,13,13,None,c,3)
    if kind=="layers":
        draw((1,6),(9,2),(17,6),(9,10),(1,6));draw((1,10),(9,14),(17,10));draw((2,14),(9,17),(16,14))

# Title bar and persistent navigation.
box(0,0,1360,57,"#23252a")
box(0,58,210,742,"#191b1e"); box(981,58,379,742,"#202226")
path([(0,57),(1360,57)],line);path([(210,58),(210,800)],line);path([(980,58),(980,800)],line)
for i,c in enumerate(("#ce726f","#d2af68","#7aa888")): box(19+i*18,24,10,10,c,r=5)
ico(94,20,"layers",accent);text(122,21,"Second Brain",17,ink,2)
box(1002,12,336,32,"#1a1c20","#3b3d44",7);ico(1015,20,"search",quiet)
text(1041,21,"지식과 출처 검색",14,dim);text(1298,21,"⌘ K",13,dim)
text(20,96,"보관함",13,quiet,1)
for y,icon,title in [(135,"clock","최근 변경"),(174,"layers","스냅 기록")]:
    ico(22,y-1,icon);text(52,y,title,16,body)
path([(20,224),(188,224)],line);text(20,250,"프로젝트",13,quiet,1)
for i,name in enumerate(names):
    y=282+40*i
    if name==project: box(10,y-6,190,34,"#29332f",r=6);box(10,y+2,3,17,accent,r=1)
    ico(23,y+1,"folder",accent if name==project else dim)
    text(52,y+2,name,17,ink if name==project else body,1 if name==project else 0)
path([(20,718),(188,718)],line);text(21,744,"개발용 예시(MOCK)",13,dim,1);text(21,767,"세컨드 브레인 화면 시안",12,quiet)

# Selected document, followed by neighboring records within the selected project.
text(252,90,"프로젝트   /   "+project+"   /   결정",14,dim)
box(252,155,80,26,"#293a31",r=5);text(264,161,"현재 결정",14,accent,1)
text(348,161,decision["topic_key"],13,quiet,mono=True)
text(250,202,decision["statement"],39,ink,2)
text(252,267,"근거 세션 2개    ·    최근 저장  "+clock,15,dim)
path([(252,312),(939,312)],line)
text(252,347,"결정한 이유",20,ink,2)
box(252,396,3,44,"#789c88",r=1);text(273,403,decision["reason"],24,body,1)
path([(252,482),(939,482)],line)
text(252,517,"이 프로젝트의 다른 기록",20,ink,2)
for i,row in enumerate(others):
    y=574+i*68
    is_todo=row['kind']=='todo'
    ico(254,y,"todo" if is_todo else "file",dim);text(285,y-1,row['statement'],18,body,1)
    text(285,y+24,"열린 할 일" if is_todo else "현재 결정",13,dim)
    path([(252,y+51),(939,y+51)],line)
ico(254,739,"file",quiet);text(280,741,"Markdown으로 열기",14,dim);ico(416,739,"arrow",quiet)

# Use the physical JSONL line from the same verified snapshot for each citation.
text(1008,91,"원본 출처",22,ink,2);text(1008,127,"이 결정을 남긴 두 세션",15,dim)
for i,(agent,via,excerpt,raw,n) in enumerate(sources):
    y=191+i*174
    box(1009,y,7,7,accent if agent=="codex" else "#c79f86",r=3)
    text(1030,y-4,{"codex":"Codex","claude":"Claude Code"}[agent],19,ink,2)
    if via:
        box(1164,y-6,83,23,"#303137",r=4);text(1173,y-1,"Paseo 경유",12,body)
    text(1030,y+31,"사용자 요청",13,dim)
    text(1030,y+54,excerpt,15,body)
    text(1030,y+77,"“"+decision["statement"]+"”",15,ink,1)
    text(1030,y+104,str(raw.parent)+"/",12,quiet,mono=True)
    text(1030,y+123,f"{raw.name}  ·  {n}행",13,accent)
    path([(1008,y+145),(1327,y+145)],line)
text(1008,559,"이 기록을 저장한 스냅",17,ink,2)
ico(1010,603,"check",accent);text(1038,601,"저장 검증 완료",16,accent,1)
text(1010,640,clock+" KST",14,body);text(1010,669,f"프로젝트 스냅  ·  작업 이벤트 {count}건",14,dim)
path([(1008,715),(1327,715)],line)
text(1008,743,"인계 문서 보기",15,body,1);ico(1123,741,"arrow",dim)

out=repo/"docs/planning/SECOND_BRAIN_PREVIEW.png"
im.resize((1700,1000),Image.Resampling.LANCZOS).save(out,optimize=True)
print(out)
