import cv2,numpy as np,json
img=cv2.imread('../images/7.jpg'); H,W=img.shape[:2]
v=img.max(axis=2)
m=(v>185).astype(np.uint8)*255
m=cv2.morphologyEx(m,cv2.MORPH_CLOSE,cv2.getStructuringElement(cv2.MORPH_ELLIPSE,(3,3)))
# close the open forearm bottom
ys=np.where(m.any(axis=1))[0]; yb=ys.max()
row=np.where(m[yb-30])[0]; print('bottom',yb,row.min(),row.max())
cv2.line(m,(int(row.min()),yb-30),(int(row.max()),yb-30),255,4); m[yb-28:]=0
ff=m.copy(); cv2.floodFill(ff,np.zeros((H+2,W+2),np.uint8),(2,2),128)
sil=(ff!=128).astype(np.uint8)*255
# outline = middle of the neon line: erode the filled shape by half the line width
sil=cv2.erode(sil,cv2.getStructuringElement(cv2.MORPH_ELLIPSE,(3,3)))
cs,_=cv2.findContours(sil,cv2.RETR_EXTERNAL,cv2.CHAIN_APPROX_NONE)
c=max(cs,key=cv2.contourArea)[:,0,:].astype(float)
d=np.r_[0,np.cumsum(np.hypot(*np.diff(np.r_[c,c[:1]],axis=0).T))]; L=d[-1]
t=np.linspace(0,L,int(L/5),endpoint=False); cc=np.r_[c,c[:1]]
p=np.c_[np.interp(t,d,cc[:,0]),np.interp(t,d,cc[:,1])]
sig=2.5;r=8;x=np.arange(-r,r+1);g=np.exp(-x*x/(2*sig*sig));g/=g.sum()
p=np.c_[[np.convolve(np.r_[p[-r:,i],p[:,i],p[:r,i]],g,'valid') for i in range(2)]].T
json.dump(p.round(1).tolist(),open('outline7.json','w'))
J={'wrist':(385,880),'t':[(300,760),(215,640),(165,540),(125,478)],'i':[(318,560),(310,410),(300,330),(292,268)],
'm':[(412,560),(410,370),(404,290),(402,222)],'r':[(488,575),(494,410),(498,335),(500,272)],'p':[(546,610),(560,490),(568,435),(574,388)]}
json.dump(J,open('joints7.json','w'))
ov=img.copy(); cv2.polylines(ov,[p.astype(np.int32)],True,(0,0,255),2)
for k in 'timrp':
    pts=[J['wrist']]+J[k]
    for a,b in zip(pts,pts[1:]): cv2.line(ov,a,b,(255,255,255),2)
    for q in J[k]: cv2.circle(ov,q,6,(0,255,255),-1)
cv2.imwrite('check7.png',cv2.resize(ov,(384,688)))
