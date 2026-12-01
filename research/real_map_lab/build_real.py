import json,base64,glob,os,re
t=open('template.html').read()
d=open('data.json').read()
tiles={}
for f in glob.glob('tiles/*.jpg'):
    k=os.path.basename(f)[:-4]
    tiles[k]='data:image/jpeg;base64,'+base64.b64encode(open(f,'rb').read()).decode()
three=open('/tmp/npm3/node_modules/three/build/three.min.js').read()
t=t.replace('/*__THREE__*/',three.replace('</script>','<\\/script>'))
t=t.replace('/*__DATA__*/null',d).replace('/*__TILES__*/null',json.dumps(tiles))
open('realmap.html','w').write(t)
print(len(t)/1e6,'MB',len(tiles))
