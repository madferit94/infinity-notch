"""Model original articulated armor and bake transparent sprites with the bundled socket map.
Run inside Blender with --background --factory-startup --python scripts/model-gauntlet.py.
The app ships the baked art; ordinary builds do not use Blender.
"""
from math import sin, cos, pi, sqrt, radians
from pathlib import Path
import json
import random
import bpy
import bmesh
from mathutils import Vector, Matrix
from bpy_extras.object_utils import world_to_camera_view

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "Sources/GauntletArt"
POSES = ("rest", "receive", "closing", "hold", "flick", "release")
SIDES = 40


def material(name, rgb, metal, rough, grain=False):
    mat = bpy.data.materials.new(name)
    mat.diffuse_color = (*rgb, 1)
    mat.use_nodes = True
    nodes, links = mat.node_tree.nodes, mat.node_tree.links
    bs = nodes.get("Principled BSDF")
    bs.inputs["Base Color"].default_value = (*rgb, 1)
    bs.inputs["Metallic"].default_value = metal
    bs.inputs["Roughness"].default_value = rough
    if grain:
        noise = nodes.new("ShaderNodeTexNoise")
        noise.inputs["Scale"].default_value = 155
        noise.inputs["Detail"].default_value = 2
        bump = nodes.new("ShaderNodeBump")
        bump.inputs["Strength"].default_value = .16
        bump.inputs["Distance"].default_value = .008
        links.new(noise.outputs["Fac"], bump.inputs["Height"])
        links.new(bump.outputs["Normal"], bs.inputs["Normal"])
        ramp = nodes.new("ShaderNodeValToRGB")
        ramp.color_ramp.elements[0].color = (*(c*.63 for c in rgb), 1)
        ramp.color_ramp.elements[1].color = (*(min(1,c*1.22) for c in rgb), 1)
        links.new(noise.outputs["Fac"], ramp.inputs["Fac"])
        links.new(ramp.outputs["Color"], bs.inputs["Base Color"])
    return mat


def mesh(name, verts, faces, mat, bevel=0, smooth=False):
    data = bpy.data.meshes.new(name)
    data.from_pydata(verts, [], faces)
    data.update()
    bm=bmesh.new()
    bm.from_mesh(data)
    if all(edge.is_manifold for edge in bm.edges):
        bmesh.ops.recalc_face_normals(bm,faces=list(bm.faces))
        bm.to_mesh(data)
    bm.free()
    obj = bpy.data.objects.new(name, data)
    bpy.context.collection.objects.link(obj)
    data.materials.append(mat)
    if smooth:
        for poly in data.polygons:
            poly.use_smooth = True
    if bevel:
        mod = obj.modifiers.new("Forged edges", "BEVEL")
        mod.width, mod.segments = bevel, 3
        normal = obj.modifiers.new("Face normals", "WEIGHTED_NORMAL")
        normal.keep_sharp = True
    return obj


def pipe(points, radius, mat, name="Raised inlay"):
    curve = bpy.data.curves.new(name, "CURVE")
    curve.dimensions, curve.bevel_depth, curve.bevel_resolution = "3D", radius, 2
    line = curve.splines.new("POLY")
    line.points.add(len(points)-1)
    for p, pos in zip(line.points, points):
        p.co = (*pos, 1)
    obj = bpy.data.objects.new(name, curve)
    bpy.context.collection.objects.link(obj)
    curve.materials.append(mat)
    return obj


def ellipsoid(name, pos, scale, mat):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=24, ring_count=12, location=pos)
    obj = bpy.context.object
    obj.name, obj.scale = name, scale
    obj.data.materials.append(mat)
    for poly in obj.data.polygons:
        poly.use_smooth = True
    return obj


def shell(name, rows, mat, bevel=.028, score=False):
    # Each cross section runs around the arm. Front lip dips into a chevron.
    verts, faces = [], []
    for y, width, depth, dip in rows:
        for i in range(SIDES):
            a = i*2*pi/SIDES
            x, z = sin(a), cos(a)
            verts.append((width*x, y-dip*max(0, z)**5, depth*z))
    for row in range(len(rows)-1):
        for i in range(SIDES):
            a, b = row*SIDES+i, row*SIDES+(i+1)%SIDES
            faces.append((a, a+SIDES, b+SIDES, b))
    faces.extend([tuple(range(SIDES)), tuple(reversed(range(len(verts)-SIDES,len(verts))))])
    mesh(name, verts, faces, mat, bevel, smooth=True)
    if score:
        for y,w,d,drop in (rows[0],rows[-1]):
            pipe([(w*sin(a*pi/60), y-drop*max(0,cos(a*pi/60))**5, d*cos(a*pi/60)) for a in range(-60,61)], .018, edge)


def plate(name, outline, height, mat, ridge=.06):
    # A crowned shield gives each forged plate broad facets that catch a strip light.
    cx = sum(p[0] for p in outline)/len(outline)
    cy = sum(p[1] for p in outline)/len(outline)
    def surface(x,y):
        return height(x,y) if callable(height) else height
    verts=[]
    for scale, depth in ((1,-.045),(1,0),(.82,.036)):
        for x,y in outline:
            xx, yy = cx+(x-cx)*scale, cy+(y-cy)*scale
            verts.append((xx,yy,surface(xx,yy)+depth))
    verts.append((cx,cy,surface(cx,cy)+ridge))
    n=len(outline)
    faces=[(j*n+i,j*n+(i+1)%n,(j+1)*n+(i+1)%n,(j+1)*n+i) for j in range(2) for i in range(n)]
    faces += [(2*n+i,2*n+(i+1)%n,3*n) for i in range(n)]
    faces += [tuple(reversed(range(n)))]
    return mesh(name,verts,faces,mat,.014)


def finger_axes(a, b, thumb):
    axis = (Vector(b)-Vector(a)).normalized()
    # Each nail keeps its dorsal side as the finger curls past a right angle.
    if thumb:
        across = axis.cross(Vector((.48, 0, .88))).normalized()
    else:
        across = (Vector((1, 0, 0)) - axis*axis.x).normalized()
    return axis, across, across.cross(axis).normalized()

def finger_pad(a, b, width, thumb):
    _, _, back = finger_axes(a,b,thumb)
    # This is the center vertex of the distal row of the grip pad below.
    return Vector(a).lerp(Vector(b),.87)-back*((.98-.18*.87)*width), -back


def bone(a, b, width, tip=False, thumb=False):
    a, b = Vector(a), Vector(b)
    axis, across, back = finger_axes(a, b, thumb)
    length = (b-a).length
    def local(t, x, z):
        return a + axis*(t*length) + width*(across*x + back*z)

    # A continuous, tapered glove under the interlocking plates. The wider,
    # flatter pulp faces the palm; the dorsal surface carries the metal.
    rings = [(-.13,.66),(-.055,.91),(.08,1.0),(.32,1.0),(.64,.94),(.86,.88)]
    rings += [(.96,.72),(1.015,.42),(1.035,.14)] if tip else [(1.02,.84),(1.105,.64)]
    verts, faces = [], []
    sides = 24
    for t,r in rings:
        for i in range(sides):
            angle = 2*pi*i/sides
            pad = .85 if sin(angle)<0 else .71
            verts.append(tuple(local(t,r*cos(angle),r*pad*sin(angle)-.04)))
    for j in range(len(rings)-1):
        for i in range(sides):
            k=j*sides+i
            q=j*sides+(i+1)%sides
            faces.append((k,q,q+sides,k+sides))
    faces += [tuple(reversed(range(sides))), tuple(range(len(verts)-sides,len(verts)))]
    mesh("Padded glove finger",verts,faces,leather,smooth=True)

    # A cupped plate wraps around each side and has a rolled free edge.
    # At the distal end the cap closes over the fingertip instead of ending in a point.
    profiles = [(-.12,.80),(-.055,1.04),(.07,1.11),(.20,1.07),(.49,1.02),(.72,.98)]
    profiles += [(.89,.90),(1.005,.59),(1.045,.19)] if tip else [(.88,.94),(1.025,.84),(1.06,.76)]
    sections = 19
    verts, faces = [], []
    for layer in (1,.92):
        for t,r in profiles:
            for i in range(sections):
                angle = radians(-108+216*i/(sections-1))
                # The back extends further over the hinge than the side flanges.
                edge_t=t + .06*max(0,cos(angle))*(1 if t>.7 else -1 if t<.10 else 0)
                verts.append(tuple(local(edge_t,layer*r*sin(angle),layer*r*.89*cos(angle)+.02)))
    strip = len(profiles)*sections
    for j in range(len(profiles)-1):
        for i in range(sections-1):
            k=j*sections+i
            faces += [(k,k+1,k+1+sections,k+sections),
                      (k+strip,k+sections+strip,k+sections+1+strip,k+1+strip)]
    rim = list(range(sections))
    rim += [j*sections+sections-1 for j in range(1,len(profiles))]
    rim += list(range(strip-2,strip-sections-1,-1))
    rim += [j*sections for j in reversed(range(1,len(profiles)-1))]
    for i,k in enumerate(rim):
        q=rim[(i+1)%len(rim)]
        faces.append((k,q,q+strip,k+strip))
    mesh("Overlapping finger plate",verts,faces,gold,.009,True)
    pipe([local(.095+.05*cos(a),1.09*sin(a),.99*cos(a)+.024)
          for a in (radians(-85+i*5) for i in range(35))],.013,edge,"Rolled plate rim")
    # A domed dorsal scute has a broad shoulder, narrow waist and rounded end.
    # Side flanges expose the leather flex crease where adjacent plates meet.
    scute = [(.14,.57),(.21,.76),(.35,.72),(.53,.58),(.72,.41),(.83,.17),(.85,.06)]
    verts,faces=[],[]
    for t,span in scute:
        for col in range(9):
            u=(col-4)/4
            x=u*span
            z=.95*sqrt(1-(x/1.09)**2)+.105*(1-u*u)*(1-abs(t-.45))-.10*(t-.14)
            verts.append(tuple(local(t+.03*(1-u*u),x,z)))
    for j in range(len(scute)-1):
        for i in range(8):
            k=j*9+i
            faces.append((k,k+1,k+10,k+9))
    mesh("Hammered dorsal scute",verts,faces,champagne,smooth=True)
    for side in (-1,1):
        pipe([local(t,side*x,z) for t,x,z in [(.23,.61,.82),(.35,.56,.86),(.51,.43,.89),(.67,.32,.92),(.78,.20,.94)]],
             .012,patina,"Stamped plate flute")
    # A convex grip pad covers the palmar side of the plate. Leave a soft
    # crease at the joint so the bent finger reads in side and palm views.
    verts,faces=[],[]
    for t,half in [(.14,.54),(.21,.78),(.47,.83),(.70,.76),(.87,.58),(.94,.31)]:
        for i in range(11):
            x=(i-5)*half/5
            z=-(.98-.18*t)*sqrt(1-(x/.99)**2)
            verts.append(tuple(local(t,x,z)))
    for j in range(5):
        for i in range(10):
            k=j*11+i
            faces.append((k,k+11,k+12,k+1))
    mesh("Supple grip pad",verts,faces,grip,smooth=True)
    for t in (.28,.39):
        pipe([local(t+.035*(1-u*u),u*.63,-(.99-.18*t)*sqrt(1-(u*.63/.99)**2))
              for u in (i/6 for i in range(-6,7))],.009,leather,"Grip crease")



def socket(stone,center,rx,ry,angle):
    # The setting is shared by the empty and mounted passes.
    center=Vector(center)
    rot=Matrix.Rotation(radians(angle),3,"Z")
    def point(x,y,z): return center+rot@Vector((x,y,z))
    def ring(spans,mat,name):
        n=32
        verts=[tuple(point(rx*s*cos(2*pi*i/n),ry*s*sin(2*pi*i/n),z)) for s,z in spans for i in range(n)]
        faces=[(j*n+i,j*n+(i+1)%n,(j+1)*n+(i+1)%n,(j+1)*n+i) for j in range(len(spans)-1) for i in range(n)]
        mesh(name,verts,faces,mat,.009,True)
    ring(((1.37,-.10),(1.41,-.035),(1.31,.02),(1.14,.085),(1.02,.072),(.91,.025)),champagne,"Recessed gold bezel")
    ring(((1.21,.044),(1.18,.071),(1.14,.077)),edge,"Setting lip")
    well=ellipsoid("Obsidian bed",tuple(center),(rx*1.02,ry*1.02,.05),leather)
    well.rotation_euler.z=radians(angle)
    colors={"space":(.009,.21,1),"reality":(.86,.008,.033),"mind":(1,.59,.009),
            "soul":(1,.16,.009),"power":(.44,.018,1),"time":(.012,.77,.13)}
    rgb=colors[stone]
    jewel=material(stone,rgb,.33,.14)
    bs=jewel.node_tree.nodes.get("Principled BSDF")
    bs.inputs["Emission Color"].default_value=(*rgb,1)
    bs.inputs["Emission Strength"].default_value=.10
    n=11
    verts=[]
    for scale,z,offset in [(1,.057,0),(.92,.102,.10),(.62,.20,.32),(.29,.235,.06)]:
        for i in range(n):
            a=2*pi*i/n+offset
            verts.append(tuple(point(rx*scale*cos(a)-.018*z,ry*scale*sin(a),z*(rx/.24)**.48)))
    faces=[]
    for j in range(3):
        for i in range(n):
            a,b=j*n+i,j*n+(i+1)%n
            faces.extend([(a,b,b+n),(a,b+n,a+n)])
    faces.append(tuple(range(3*n,4*n)))
    gem=mesh(stone,verts,faces,jewel)
    for light in [.23,.53,1.18,1.68]:
        c=tuple(min(1,k*light+.013*(light>1)) for k in rgb)
        m=material(stone+" facet",c,.32,.17)
        shader=m.node_tree.nodes.get("Principled BSDF")
        shader.inputs["Transmission Weight"].default_value=.12
        shader.inputs["Coat Weight"].default_value=.32
        shader.inputs["Coat Roughness"].default_value=.11
        shader.inputs["Emission Color"].default_value=(*c,1)
        shader.inputs["Emission Strength"].default_value=.09
        gem.data.materials.append(m)
    for poly in gem.data.polygons:
        poly.material_index=[0,1,0,2,0,3,2,0,4,0,1,3,0][(poly.index*7)%13]
    # Four claws cast real shadows across each gem. Their tips remain visible
    # in both exposures when a stone flies into or out of the setting.
    for a in (0.62,2.49,3.82,5.55):
        ring_path=[point(rx*r*cos(a),ry*r*sin(a),z) for r,z in [(1.27,.024),(1.10,.085),(.92,.116)]]
        pipe(ring_path,.019 if stone=="mind" else .014,edge,"Claw")
        ellipsoid("Claw tip",ring_path[-1],(.022,.025,.018),champagne)
    gems[stone]=gem


def glove_palm():
    # Smooth cross sections from the wrist through the asymmetric radial saddle
    # to the knuckle arch. Both thumb web and palm heel belong to this one surface.
    rows=[(-1.48,.66,.69,.38,.39),(-1.10,.72,.83,.43,.47),
          (-.74,.84,1.01,.47,.53),(-.37,.96,1.19,.49,.57),
          (0,1.04,1.30,.49,.59),(.30,1.07,1.39,.48,.56),
          (.55,1.04,1.31,.46,.50),(.76,.98,1.12,.42,.43),
          (.91,.84,.98,.34,.36),(1.08,.52,.77,.24,.27)]
    def surface(row,angle):
        y,ulnar,radial,dorsal,depth=row
        x,z=sin(angle),cos(angle)
        back=dorsal*z if z>=0 else depth*z*(.72+.45*abs(x))
        return (x*(radial if x>0 else ulnar), y+.065*z, back-.035)
    verts=[surface(row,2*pi*i/SIDES) for row in rows for i in range(SIDES)]
    faces=[]
    for j in range(len(rows)-1):
        for i in range(SIDES):
            q=(i+1)%SIDES
            faces.append((j*SIDES+i,(j+1)*SIDES+i,(j+1)*SIDES+q,j*SIDES+q))
    faces.extend([tuple(range(SIDES)),tuple(reversed(range(len(verts)-SIDES,len(verts))))])
    palm=mesh("Anatomical glove palm and thumb web",verts,faces,grip,smooth=True)
    palm.modifiers.new("Soft palm contours","SUBSURF").levels=2
    for j in (2,3,5,6):
        pts=[]
        for i in range(23):
            u=i/22
            a=radians(86+83*u)
            v=Vector(surface(rows[j],a)).lerp(Vector(surface(rows[j+1],a)),.15+.58*u*u)
            pts.append(v+Vector((sin(a)*.009,0,cos(a)*.009)))
        pipe(pts,.013,leather,"Thumb saddle stitching")


def build_hand(pose):
    glove_palm()
    # Overlapping flared forearm armour; stepped edges and bright raised borders.
    for i,(y,w,d) in enumerate([(-3.12,1.14,.61),(-2.84,1.08,.60),(-2.44,.99,.55),(-2.07,.90,.51),(-1.74,.84,.47),(-1.44,.82,.46)]):
        shell("Fluted cuff",[(y,w,d,.22),(y+.08,w+.015,d+.022,.22),(y+.30,w-.035,d-.015,.18),(y+.44,w-.075,d-.06,.15)],gold if i%3 else bronze,.023,True)
    for sign in [-1,1]:
        # Long embossed spear panels break across the overlapping cuff rings.
        path=[(.02,-3.16),(.44,-2.91),(.79,-2.39),(.71,-2.26),(.39,-2.66),(.13,-2.81)]
        plate("Greave spear",[(sign*x,y) for x,y in path],lambda x,y: .65-.27*x*x,champagne)
        pipe([(sign*x,y,.68-.27*x*x) for x,y in [(.14,-3.03),(.45,-2.81),(.70,-2.49)]],.021,edge)
    shell("Dorsal plate foundation",[(-1.44,.78,.44,.20),(-1.03,.88,.51,.14),(-.23,1.12,.54,.05),(.52,1.07,.48,0),(.77,.95,.36,0)],bronze,.04)
    def height(x,y): return .57-.17*x*x
    # Symmetrical engraved vanes surround the much larger dorsal setting.
    for sign in (-1,1):
        designs=[
            ([(.06,-1.63),(.53,-1.31),(.87,-.79),(1.03,-.06),(.80,-.32),(.57,-.76),(.32,-.95)],gold),
            ([(.06,-1.29),(.24,-.82),(.52,-.58),(.86,-.18),(.72,-.65),(.48,-.96)],champagne),
            ([(.12,-.10),(.25,.40),(.74,.89),(1.06,.94),(.96,.48),(.61,.19),(.49,-.13)],gold),
            ([(.47,-.34),(.77,-.03),(1.03,.24),(1.08,-.05),(.86,-.38),(.66,-.57)],patina),
        ]
        for outline,mat in designs:
            plate("Forged dorsal vane",[(sign*x,y) for x,y in outline],height,mat,.095)
        for curve in [[(.10,-1.43),(.39,-1.16),(.61,-.94),(.81,-.56)],
                      [(.19,.34),(.42,.55),(.67,.72),(.92,.81)],
                      [(.53,-.29),(.76,-.13),(.98,.08)]]:
            pipe([(sign*x,y,height(x,y)+.080) for x,y in curve],.014,edge)
        for x,y in [(.78,-.73),(.98,.39),(.61,-1.19)]:
            ellipsoid("Inlaid stud",(sign*x,y,height(x,y)+.055),(.043,.043,.029),edge)
    # Chased ornament is cut in pairs. A narrow bright shoulder sits beside
    # each dark groove and remains legible under oblique illumination.
    for sign in [-1,1]:
        for index in range(3):
            shift=index*.056
            line=[(.16+shift,-1.16),(.34+shift,-.92),(.54+shift,-.71),(.72+shift,-.39)]
            for offset,radius,mat in [(0,.014,patina),(.021,.008,edge)]:
                pipe([(sign*(x+offset),y,height(x,y)+.086) for x,y in line],radius,mat,"Chased dorsal groove")
        for y,w,d in [(-2.93,1.10,.62),(-2.54,1.01,.57),(-2.16,.92,.54),(-1.83,.85,.50)]:
            for i in range(2):
                curve=[(.18,y-.08+i*.055),(.38,y+.003+i*.055),(.63,y+.18+i*.055),(.80,y+.26+i*.055)]
                pipe([(sign*x*w,yy,d*sqrt(1-x*x)+.024) for x,yy in curve],.014,patina,"Cuff engraving")
            for x in (.86,):
                ellipsoid("Bronze cuff pin",(sign*x*w,y+.045,d*sqrt(1-x*x)+.02),(.039,.035,.032),edge)
    # Fine tool marks are sparse and deterministic, so the four plates keep
    # the same patina under successive poses.
    rng=random.Random(42)
    for i in range(54):
        x=rng.uniform(-.86,.86)
        y=rng.uniform(-1.18,.72)
        dx=rng.uniform(.011,.048); dy=rng.uniform(.005,.038)
        pipe([(x,y,height(x,y)+.049),(x+dx,y+dy,height(x+dx,y+dy)+.049)],.0035,bronze,"Tool mark")
    # Crossways knuckle shield, beneath four distinct back-of-finger sockets.
    socket("mind",(-.01,-.16,.685),.285,.39,-13)
    xs=[-.89,-.38,.18,.76]
    ys=[.76,1.02,1.23,1.11]
    heights=[.09,.18,.22,.15]
    lengths=[1.49,1.86,2.05,1.84]
    widths=[.225,.254,.263,.257]
    angles={"receive":[(7,14,24),(5,12,21),(4,10,18),(6,13,22)],
            "rest":[(12,24,38),(9,20,32),(7,16,27),(8,17,26)],
            "hold":[(38,99,154),(33,88,141),(55,129,174),(22,53,78)],
            "release":[(58,119,166),(50,110,155),(102,172,211),(12,29,48)]}
    # Intermediate exposures use interpolated joint angles, with a rigid segment length.
    start,end,t={"closing":("receive","hold",.55), "flick":("hold","release",.54)}.get(pose,(pose,pose,0))
    def mix(a,b): return a+(b-a)*t
    def spread(j,action,segment):
        if action in ("rest","receive"): return [-.40,-.15,.035,.28][j]
        if action=="hold" and j==2: return (.39,.63,.78)[segment]
        if action=="hold" and j==3: return -.08
        if action=="hold" and j==0: return (.0,.09,.13)[segment]
        if action=="hold" and j==1: return .035
        return [-.24,-.075,.055,.19][j]
    middle_hold=Vector((xs[2],ys[2],heights[2]))
    for k,(length,angle) in enumerate(zip([.46,.31,.23],angles["hold"][2])):
        distal_start=middle_hold.copy()
        middle_hold += Vector((spread(2,"hold",k),cos(radians(angle)),-sin(radians(angle)))).normalized()*lengths[2]*length
    middle_contact,_=finger_pad(distal_start,middle_hold,widths[2]*(1-2*.087),False)
    for j,(stone,x,y,total,width) in enumerate(zip(["soul","reality","space","power"],xs,ys,lengths,widths)):
        a=Vector((x,y,heights[j]))
        # Four separate knuckle saddles follow the metacarpal arch. Their
        # proximal ends overlap the backplate and cover the roots of the fingers.
        knuckle=ellipsoid("Armored knuckle", (x,y-.055,heights[j]+.08),
                          (width*1.18,width*1.75,width*1.20),bronze)
        knuckle.rotation_euler.z=radians((-12,-5,3,9)[j])
        lower_x=x*.63
        outline=[(lower_x-.085,.20),(x-width*.93,y-.31),(x-width*.98,y-.05),
                 (x,y+.18),(x+width*.96,y-.05),(x+width*.91,y-.28),(lower_x+.085,.20)]
        z=heights[j]+.32
        plate("Metacarpal scale",outline,lambda xx,yy: z+.035-.12*(xx-x)**2+.05*(1-yy),gold,.05)
        pipe([(lower_x,.23,z+.065),(x*.82,y-.39,z+.095),(x,y-.15,z+.08)],.018,edge,"Dorsal ridge")
        for k,fraction in enumerate([.46,.31,.23]):
            theta=mix(angles[start][j][k],angles[end][j][k])
            side=mix(spread(j,start,k),spread(j,end,k))
            b=a+Vector((side,cos(radians(theta)),-sin(radians(theta)))).normalized()*total*fraction
            bone(a,b,width*(1-k*.087),k==2)
            if j==2 and k==2: middle_tip,_=finger_pad(a,b,width*(1-k*.087),False)
            a=b
        # The entire bezel sits on the dorsal plate, wristward of the flexing joint.
        seat_y = .46 + .48*(y-ys[0])
        socket(stone,(x*.94,seat_y,max(z+.085,.64-.10*x*x)),width*.78,width*.87,(-15,-6,4,14)[j])
    base=Vector((.83,-.18,-.01))
    neutral=[base,Vector((1.46,.39,.06)),Vector((1.71,1.025,.04)),Vector((1.71,1.475,-.02))]
    sizes=[(b-a).length for a,b in zip(neutral,neutral[1:])]
    # Oppose the thumb from its base; solve the last two links on a fixed-length
    # triangle, with the hinge outside the palm so both pads meet at the middle tip.
    knuckle=base+Vector((.60,.48,-.20)).normalized()*sizes[0]
    # Align the fleshy pad surfaces while allowing the ends of the hard caps
    # to pass one another. Forcing the two centerline tips together produces a pointed ring.
    end_point=middle_contact.copy()
    for _ in range(24):
        reach=end_point-knuckle
        distance=reach.length
        assert abs(sizes[1]-sizes[2]) < distance < sizes[1]+sizes[2]
        axis=reach.normalized()
        pole=Vector((1,.6,.04))
        outward=(pole-axis*pole.dot(axis)).normalized()
        along=(sizes[1]**2-sizes[2]**2+distance**2)/(2*distance)
        hinge=knuckle+axis*along+outward*sqrt(sizes[1]**2-along**2)
        pad,_=finger_pad(hinge,end_point,.25,True)
        error=middle_contact-pad
        if error.length < .00001: break
        end_point+=error
    guides={"rest":neutral, "hold":[base,knuckle,hinge,end_point],
            "receive":[base,Vector((1.53,.32,.07)),Vector((1.86,.93,.09)),Vector((1.94,1.37,.03))],
            "release":[base,Vector((1.55,.27,.03)),Vector((1.96,.75,-.13)),Vector((2.17,1.11,-.30))]}
    thumb=[base]
    for i,size in enumerate(sizes):
        a=(guides[start][i+1]-guides[start][i]).normalized()
        b=(guides[end][i+1]-guides[end][i]).normalized()
        thumb.append(thumb[-1]+a.slerp(b,t)*size)
    for i in range(3):
        bone(thumb[i],thumb[i+1],(.34,.29,.25)[i],i==2,thumb=True)
    # Seat Time on the thumb base armor. Keep the moving hinge and the tip free.
    thumb_socket=base.lerp(thumb[1],.66)+Vector((.065,0,.29))
    socket("time",thumb_socket,.188,.225,-27)
    if pose=="hold":
        pad,_=finger_pad(thumb[-2],thumb[-1],.25,True)
        assert (pad-middle_tip).length < .001
    return middle_tip


def setup():
    scene=bpy.context.scene
    scene.render.engine="CYCLES"
    scene.cycles.samples=20
    scene.cycles.use_denoising=True
    scene.render.resolution_x=scene.render.resolution_y=700
    scene.render.resolution_percentage=100
    scene.render.film_transparent=True
    scene.render.image_settings.color_mode="RGBA"
    scene.world=bpy.data.worlds.new("Studio fill")
    scene.world.use_nodes=True
    scene.world.node_tree.nodes["Background"].inputs[0].default_value=(.32,.37,.50,1)
    scene.world.node_tree.nodes["Background"].inputs[1].default_value=.27
    cam_data=bpy.data.cameras.new("Portrait lens")
    cam=bpy.data.objects.new("Lens",cam_data)
    bpy.context.collection.objects.link(cam)
    target=Vector((.23,-.02,.04))
    cam.location=target+Vector((2.9,1.45,14))
    cam.rotation_euler=(target-cam.location).to_track_quat("-Z","Y").to_euler()
    # Track-quat's world-up is Z. Preserve the model's forearm-up composition.
    forward=(cam.location-target).normalized()
    right=Vector((1,.12,0))
    right=(right-forward*right.dot(forward)).normalized()
    up=forward.cross(right)
    cam.rotation_euler=Matrix((right,up,forward)).transposed().to_euler()
    cam_data.type="ORTHO"
    cam_data.ortho_scale=6.94
    scene.camera=cam
    def softbox(pos,color,energy,width,length):
        data=bpy.data.lights.new("Stripbox","AREA")
        data.shape="RECTANGLE"
        data.color,data.energy,data.size,data.size_y=color,energy,width,length
        obj=bpy.data.objects.new("Stripbox",data)
        bpy.context.collection.objects.link(obj)
        obj.location=pos
        obj.rotation_euler=(-Vector(pos)).to_track_quat("-Z","Y").to_euler()
    softbox((-3.6,3.2,5.7),(1,.91,.76),570,2,6)
    softbox((4.2,.3,2.4),(.66,.79,1),460,1.2,5)
    softbox((-2.6,-2.4,.5),(1,.51,.20),210,.7,3.8)
    softbox((.4,4.8,-1.5),(1,.83,.57),620,3,2)
    softbox((.3,-3.6,5),(1,.91,.83),125,2.7,1)
    return scene,cam


def bake(pose):
    global gold,bronze,champagne,edge,patina,leather,grip,gems
    bpy.ops.wm.read_factory_settings(use_empty=True)
    gold=material("Hammered antique gold",(.55,.266,.069),.92,.285,True)
    champagne=material("Raised electrum",(.71,.403,.135),.96,.255,True)
    bronze=material("Bronze substrate",(.27,.115,.039),.88,.35,True)
    patina=material("Recess patina",(.135,.074,.042),.85,.36,True)
    edge=material("Burnished edges",(.9,.65,.31),.97,.19)
    leather=material("Blackened articulated lining",(.032,.024,.018),.36,.48,True)
    grip=material("Oiled palm leather",(.14,.078,.044),.17,.56,True)
    gems={}
    middle_tip=build_hand(pose)
    scene,cam=setup()
    bpy.context.view_layer.update()
    output={}
    for name,gem in gems.items():
        points=[world_to_camera_view(scene,cam,gem.matrix_world@v.co) for v in gem.data.vertices]
        xs=[p.x for p in points]; ys=[1-p.y for p in points]
        pad=3/scene.render.resolution_x
        output[name]=[round(v,6) for v in (min(xs)-pad,min(ys)-pad,max(xs)-min(xs)+2*pad,max(ys)-min(ys)+2*pad)]
    for occupied in (False,True):
        for gem in gems.values(): gem.hide_render=not occupied
        scene.render.filepath=str(OUTPUT/(pose+("-set" if occupied else "-empty")+".png"))
        bpy.ops.render.render(write_still=True)
    contact=world_to_camera_view(scene,cam,middle_tip)
    return output, [round(contact.x,6),round(1-contact.y,6)]


if __name__=="__main__":
    OUTPUT.mkdir(exist_ok=True)
    sockets,tips={},{}
    for pose in POSES:
        sockets[pose],tips[pose]=bake(pose)
    (OUTPUT/"gesture.json").write_text(json.dumps({"fingerContact":tips["hold"]},indent=2)+"\n")
    (OUTPUT/"sockets.json").write_text(json.dumps(sockets,indent=2)+"\n")
