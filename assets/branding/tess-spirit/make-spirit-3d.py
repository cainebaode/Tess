"""Build the editable USD mesh and render Tess Mac assets. Requires numpy, OpenCV and Pillow."""
from pathlib import Path
from io import BytesIO
import math
import re
import struct
import xml.etree.ElementTree as ET

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

HERE = Path(__file__).resolve().parent
RESOURCES = HERE.parents[2] / 'V2/Tess/Resources'
BODY_COLOR = (0.59, 0.81, 0.37)
EYE_COLOR = (0.054, 0.20, 0.14)
S = 1000


def outline():
    path = ET.parse(HERE / 'tess-mark.svg').getroot()[0].attrib['d']
    values = np.asarray([float(n) for n in re.findall(r'-?\d+(?:\.\d+)?', path)]).reshape(-1, 2)
    a = values[0]
    points = []
    for b, c, d in values[1:].reshape(-1, 3, 2):
        for t in np.arange(20) / 20:
            points.append((1-t)**3*a + 3*t*(1-t)**2*b + 3*t*t*(1-t)*c + t**3*d)
        a = d
    return np.float32(points)


def depth(distance):
    # Rounded rim and a gently domed face. The curl stays thinner than the cheek.
    return 225 * math.sqrt(1 - math.exp(-max(0, distance) / 100))


def body():
    contour = outline()
    def distance(x, y):
        return cv2.pointPolygonTest(contour, (float(x), float(y)), True)
    samples = list(contour)
    for y in range(44, 970, 16):
        for x in range(60 + (y // 16 % 2) * 8, 974, 16):
            if distance(x, y) > 8:
                samples.append((x, y))
    # Extra rings close to the silhouette give the rim a rounded cross section.
    for inset in (2.5, 5):
        for i, point in enumerate(contour):
            tangent = contour[(i+1) % len(contour)] - contour[i-1]
            normal = np.array([-tangent[1], tangent[0]]) / np.linalg.norm(tangent)
            xy = point + normal * inset
            if distance(*xy) > 1:
                samples.append(xy)
    samples = np.float32(samples)
    triangulation = cv2.Subdiv2D((0, 0, S, S))
    triangulation.insert([tuple(map(float, p)) for p in samples])
    by_xy = {tuple(p): i for i, p in enumerate(samples)}
    front = []
    for tri in triangulation.getTriangleList().reshape(-1, 3, 2):
        if distance(*tri.mean(axis=0)) < 0 or any(tuple(p) not in by_xy for p in tri):
            continue
        front.append([by_xy[tuple(p)] for p in reversed(tri)])
    # Both sides share the boundary vertices, creating a single closed mesh.
    heights = [0 if i < len(contour) else depth(distance(*p)) for i, p in enumerate(samples)]
    points = [(x-500, 500-y, z) for (x, y), z in zip(samples, heights)]
    back = list(range(len(contour)))
    back.extend(range(len(points), 2*len(points)-len(contour)))
    points.extend([(x, y, -z) for x, y, z in points[len(contour):]])
    faces = front + [[back[k] for k in reversed(face)] for face in front]
    return (np.array(points), np.array(faces), BODY_COLOR), distance


def eye(cx, cy, distance):
    points = []
    faces = []
    # Place the oval on the actual surface normal at this point on the cheek.
    z = depth(distance(cx, cy))
    dx = (depth(distance(cx+1, cy)) - depth(distance(cx-1, cy))) / 2
    dy = (depth(distance(cx, cy+1)) - depth(distance(cx, cy-1))) / 2
    for lat in np.linspace(-math.pi/2, math.pi/2, 15):
        for lon in np.arange(32) * math.tau / 32:
            u, v = 30*math.cos(lat)*math.cos(lon), 49*math.sin(lat)
            x, y = u*0.985+v*0.174, v*0.985-u*0.174
            protrusion = 15*math.cos(lat)*math.sin(lon)
            points.append((cx+x-500, 500-cy-y, z + dx*x + dy*y + protrusion))
    for j in range(14):
        for i in range(32):
            a, b = j*32+i, j*32+(i+1)%32
            faces.extend([(a, b, a+32), (b, b+32, a+32)])
    return np.array(points), np.array(faces), EYE_COLOR


def normals(vertices, faces):
    tris = vertices[faces]
    cross = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    result = np.zeros_like(vertices)
    for col in faces.T:
        np.add.at(result, col, cross)
    return result / np.maximum(1e-9, np.linalg.norm(result, axis=1)[:, None])


def make_usd(meshes):
    def triples(array):
        return ', '.join('(%s)' % ', '.join(f'{n:.4f}' for n in row) for row in array)
    layers = ['#usda 1.0\n(\n    defaultPrim = "Tess"\n    upAxis = "Y"\n    metersPerUnit = 0.001\n)\ndef Xform "Tess"\n{']
    for name, (verts, faces, color) in meshes.items():
        layers.append(f'''    def Mesh "{name}" (
        prepend apiSchemas = ["MaterialBindingAPI"]
    )
    {{
        rel material:binding = </Tess/{name}Material>
        point3f[] points = [{triples(verts)}]
        int[] faceVertexCounts = [{', '.join(['3']*len(faces))}]
        int[] faceVertexIndices = [{', '.join(str(i) for i in faces.flat)}]
        normal3f[] normals = [{triples(normals(verts, faces))}] (interpolation = "vertex")
        uniform token subdivisionScheme = "none"
        color3f[] primvars:displayColor = [{triples([color])}]
    }}
    def Material "{name}Material"
    {{
        token outputs:surface.connect = </Tess/{name}Material/Surface.outputs:surface>
        def Shader "Surface"
        {{
            uniform token info:id = "UsdPreviewSurface"
            color3f inputs:diffuseColor = {triples([color])}
            float inputs:roughness = 0.72
            token outputs:surface
        }}
    }}''')
    (HERE / 'tess-spirit.usda').write_text('\n'.join(layers + ['}', '']))


def render(meshes, yaw, pitch, size):
    y, p = np.radians([yaw, pitch])
    rotation = np.array([[math.cos(y), 0, math.sin(y)], [0, 1, 0], [-math.sin(y), 0, math.cos(y)]])
    rotation = np.array([[1, 0, 0], [0, math.cos(p), -math.sin(p)], [0, math.sin(p), math.cos(p)]]) @ rotation
    pixels = np.zeros((size, size, 4), dtype=np.uint8)
    zbuf = np.full((size, size), -np.inf)
    sun = np.array([-0.48, 0.69, 0.55])
    half = sun + [0, 0, 1]
    half /= np.linalg.norm(half)
    for verts, faces, color in meshes.values():
        v = verts @ rotation.T
        n = normals(verts, faces) @ rotation.T
        xy = v[:, :2] * [size/1030, -size/1030] + size/2
        diffuse = np.clip(n @ sun, -0.45, 1)
        gloss = np.clip(n @ half, 0, 1)**25
        rim = (1-np.clip(n[:, 2], 0, 1))**3 * np.clip(n[:, 0]+0.15, 0, 1)
        rgb = 255*(np.array(color)*(0.78 + 0.36*diffuse[:, None]) + 0.087*gloss[:, None] + rim[:, None]*[0.04,0.10,0.08])
        for f in faces:
            a, b, c = xy[f]
            delta = b-a
            side = c-a
            det = delta[0]*side[1] - delta[1]*side[0]
            if det >= -1e-8:
                continue
            lo = np.maximum(0, np.floor(np.minimum(np.minimum(a,b),c))).astype(int)
            hi = np.minimum(size-1, np.ceil(np.maximum(np.maximum(a,b),c))).astype(int)
            if (hi < lo).any(): continue
            sl = np.s_[lo[1]:hi[1]+1, lo[0]:hi[0]+1]
            yy, xx = np.ogrid[lo[1]:hi[1]+1, lo[0]:hi[0]+1]
            x, y0 = xx + 0.5 - a[0], yy + 0.5 - a[1]
            u = (x*side[1] - y0*side[0])/det
            w = (delta[0]*y0 - delta[1]*x)/det
            z = v[f[0],2] + u*(v[f[1],2]-v[f[0],2]) + w*(v[f[2],2]-v[f[0],2])
            visible = (u >= 0) & (w >= 0) & (u+w <= 1) & (z >= zbuf[sl])
            shade = rgb[f[0]] + u[:,:,None]*(rgb[f[1]]-rgb[f[0]]) + w[:,:,None]*(rgb[f[2]]-rgb[f[0]])
            pixels[sl][visible,:3] = np.clip(shade[visible],0,255).astype(np.uint8)
            pixels[sl][visible,3] = 255
            zbuf[sl][visible] = z[visible]
    return Image.fromarray(pixels)


def make_icon(pose):
    n = 1024
    base = Image.new('RGBA', (n,n))
    draw = ImageDraw.Draw(base)
    draw.rounded_rectangle((72,72,952,952), radius=192, fill='#224939', outline='#45715A',width=6)
    spirit = pose.resize((780,780), Image.Resampling.LANCZOS)
    mask = Image.new('L', base.size)
    mask.paste(spirit.getchannel('A'), (115,150))
    shadow = Image.new('RGBA', base.size, '#122F26')
    shadow.putalpha(mask.filter(ImageFilter.GaussianBlur(18)))
    base.alpha_composite(shadow)
    base.alpha_composite(spirit, (115,115))
    # The face is less than four display pixels across in Finder's smallest icon.
    # Give each eye extra width before downsampling, keeping its mesh-derived center.
    small = base.copy()
    array = np.asarray(spirit)
    eye_mask = ((array[:,:,1] < 90) & (array[:,:,3] > 192)).astype('uint8')
    count, _, stats, centers = cv2.connectedComponentsWithStats(eye_mask)
    eye_draw = ImageDraw.Draw(small)
    for index in range(1, count):
        if stats[index, cv2.CC_STAT_AREA] > 200:
            x, y = centers[index] + 115
            eye_draw.ellipse((x-39, y-55, x+39, y+55), fill='#123526')
    chunks = []
    sizes = [('icp4',16), ('icp5',32), ('icp6',64), ('ic07',128), ('ic08',256),
             ('ic09',512), ('ic10',1024), ('ic11',32), ('ic12',64), ('ic13',256), ('ic14',512)]
    for kind, side in sizes:
        png = BytesIO()
        image = small if side <= 32 else base
        image.resize((side, side), Image.Resampling.LANCZOS).save(png, format='PNG')
        data = png.getvalue()
        chunks.append(struct.pack('>4sI', kind.encode(), 8+len(data)) + data)
    content = b''.join(chunks)
    (RESOURCES / 'Tess.icns').write_bytes(struct.pack('>4sI', b'icns', 8+len(content)) + content)


def main():
    torso, distance = body()
    meshes = {'Body': torso, 'LeftEye': eye(527,570,distance), 'RightEye': eye(698,543,distance)}
    make_usd(meshes)
    for suffix, yaw, pitch in [('',-4,0), ('Lean',5,1), ('Turn',15,2), ('Blink',-5,13)]:
        pose = render(meshes,yaw,pitch,1100 if not suffix else 640)
        pose.resize((384,384), Image.Resampling.LANCZOS).save(RESOURCES/f'TessAvatar{suffix}.png')
        # At 18 pt the two eye holes and a single high-contrast template carry the expression.
        rgba = np.array(pose.resize((128,128), Image.Resampling.LANCZOS))
        silhouette = rgba[:,:,3].astype(float) * np.clip((rgba[:,:,1].astype(float)-72)/62,0,1)
        menu = Image.new('RGBA',(128,128),'black')
        menu.putalpha(Image.fromarray(silhouette.astype('uint8')))
        menu.resize((72,72),Image.Resampling.LANCZOS).save(RESOURCES/f'TessMenuBar{suffix}.png')
        if not suffix:
            pose.resize((640,640),Image.Resampling.LANCZOS).save(RESOURCES/'TessMascot.png')
            make_icon(pose)


if __name__ == '__main__':
    main()
