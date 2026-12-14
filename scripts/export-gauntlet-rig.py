"""Export the original Blender armor as grouped, indexed geometry for the native renderer.
Run with blender -b --factory-startup -P scripts/export-gauntlet-rig.py.
"""
from array import array
from collections import defaultdict
import json
from pathlib import Path
import runpy
import bpy
from mathutils import Vector

src = Path(__file__).resolve().parent
model = runpy.run_path(str(src / "model-gauntlet.py"))["build_hand"].__globals__
out = model["OUTPUT"]
bone, socket = model["bone"], model["socket"]
parts = {}
poses = {}
lengths = {}
pads = {}
palette = []
data = bytearray()


def label_new(before, name):
    for obj in set(bpy.context.scene.objects) - before:
        obj["rig_part"] = name


def record_bone(a, b, width, tip=False, thumb=False):
    name = f"joint{len(joints):02d}"
    a, b = Vector(a), Vector(b)
    direction, across, _ = model["finger_axes"](a,b,thumb)
    joints[name] = [list(a), list(direction), list(across)]
    if pose == "rest":
        lengths[name] = (b-a).length
        if tip:
            center,normal = model["finger_pad"](a,b,width,thumb)
            pads[name] = [list(center-a),list(normal)]
        before = set(bpy.context.scene.objects)
        bone(a, b, width, tip, thumb)
        label_new(before, name)


def record_socket(stone, center, rx, ry, angle):
    anchors[stone] = list(center)
    if pose != "rest":
        return
    before = set(bpy.context.scene.objects)
    socket(stone, center, rx, ry, angle)
    label_new(before, "thumbSetting" if stone == "time" else "armor")
    gem = model["gems"][stone]
    gem["rig_part"] = "gem-" + stone
    for vert in gem.data.vertices:
        vert.co.z = center[2] + (vert.co.z-center[2])*1.38
    # A closed pavilion catches rim light when the loose crystal tumbles on its way in.
    center = Vector(center)
    lower = [tuple(v.co) for v in list(gem.data.vertices)[:11]]
    lower.append(tuple(center + Vector((0, 0, -rx*.95))))
    pavilion = model["mesh"](stone+" pavilion", lower, [(i,11,(i+1)%11) for i in range(11)], gem.data.materials[0])
    pavilion["rig_part"] = "gem-" + stone


def write_array(values, kind):
    offset = len(data)
    a = array(kind, values)
    data.extend(a.tobytes())
    return offset


def material_index(mat):
    if mat.name not in materials:
        rgb = list(mat.diffuse_color)[:3]
        principled = mat.node_tree.nodes.get("Principled BSDF")
        materials[mat.name] = len(palette)
        palette.append(dict(name=mat.name, color=rgb, metal=principled.inputs["Metallic"].default_value,
                            roughness=principled.inputs["Roughness"].default_value))
    return materials[mat.name]


def dorsal_support():
    """A crowned underplate connects the raised fan plates and rivets to the side walls."""
    verts,faces=[],[]
    rows=[(-1.42,.67),(-1.15,.78),(-.70,.93),(-.25,1.045),(.37,1.075),(.78,1.03),(.94,.95)]
    cross=[(-1,-.10),(-1,.29),(-.94,.38),(-.78,.45),(-.45,.53),(0,.56),
           (.45,.53),(.78,.45),(.94,.38),(1,.29),(1,-.10)]
    for y,width in rows:
        for x,z in cross: verts.append((x*width,y,z))
    n=len(cross)
    for j in range(len(rows)-1):
        for i in range(n):
            a,b=j*n+i,j*n+(i+1)%n
            faces.append((a,b,b+n,a+n))
    faces.extend([tuple(reversed(range(n))),tuple(range(len(verts)-n,len(verts)))])
    model["mesh"]("Reinforced dorsal chassis",verts,faces,model["bronze"],.045,True)


def geometry():
    groups = defaultdict(list)
    for obj in bpy.context.scene.objects:
        groups[obj.get("rig_part", "armor")].append(obj)
    graph = bpy.context.evaluated_depsgraph_get()
    for name, objects in sorted(groups.items()):
        origin = Vector((0, 0, 0))
        if name in joints: origin = Vector(joints[name][0])
        if name.startswith("gem-"): origin = Vector(anchors[name[4:]])
        if name == "thumbSetting": origin = Vector(anchors["time"])
        vertices, indices, lookup = [], defaultdict(list), {}
        for obj in sorted(objects,key=lambda o:o.name):
            evaluated = obj.evaluated_get(graph)
            mesh = evaluated.to_mesh()
            mesh.calc_loop_triangles()
            world = evaluated.matrix_world
            normals = world.to_3x3().inverted().transposed()
            for tri in mesh.loop_triangles:
                dest = indices[material_index(mesh.materials[tri.material_index])]
                for loop, v in zip(tri.loops,tri.vertices):
                    position = world @ mesh.vertices[v].co - origin
                    normal = (normals @ mesh.corner_normals[loop].vector).normalized()
                    # Planar projection on the dominant face gives the side walls
                    # and top plates comparable brushed detail without UV stretching.
                    wp = world @ mesh.vertices[v].co
                    face = (normals @ tri.normal).normalized()
                    axis = max(range(3),key=lambda i:abs(face[i]))
                    uv = ((wp.y,wp.z),(wp.x,wp.z),(wp.x,wp.y))[axis]
                    key = tuple(round(n,5) for n in (*position,*normal,uv[0]*.72,uv[1]*.72))
                    if key not in lookup:
                        lookup[key] = len(vertices)//8
                        vertices.extend(key)
                    dest.append(lookup[key])
            evaluated.to_mesh_clear()
        vertex_offset = write_array(vertices,"f")
        elements = [dict(material=m,offset=write_array(ix,"I"),count=len(ix)) for m,ix in sorted(indices.items())]
        parts[name] = dict(offset=vertex_offset,count=len(vertices)//8,elements=elements)


model["bone"],model["socket"] = record_bone,record_socket
materials = {}
for pose in ("rest","receive","hold","release"):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    for key,name,color,metal,rough in [
            ("gold","hammered",(.48,.237,.055),.88,.32),("champagne","electrum",(.72,.405,.13),.93,.23),
            ("bronze","bronze",(.29,.128,.05),.85,.38),("patina","patina",(.13,.065,.028),.75,.42),
            ("edge","polished",(.82,.55,.26),.94,.18),("leather","leather",(.032,.023,.016),.12,.59),
            ("grip","oiled leather",(.14,.078,.044),.17,.56)]:
        model[key]=model["material"](name,color,metal,rough)
    model["gems"]={}
    joints,anchors={},{}
    tip = model["build_hand"](pose)
    poses[pose] = dict(joints=joints,anchors=anchors,tip=list(tip))
    if pose == "rest":
        dorsal_support()
        bpy.context.view_layer.update()
        geometry()
assert len(parts)==23 and len(poses["hold"]["anchors"])==6
(out/"rig.bin").write_bytes(data)
(out/"rig.json").write_text(json.dumps(dict(parts=parts,poses=poses,lengths=lengths,pads=pads,materials=palette),separators=(",",":")))
print("Exported",len(parts),"rig parts,",len(data),"bytes")

# An original HDR studio environment: black flags between long, bright softboxes
# create moving reflections on gold and on each polished gemstone facet.
import numpy as np
w,h=512,256
yy,xx=np.mgrid[0:h,0:w]
u,v=(xx+.5)/w,(yy+.5)/h
pixels=np.zeros((h,w,4),np.float32)
pixels[:,:,:3]=np.array([.09,.10,.14])+v[:,:,None]*.19
for x,y,wx,wy,color in [
        (.19,.61,.045,.25,(5.5,4.6,3.7)),(.78,.68,.023,.20,(4.0,4.7,6.0)),
        (.47,.87,.17,.06,(2.8,3.1,3.6)),(.58,.38,.08,.024,(1.9,.85,.31)),
        (.96,.57,.07,.13,(2.3,2.1,2.0))]:
    dx=np.abs((u-x+.5)%1-.5)/wx
    dy=np.abs(v-y)/wy
    pixels[:,:,:3]+=np.exp(-np.minimum(dx**6+dy**6,80))[:,:,None]*np.array(color)
pixels[:,:,3]=1
light=bpy.data.images.new("Original studio",width=w,height=h,float_buffer=True)
light.pixels.foreach_set(pixels.ravel())
light.file_format="HDR"
light.filepath_raw=str(out/"studio.hdr")
light.save()

# Height and roughness share the same forged grain. Periodic filtering keeps the
# small maps tileable across the larger lamellae and flared cuff.
rng=np.random.default_rng(2841)
n=384
grain=rng.normal(size=(n,n))
broad=grain.copy()
for stride in (1,3,6,9,13):
    broad=(broad+np.roll(broad,stride,0)+np.roll(broad,-stride,0)+np.roll(broad,stride,1)+np.roll(broad,-stride,1))/5
broad/=max(np.std(broad),.001)
brush=sum(np.roll(grain,k,1) for k in range(9))/3
height=.16*brush+.40*broad+.05*grain
for i in range(105):
    x,y=rng.integers(n,size=2)
    length=rng.integers(4,35)
    slope=rng.uniform(-.32,.32)
    for j in range(length):
        height[(y+round(slope*j))%n,(x+j)%n]-=.40*np.sin(np.pi*j/length)
dx=np.roll(height,-1,1)-np.roll(height,1,1)
dy=np.roll(height,-1,0)-np.roll(height,1,0)
normal=np.stack([-dx,-dy,np.ones_like(dx)],axis=-1)
normal/=np.linalg.norm(normal,axis=-1,keepdims=True)
rough=np.clip(.38+.055*broad+.04*brush,.18,.63)
def save_map(name,values):
    img=bpy.data.images.new(name,width=n,height=n,alpha=True)
    img.colorspace_settings.name="Non-Color"
    rgba=np.concatenate((values,np.ones((n,n,1))),axis=2)
    img.pixels.foreach_set(rgba.astype(np.float32).ravel())
    img.file_format="PNG"
    img.filepath_raw=str(out/name)
    img.save()
save_map("brushed-normal.png",normal*.5+.5)
save_map("brushed-rough.png",np.repeat(rough[:,:,None],3,axis=2))
