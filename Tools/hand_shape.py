import json, numpy as np
P=np.array(json.load(open('outline7.json')),float)
# resample to ~170 evenly spaced points
d=np.r_[0,np.cumsum(np.hypot(*np.diff(np.r_[P,P[:1]],axis=0).T))]; L=d[-1]
N=340; t=np.linspace(0,L,N,endpoint=False); PP=np.r_[P,P[:1]]
P=np.c_[np.interp(t,d,PP[:,0]),np.interp(t,d,PP[:,1])]
# Deeper gaps between the four fingers (phone round 10: the gaps stopped short, worst between
# the ring and little fingers): the bottom of each gap goes down toward the knuckles, its walls
# stretched with it, tapering off up the fingers.
TIPS_X=[292,402,500,574]
for x0,x1,depth in [(TIPS_X[0],TIPS_X[1],26),(TIPS_X[1],TIPS_X[2],30),(TIPS_X[2],TIPS_X[3],38)]:
    inside=[i for i in range(N) if x0+10<P[i,0]<x1-10 and P[i,1]<700]
    bottom=max(inside,key=lambda i:P[i,1])
    arc=np.r_[0,np.cumsum(np.hypot(*np.diff(np.r_[P,P[:1]],axis=0).T))]
    R=70.0
    for i in range(N):
        d=abs(arc[i]-arc[bottom]); d=min(d,arc[-1]-d)
        if d<R: P[i,1]+=depth*(1-d/R)**1.5
Jd=json.load(open('joints7.json'))
J=[Jd['wrist']]+Jd['t']+Jd['i']+Jd['m']+Jd['r']+Jd['p']
J=np.array(J,float)
unit=np.linalg.norm(J[9]-J[0])
kn=(J[5]+J[9]+J[13]+J[17])/4; u=(kn-J[0])/np.linalg.norm(kn-J[0])
F=J[0]-u*250; J=np.vstack([J,F]); forearm=250/unit
bones=[(0,1),(1,2),(2,3),(3,4),(0,5),(5,6),(6,7),(7,8),(0,9),(9,10),(10,11),(11,12),(0,13),(13,14),(14,15),(15,16),(0,17),(17,18),(18,19),(19,20),(5,9),(9,13),(13,17),(0,21)]
FINGER_BONES={1,2,3,5,6,7,9,10,11,13,14,15,17,18,19}
def segdist(p,a,b):
    ab=b-a; tt=np.clip(np.dot(p-a,ab)/np.dot(ab,ab),0,1); return np.linalg.norm(p-(a+ab*tt))
# orientation: make it counter-clockwise in a y-up sense
area=0.5*np.sum(P[:,0]*np.roll(P[:,1],-1)-np.roll(P[:,0],-1)*P[:,1])
if area>0: P=P[::-1]   # image y is down: positive area here = clockwise on screen
# Each part of the outline follows only its own finger (phone round 10: where two fingers
# nearly touch in the picture, part of the ring finger's edge followed the little finger and
# stood up as a wall when the little finger spread). The gaps' bottoms split the outline.
def bottom_between(xa,xb,ymax=700):
    inside=[i for i in range(N) if xa+10<P[i,0]<xb-10 and P[i,1]<ymax]
    return max(inside,key=lambda i:P[i,1])
tipx=[J[4][0],J[8][0],J[12][0],J[16][0],J[20][0]]
# The thumb's gap only between its last joint and the index knuckle: lower down is the palm's edge.
cuts=sorted([bottom_between(J[3][0],J[5][0],660)]+[bottom_between(tipx[f],tipx[f+1]) for f in range(1,4)])
def nearest(q): return int(np.argmin(np.hypot(*(P-q).T)))
tip_pt=[nearest(J[t]) for t in (4,8,12,16,20)]
region=[None]*N
for c in range(4):
    a0,a1=cuts[c],cuts[(c+1)%4]
    span=[(a0+j)%N for j in range(((a1-a0)%N)+1)]
    owners=[f for f in range(5) if tip_pt[f] in span]
    for i in span:
        if len(owners)==1: region[i]=owners[0]
        else: region[i]=0 if P[i][0]<J[0][0] else 4   # the long way round: thumb or little finger
FINGER_OF_BONE={k:(k//4 if k<20 else None) for k in range(len(bones))}
rows=[]
for i,p in enumerate(P):
    # Which bones a point may follow (phone round 9): not the line across the knuckles (the
    # gaps between the fingers turned into boxes when the fingers spread); below the wrist only
    # the forearm; and no bone the point lies behind the start of (the thumb's bone, run
    # backwards, swung the thumb side of the palm far out).
    def cost(k):
        a,b=bones[k]; ab=J[b]-J[a]; al=np.dot(p-J[a],ab)/np.dot(ab,ab)
        if k in (20,21,22): return 1e9
        if k != 23 and FINGER_OF_BONE[k] != region[i]: return 1e9
        below = p[1] > J[0][1] + 10
        if below != (k == 23): return 1e9
        if k != 23 and al < -0.05: return 1e6 + segdist(p,J[a],J[b])
        return segdist(p,J[a],J[b])
    ds=sorted((cost(k),k) for k in range(len(bones)))[:2]
    w=np.array([1.0,0.0])  # one bone per point: blending two bones buckled the line (phone round 8)
    ent=[]
    for (dist,k),wk in zip(ds,w):
        a,b=bones[k]; A,B=J[a],J[b]; ab=B-A; l=np.linalg.norm(ab); dd=ab/l; perp=np.array([-dd[1],dd[0]])
        sd=float(np.dot(p-A,perp)/unit)
        # Fingers a little slimmer than the picture's, so the gaps between them stay open
        # once the glow is round them (phone round 9: the fingers looked stuck together).
        if k in FINGER_BONES: sd*=0.82
        ent.append((k,float(wk),float(np.dot(p-A,dd)/l),sd))
    # outward normal in image space
    tg=P[(i+1)%N]-P[i-1]; n=np.array([tg[1],-tg[0]]); n/=np.linalg.norm(n)
    rows.append((ent,n))
# check outward sign using a point slightly outside: should lie outside polygon
import cv2
poly=P.astype(np.float32).reshape(-1,1,2)
flip=0
for i,(ent,n) in enumerate(rows):
    q=P[i]+n*4
    if cv2.pointPolygonTest(poly,(float(q[0]),float(q[1])),False)>0: flip+=1
if flip>N/2: rows=[(e,-n) for e,n in rows]
print('flip',flip)
# ear clipping
def cross(o,a,b): return (a[0]-o[0])*(b[1]-o[1])-(a[1]-o[1])*(b[0]-o[0])
idx=list(range(N)); tris=[]
sgn=np.sign(sum(cross(P[0],P[i],P[i+1]) for i in range(1,N-1)))
def inside(p,a,b,c):
    return cross(a,b,p)*sgn>=0 and cross(b,c,p)*sgn>=0 and cross(c,a,p)*sgn>=0
guard=0
while len(idx)>3 and guard<100000:
    guard+=1; done=False
    for k in range(len(idx)):
        i0,i1,i2=idx[k-1],idx[k],idx[(k+1)%len(idx)]
        a,b,c=P[i0],P[i1],P[i2]
        if cross(a,b,c)*sgn<=1e-9: continue
        if any(inside(P[j],a,b,c) for j in idx if j not in (i0,i1,i2)): continue
        tris.append((i0,i1,i2)); idx.pop(k); done=True; break
    if not done: print('stuck',len(idx)); break
tris.append(tuple(idx)); print('tris',len(tris),'points',N)
# preview of the triangulation for checking
img=cv2.imread('../images/7.jpg')
for tr in tris: cv2.polylines(img,[P[list(tr)].astype(np.int32)],True,(0,0,255),1)
cv2.imwrite('tris.png',cv2.resize(img,(384,688)))
# Swift output
def f(x): return f"{x:.4f}".rstrip('0').rstrip('.') if abs(x)>=1e-5 else "0"
lines=[]
lines.append("import simd\n")
lines.append("/// The hand's outline from the owner's neon hand picture (design/hand-reference-neon.jpg,")
lines.append("/// 2026-12-04), bound to the hand's joints so it bends with the real hand. Generated by")
lines.append("/// Tools/hand_shape.py: each outline point follows its two nearest bones (a weight, how far")
lines.append("/// along the bone, how far to its side in hand units: wrist to middle knuckle = 1).")
lines.append("enum HandShape {")
lines.append("    /// Bones as joint pairs; joint 21 is a point on the forearm (see `forearm`).")
lines.append("    static let bones: [(Int, Int)] = [" + ", ".join(f"({a}, {b})" for a,b in bones) + "]")
lines.append(f"    /// How far down the forearm joint 21 lies below the wrist, in hand units.")
lines.append(f"    static let forearm: Float = {f(forearm)}")
lines.append("    struct Binding { let bone: Int; let weight: Float; let along: Float; let side: Float }")
lines.append("    /// Per outline point: two bindings, then the outward normal in the picture (x toward the little finger, y toward the fingers).")
lines.append("    static let points: [(Binding, Binding, SIMD2<Float>)] = [")
for ent,n in rows:
    b=[f"Binding(bone: {k}, weight: {f(w)}, along: {f(al)}, side: {f(sd)})" for k,w,al,sd in ent]
    lines.append(f"        ({b[0]}, {b[1]}, SIMD2({f(n[0])}, {f(-n[1])})),")
lines.append("    ]")
lines.append("    /// The picture's perpendicular of each bone, (x toward the little finger, y toward the fingers).")
perps=[]
for a,b in bones:
    dd=(J[b]-J[a])/np.linalg.norm(J[b]-J[a]); perps.append((-dd[1],dd[0]))
lines.append("    static let bonePerpendiculars: [SIMD2<Float>] = [" + ", ".join(f"SIMD2({f(px)}, {f(-py)})" for px,py in perps) + "]")
lines.append("}")
open('HandShape.swift','w').write("\n".join(lines)+"\n")
