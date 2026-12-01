import math,json,sqlite3,urllib.request,urllib.parse,io,os,sys,concurrent.futures as cf
from PIL import Image
LAT0,LNG0=40.821,-73.9145
DLAT,DLNG=0.0028,0.0036
S,W,N,E=LAT0-DLAT,LNG0-DLNG,LAT0+DLAT,LNG0+DLNG
OUT='/home/claude/design/real/'
def tile(lat,lng,z):
    n=2**z;return int((lng+180)/360*n),int((1-math.asinh(math.tan(math.radians(lat)))/math.pi)/2*n)
def get(url,tries=3):
    for i in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url,headers={'User-Agent':'Mozilla/5.0 (CurbWatch design mockup)'}),timeout=40) as r: return r.read()
        except Exception as e: err=e
    print('FAIL',url,err);return None
# ---- imagery tiles (NYS ITS 2024)
jobs=[]
for z in (16,17,18,19):
    x0,y1=tile(S,W,z);x1,y0=tile(N,E,z)
    for x in range(x0,x1+1):
        for y in range(y0,y1+1): jobs.append((z,x,y))
print('tiles',len(jobs),file=sys.stderr)
def dl(j):
    z,x,y=j;p=f'{OUT}tiles/{z}_{x}_{y}.jpg'
    if os.path.exists(p):return j,True
    b=get(f'https://orthos.its.ny.gov/arcgis/rest/services/wms/2024/MapServer/tile/{z}/{y}/{x}')
    if not b:return j,False
    im=Image.open(io.BytesIO(b)).convert('RGB');im.save(p,quality=68,optimize=True);return j,True
with cf.ThreadPoolExecutor(8) as ex: res=list(ex.map(dl,jobs))
print('ok',sum(1 for _,k in res if k),'of',len(jobs))
json.dump({'jobs':[j for j,k in res if k]},open(OUT+'tiles.json','w'))
# ---- footprints
q=urllib.parse.urlencode({'$limit':'6000','$where':f'within_box(the_geom,{S},{W},{N},{E})','$select':'the_geom,height_roof,ground_elevation,construction_year,feature_code'})
b=get('https://data.cityofnewyork.us/resource/5zhs-2jue.json?'+q)
fp=json.loads(b) if b else []
bl=[]
for f in fp:
    try:
        g=f['the_geom']['coordinates'];ring=g[0][0]
        bl.append({'r':[[round(a,6),round(b_,6)] for a,b_ in ring],'h':float(f.get('height_roof') or 20)*1.0,'y':int(f.get('construction_year') or 0)})
    except Exception as e: pass
print('buildings',len(bl))
# ---- trees (2015 census)
q=urllib.parse.urlencode({'$limit':'4000','$where':f'latitude between {S} and {N} and longitude between {W} and {E}','$select':'latitude,longitude,spc_common,tree_dbh'})
b=get('https://data.cityofnewyork.us/resource/uvpi-gqnh.json?'+q)
tr=[]
for t in (json.loads(b) if b else []):
    try: tr.append([round(float(t['latitude']),6),round(float(t['longitude']),6),int(float(t.get('tree_dbh') or 8)),(t.get('spc_common') or '')[:24]])
    except: pass
print('trees',len(tr))
# ---- curb segments from the app's own pack
c=sqlite3.connect('/home/claude/bronx-curbwatch/mobile/assets/db/bronx_curbs_seed.db')
segs=[]
for sid,st,fr,to,sl,sn,lat,lng,br,ln,use in c.execute("select segment_id,street,from_street,to_street,side_label,side_name,lat,lng,bearing_deg,length_ft,usable_curb_length_ft from curb_segments where lat between ? and ? and lng between ? and ?",(S,N,W,E)):
    rules=[r for r in c.execute("select category,days_mask,start_min,end_min,max_stay_min,is_paid,raw_text from sign_rules where segment_id=? order by priority",(sid,))]
    segs.append({'id':sid,'st':st,'fr':fr,'to':to,'side':sn,'lat':lat,'lng':lng,'br':br,'len':ln,'rules':[list(r) for r in rules]})
print('segments',len(segs))
hy=[[round(a,6),round(b_,6)] for a,b_ in c.execute("select lat,lng from hydrants where lat between ? and ? and lng between ? and ?",(S,N,W,E))]
print('hydrants',len(hy))
# ---- street names + roads from OpenFreeMap vector tile
pj=json.loads(get('https://tiles.openfreemap.org/planet'))
tpl=pj['tiles'][0];print(tpl)
import mapbox_vector_tile as mvt
z=14;tx,ty=tile(LAT0,LNG0,z)
roads=[];names=[]
for dx in (0,):
    pb=get(tpl.replace('{z}',str(z)).replace('{x}',str(tx)).replace('{y}',str(ty)))
    if pb:
        import gzip
        try: pb=gzip.decompress(pb)
        except: pass
        d=mvt.decode(pb)
        print(list(d.keys()))
        ext=4096
        def ll(px,py):
            n=2**z;X=(tx+px/ext)/n;Y=(ty+1-py/ext)/n   # mvt y is up in decoded output
            lng=X*360-180;lat=math.degrees(math.atan(math.sinh(math.pi*(1-2*Y))));return round(lat,6),round(lng,6)
        for lname in ('transportation','transportation_name','park','water','poi'):
            for f in d.get(lname,{}).get('features',[]):
                p=f['properties'];g=f['geometry']
                if lname=='transportation_name' and g['type'] in('LineString','MultiLineString'):
                    lines=[g['coordinates']] if g['type']=='LineString' else g['coordinates']
                    for ln_ in lines:
                        pts=[ll(*q_) for q_ in ln_]
                        if any(S<=a<=N and W<=b_<=E for a,b_ in pts): names.append({'n':p.get('name'),'c':p.get('class'),'p':pts})
                if lname=='transportation' and g['type'] in('LineString','MultiLineString'):
                    lines=[g['coordinates']] if g['type']=='LineString' else g['coordinates']
                    for ln_ in lines:
                        pts=[ll(*q_) for q_ in ln_]
                        if any(S-.003<=a<=N+.003 and W-.003<=b_<=E+.003 for a,b_ in pts): roads.append({'c':p.get('class'),'p':pts})
print('roads',len(roads),'names',len(names))
json.dump({'center':[LAT0,LNG0],'bbox':[S,W,N,E],'buildings':bl,'trees':tr,'segs':segs,'hydrants':hy,'roads':roads,'names':names},open(OUT+'data.json','w'))
