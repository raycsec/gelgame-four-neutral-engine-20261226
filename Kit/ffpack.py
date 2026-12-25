"""Portable data-only packer for Fairies, Python 3.10+ standard library."""
import argparse, collections, hashlib, io, json, math, os, re, struct, sys, tempfile, unicodedata
from pathlib import Path
MAGIC=b'FFPACK01'
MIB=1<<20
def need(test, msg):
    if not test: raise ValueError(str(msg))
def unique(pairs):
    result={}
    for k,v in pairs:
        need(k not in result,'duplicate JSON key '+k)
        result[k]=v
    return result
def enc(v):return json.dumps(v,ensure_ascii=False,separators=(',',':'),allow_nan=False).encode('utf8')
def dec(s):return json.loads(s.decode('utf-8-sig'),object_pairs_hook=unique,
                             parse_constant=lambda v:need(False,'non-finite: '+v))
def project(key):
    need(isinstance(key,str) and re.fullmatch('[a-z0-9][a-z0-9._-]{0,95}',key),'project id: '+str(key))
    return key
def prefix(path):
    parts=path.split('/')
    need(len(parts)<=8 and len(path.encode())<=768 and not re.search(r'[\\:\x00-\x1f\x7f]',path)
         and all(p and not p.startswith('.') and len(p.encode())<=220 for p in parts),'unsafe path '+path)
    return parts
def media(path):
    parts=prefix(path)
    ext=path.rsplit('.',1)[-1].lower()
    if parts[0]=='Art' and len(parts)>1 and ext in ('png','jpg','jpeg','webp','heic','grd'):return
    if re.fullmatch(r'Movie/[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}\.mp4',path):return
    if re.fullmatch(r'Bonus/[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}\.wav',path):return
    if parts[0]=='Voice' and len(parts)==3 and parts[1] in ('ja','zh') and ext=='m4a':return
    if parts[0] in ('BGM','SE') and len(parts)==2 and ext=='m4a':return
    raise ValueError('unsupported media '+path)
def key(path):return unicodedata.normalize('NFC',path).casefold()
def string(v, label):
    need(isinstance(v,str) and v.strip(),label)
    return v
def integer(v):return type(v)==int and -(1<<63)<=v<1<<63
def tests(arr,where):
    need(isinstance(arr,list),where)
    for t in arr:
        need(isinstance(t,dict) and t.get('op') in ('==','!=','>','<','>=','<=') and integer(t.get('flag')) and integer(t.get('value')),where)
def ruby_ja(row):
    if 'rubyJa' not in row:return
    marks=row['rubyJa']
    lid=row['id']
    ja=string(row.get('ja'),'ruby source '+lid)
    need(isinstance(marks,list) and len(marks)<=len(ja),'invalid annotation list '+lid)
    # Python indexing is scalar-based, iOS annotations use UTF-16 offsets.
    units=ja.encode('utf-16-le')
    end=len(ja[:len(ja)-len(ja.lstrip())].encode('utf-16-le'))//2
    limit=len(ja.rstrip().encode('utf-16-le'))//2
    for item in marks:
        need(isinstance(item,dict) and set(item)=={'start','length','reading'},'annotation '+lid)
        start,length=item['start'],item['length']
        need(integer(start) and integer(length) and length>0 and end<=start<start+length<=limit,
             'annotation range '+lid)
        end=start+length
        base=units[start*2:end*2].decode('utf-16-le','strict')
        reading=string(item['reading'],'annotation text '+lid)
        need(base.strip() and len(base.splitlines(keepends=True))==1 and len(reading.encode())<=1024 and
             all(not any(x in s for x in '\n\r\v\f\x85\u2028\u2029')for s in (reading,base)) and
             not unicodedata.combining(base[0]) and (end==limit or
             not unicodedata.combining(units[end*2:].decode('utf-16-le')[0])),
             'annotation display '+lid)

def frames(row,refs):
    if row.get('bg'):
        need(row['bg'].startswith('Art/'),row['bg'])
        refs.add(row['bg'])
    need(isinstance(row.get('layers',[]),list) and len(row.get('layers',[]))<=100,'too many layers')
    for layer in row.get('layers',[]):
        need(layer['path'].startswith('Art/'),layer)
        refs.add(layer['path'])
        if 'tests' in layer:
            tests(layer['tests'],'invalid layer test')
            need(len(layer['tests'])<=16,'too many layer tests')
        for k in ('x','y','width','height'):
            if k in layer:
                v=layer[k]
                need(type(v) in (int,float) and math.isfinite(v) and abs(v)<1e6 and (k in ('x','y') or v>0),'bad geometry')
def directory(story,available,ids,keys):
    """Run the actual menu and flag instructions for every chapter replay."""
    flow=story.get('flow',{})
    code=flow.get('code',[])
    entries=flow.get('entries',{})
    owners={line['id']:s['id'] for s in story['scenes'] for line in s['lines']}
    ends={}
    starts={}
    split=set()
    previous=None
    for pc,op in enumerate(code):
        if 'line' not in op:continue
        section=owners[op['line']]
        if section!=previous and section in ends:split.add(section)
        starts.setdefault(section,pc)
        ends[section]=pc
        previous=section
    limits=flow.get('limits')
    if limits is not None:
        need(isinstance(limits,dict) and set(limits)==set(ends)==set(entries),'incomplete scene limits')
        ordered=sorted(entries,key=entries.get)
        for index,sid in enumerate(ordered):
            limit=limits[sid]
            next_start=entries[ordered[index+1]] if index+1<len(ordered) else len(code)
            need(integer(limit) and ends[sid]<=limit<next_start,'invalid scene limit '+sid)
            ends[sid]=limit
    pages=set()
    capacity={s['id']:len(s['lines']) for s in story['scenes']}
    offsets={}
    for n,t in enumerate(code):
        if 'line' in t:offsets.setdefault(t['line'],n)
    def through_return(end):
        if limits is not None:return end
        if end+1<len(code) and 'target' in code[end+1] and 'tests' not in code[end+1]:return end+1
        return end
    for scene in story['scenes']:
        sid=scene['id']
        original=scene.get('originalPages',[])
        need(isinstance(original,list),'invalid original pages')
        last=0
        for page in original:
            need(isinstance(page,dict) and not set(page)-{'id','position','name','zh'},'invalid source page')
            ident=project(page.get('id'))
            need(ident not in ids and ident not in pages,'duplicate source page')
            pages.add(ident)
            need(integer(page.get('position')) and last<page['position']<=10_000_000,'bad source order')
            last=page['position']
            need(len(string(page.get('zh'),'source page text').encode())<=65536,'source page too long')
            if 'name' in page:need(len(string(page['name'],'speaker').encode())<=512,'source page speaker')
        routes=scene.get('routes',[])
        need(isinstance(routes,list) and len(routes)<=4096 and len(keys)+len(routes)<=65536,'bad chapter routes')
        if not routes:continue
        need(sid in available and sid in entries and sid in starts and sid not in split,'missing route section '+sid)
        start,end=entries[sid],ends[sid]
        need(start<=starts[sid] and not any('line' in t for t in code[start:starts[sid]]),'route start '+sid)
        for route in routes:
            need(isinstance(route,dict),'bad chapter route')
            rid=project(route.get('id'))
            need(rid.startswith('catalog-') and rid not in keys,'duplicate or invalid chapter route')
            keys.add(rid)
            need(len(string(route.get('title'),rid).encode())<=1024 and isinstance(route.get('detail'),str)
                 and len(route['detail'].encode())<=8192,'route title '+rid)
            for name,limit in [('titleJa',1024),('detailJa',8192)]:
                if name in route:
                    need(isinstance(route[name],str) and len(route[name].encode())<=limit,'route locale '+rid)
            members={sid}
            first,end,total=start,ends[sid],capacity[sid]
            if 'entryLine' in route:
                first=offsets.get(route['entryLine'],-1)
                need(start<=first<=end and owners[route['entryLine']]==sid,'invalid route anchor '+rid)
            children=route.get('children',[])
            need(isinstance(children,list) and len(children)<=15,'too many associated chapters '+rid)
            for child in children:
                need(isinstance(child,str) and child in available and child not in split and
                     child not in members and child in starts and child in entries and
                     through_return(end)+1==entries[child]<=starts[child] and
                     not any('line' in t for t in code[entries[child]:starts[child]]),
                     'discontinuous route '+rid)
                members.add(child)
                end=ends[child]
                total+=capacity[child]
            if children:end=through_return(end)
            need(integer(route.get('count')) and 0<route['count']<=total,'route count '+rid)
            dest=route.get('nextScene')
            need(dest is None or isinstance(dest,str) and dest in available,'route destination '+rid)
            seed,options=route.get('flags'),route.get('choices')
            need(isinstance(seed,dict) and len(seed)<=64 and all(isinstance(k,str) and
                 re.fullmatch(r'0|-?[1-9][0-9]{0,8}',k) and int(k) not in (9991,9992,9993) and
                 integer(v) and abs(v)<=1_000_000 for k,v in seed.items()),'bad route flags '+rid)
            need(isinstance(options,dict) and len(options)<=128 and all(isinstance(k,str) and
                 re.fullmatch(r'0|[1-9][0-9]{0,18}',k) and integer(v) and 0<=v<64
                 for k,v in options.items()),'bad route choices '+rid)
            flags={int(k):v for k,v in seed.items()}
            def enabled(item):
                for test in item.get('tests',[]):
                    a,b=flags.get(test['flag'],0),test['value']
                    if not {'==':a==b,'!=':a!=b,'<':a<b,'>':a>b,'<=':a<=b,'>=':a>=b}[test['op']]:
                        return False
                return True
            pc,seen,steps=first,0,0
            used=set()
            while first<=pc<=end:
                steps+=1
                need(steps<=32768,'loop in chapter route '+rid)
                op=code[pc]
                pc+=1
                if 'line' in op:
                    seen+=1
                    steps=0
                    need(seen<=route['count'] and owners[op['line']] in members,'route escaped '+rid)
                elif 'choices' in op:
                    key=str(op.get('stopKey'))
                    visible=[item for item in op['choices'] if enabled(item)]
                    need(key in options and options[key]<len(visible),'unresolved chapter choice '+rid)
                    used.add(key)
                    pc=visible[options[key]]['target']
                elif 'target' in op:
                    if enabled(op):pc=op['target']
                elif 'set' in op:flags[op['set']]=op['value']
                elif 'add' in op:
                    f=op['add']
                    flags[f]=flags.get(f,0)+op['value']
                    need(integer(flags[f]),'overflow in chapter route '+rid)
                elif op.get('end'):break
                else:need(False,'unavailable chapter route '+rid)
            need(seen==route['count'] and used==set(options),'stale chapter route '+rid)

def check_staff_menu(theme):
    """A scriptless, optional menu of original staff messages."""
    menu = theme.get('staffMenu')
    if menu is None:
        return
    need(isinstance(menu,dict),'invalid staff menu')
    music = menu.get('music')
    need(isinstance(music,str) and music and music in theme.get('tracks',[]),'unknown staff menu music')
    rows,items = menu.get('rows'),menu.get('items')
    need(isinstance(rows,list) and 1<=len(rows)<=3 and
         all(integer(n) and 1<=n<=5 for n in rows) and
         isinstance(items,list) and len(items)==sum(rows),'invalid staff menu rows')
    keys = [menu.get(k) for k in ('entry','background','back','exit')]
    index,top = 0,0
    for count in rows:
        group = items[index:index+count]
        need(all(isinstance(item,dict) and item.get('kind') in ('message','hint') and
                 integer(item.get('x')) and integer(item.get('y')) for item in group),'invalid staff menu item')
        y = group[0]['y']
        need(top<=y<=480,'invalid staff menu row height')
        left = 0
        for item in group:
            x = item['x']
            need(left<=x<=1024 and item['y']==y and (y>=72 or x+256<=1112),'overlapping staff menu buttons')
            left = x+256
            keys.extend([item.get('button'),item.get('page')])
        top,index = y+240,index+count
    sprites = theme.get('sprites',{})
    need(all(isinstance(k,str) and k and isinstance(sprites.get(k),str) and sprites[k] for k in keys) and
         len(set(keys))==len(keys),'unknown or duplicate staff menu sprite')

def check_portrait_atlas(theme,refs):
    """Validate only the pose-specific portrait picker. Legacy cast data is independent."""
    if 'portraitAtlas' not in theme:return
    a=theme['portraitAtlas']
    need(theme.get('mobileInterface')=='third' and not theme.get('cast') and isinstance(a,dict),
         'incompatible portrait catalogue')
    flag=a.get('displayFlag')
    need(integer(flag) and flag in theme.get('sharedGalleryFlags',[]),'unbound portrait option')
    planes=a.get('planes')
    need(isinstance(planes,list) and 1<=len(planes)<=32768,'invalid portrait plane bank')
    for path in planes:
        need(isinstance(path,str) and path.startswith('Art/'),'invalid portrait path')
        media(path)
        refs.add(path)
    need(len(set(planes))==len(planes),'duplicate portrait plane')
    used=set()
    def plane(i):
        need(integer(i) and 0<=i<len(planes),'unknown portrait plane')
        used.add(i)
    plane(a.get('standby'))
    sheets=a.get('sheets')
    need(isinstance(sheets,list) and 1<=len(sheets)<=1024,'invalid portrait sheet bank')
    for pair in sheets:
        need(isinstance(pair,list) and len(pair)==2,'invalid portrait button states')
        for i in pair:plane(i)
    active=set()
    def pages(items,n):
        need(isinstance(items,list) and len(items)==n and
             all(integer(i) and 0<=i<len(sheets) for i in items),'unknown portrait sheet')
        active.update(items)
    pages(a.get('home'),2)
    count=len(theme.get('backdrops',[]))
    need(1<=count<=4096,'missing portrait backgrounds')
    pages(a.get('backgrounds'),(count+24)//25)
    groups=a.get('groups')
    need(isinstance(groups,list) and 1<=len(groups)<=32,'invalid portrait actor list')
    for group in groups:
        need(isinstance(group,dict) and len(string(group.get('name'),'portrait group name'))<=96,
             'invalid portrait group name')
        variants=group.get('variants')
        need(isinstance(variants,list) and len(variants)==2,'invalid portrait variant count')
        for variant in variants:
            need(isinstance(variant,dict),'invalid portrait variant')
            pages(variant.get('sheets'),2)
            poses=variant.get('poses')
            need(isinstance(poses,list) and 1<=len(poses)<=10,'invalid portrait pose count')
            for pose in poses:
                need(isinstance(pose,dict),'invalid portrait pose')
                plane(pose.get('body'))
                if 'alternate' in pose:plane(pose['alternate'])
                faces=pose.get('faces')
                need(isinstance(faces,list) and 1<=len(faces)<=84,'invalid portrait expression count')
                clear=pose.get('clearActions',[])
                need(isinstance(clear,list) and ('clearActions' not in pose or len(clear)>0)
                     and len(clear)+len(faces)<=84 and all(integer(k) and k==len(faces)+n
                     for n,k in enumerate(clear)),'invalid portrait clear actions')
                pages(pose.get('sheets'),(len(faces)+len(clear)+27)//28)
                for i in faces:plane(i)
                known=set(faces)
                for channel in ('retained','scripted'):
                    extra=pose.get(channel,[])
                    need(isinstance(extra,list) and len(extra)<=512,'invalid preserved expressions')
                    for i in extra:
                        plane(i)
                        need(i not in known,'repeated preserved expression')
                        known.add(i)
    need(len(used)==len(planes) and len(active)==len(sheets),'unreferenced portrait data')

def check_picture_register(theme,story,atlas):
    """Third-title unlocks are script register writes, independent of line stops."""
    if 'pictureRegister' not in atlas:
        return None
    record=atlas['pictureRegister']
    need(theme.get('mobileInterface')=='third' and isinstance(record,dict)
         and set(record)=={'flag','keys'} and integer(record['flag']) and record['flag']==60126
         and not atlas.get('pictureMarks'),'invalid gallery register')
    keys=record['keys']
    need(isinstance(keys,list) and 1<=len(keys)<=32768
         and len(keys)==len(theme.get('pictures',[]))
         and all(isinstance(k,str) and re.fullmatch('[0-9a-f]{16}',k) for k in keys)
         and len(set(keys))==len(keys),'invalid gallery register identities')
    written=set()
    code=story.get('flow',{}).get('code',[])
    need(isinstance(code,list),'missing picture flow')
    for op in code:
        need(isinstance(op,dict) and op.get('add')!=record['flag'],'invalid gallery increment')
        if op.get('set')!=record['flag']:continue
        value=op.get('value')
        need(integer(value) and 0<=value<=len(keys),'invalid picture assignment')
        if value:written.add(value)
    need(len(written)==len(keys),'missing picture assignment')
    return keys


def check_gallery_progress(theme,story,atlas,groups):
    """Original cells keep gaps and may count duplicate pictures inside one group."""
    grants=atlas.get('pictureMarks',{})
    need(isinstance(grants,dict) and len(grants)<=250000,'invalid picture events')
    registry=check_picture_register(theme,story,atlas)
    keys=set()
    names=set()
    for page in groups:
        if registry is not None:
            need('progress' in page and page['slot'] not in names
                 and len(page['slot'].encode())<=96,'duplicate or unregistered picture page')
            names.add(page['slot'])
        if 'progress' not in page:continue
        cards=page['progress']
        need(isinstance(cards,list) and len(cards)==len(page['cards'])<=20,'invalid gallery grid')
        used=set()
        for card,expected in zip(cards,page['cards']):
            need(isinstance(card,dict),'invalid picture counter')
            i=card.get('position')
            need(integer(i) and 0<=i<20 and i not in used,'invalid gallery position')
            used.add(i)
            parts=card.get('groups')
            need(isinstance(parts,list) and 1<=len(parts)<=len(expected),'invalid picture count groups')
            order={}
            size=0
            for part in parts:
                need(isinstance(part,dict),'invalid collection group')
                name=part.get('key')
                need(isinstance(name,str) and re.fullmatch('[0-9a-f]{16}',name) and name not in keys,
                     'invalid or repeated collection key')
                keys.add(name)
                photos=part.get('indices')
                need(isinstance(photos,list) and photos and len(photos)<=32768,'invalid gallery count')
                if registry is not None:
                    need(len(photos)==1 and integer(photos[0]) and 0<=photos[0]<len(registry)
                         and registry[photos[0]]==name and 'steps' not in part,
                         'inconsistent gallery register assignment')
                for item in photos:
                    need(integer(item) and order.setdefault(item,name)==name,'multiple picture owners')
                size+=len(photos)
                need(size<=32768,'gallery count overflow')
                if 'steps' in part:
                    spans=part['steps']
                    need(isinstance(spans,list) and len(spans)==len(photos) and
                         all(integer(v) and 0<=v<=64 for v in spans),'invalid picture step count')
                    offsets=collections.Counter()
                    for i,length in zip(photos,spans):offsets[i]+=length
                    need(all(i in expected and n==len(theme['pictures'][i].get('details',[]))
                             for i,n in offsets.items()),'incomplete original picture sequence')
            need(list(order)==expected,'picture group order mismatch')
    if registry is not None:
        need(set(registry)==keys,'incomplete gallery registration')
        return
    if not keys and not grants:return
    slots={'galleryPending'}|{f'gallery{role}_{i}'for role in ('Closed','Counter')for i in range(20)}
    need(slots<=theme.get('sprites',{}).keys(),'missing gallery control')
    ids={r.get('id')for c in story.get('scenes',[])if isinstance(c,dict)
         for r in c.get('lines',[])if isinstance(r,dict) and isinstance(r.get('id'),str)}
    marked=set()
    for key,event in grants.items():
        need(key in ids and isinstance(event,dict) and set(event)<={'flag','value','regular','matching'},
             'unknown collection event')
        targets=[event[k]for k in ('regular','matching')if k in event]
        need(targets and all(isinstance(v,str)and v in keys for v in targets),'invalid collection target')
        marked.update(targets)
        if 'flag' in event or 'value' in event:
            need(all(integer(event.get(k)) and abs(event[k])<=999999999 for k in ('flag','value')),
                 'invalid gallery condition')
        else:need('matching'not in event,'missing gallery condition')
    need(marked==keys,'unreachable collection group')


def check_chronology(theme,story,atlas,flow):
    if 'tipsReturn' in atlas:
        frame=atlas['tipsReturn']
        sprites=theme.get('sprites',{})
        need(isinstance(frame,list) and len(frame)==4 and all(map(integer,frame))
             and 0<=frame[0]<frame[2]<=1280 and 0<=frame[1]<frame[3]<=720,
             'invalid tips return area')
        need(isinstance(sprites,dict) and all(isinstance(sprites.get(k),str) and sprites[k].strip()
             for k in ('chronicleTips','chronicleTipsActive'))
             and sprites['chronicleTips']!=sprites['chronicleTipsActive'],'missing tips images')
    if 'recallModeFlag' not in atlas:
        return
    flag=atlas['recallModeFlag']
    code=flow.get('code',[])
    register=atlas.get('pictureRegister',{})
    entries=flow.get('entries',{})
    slots=theme.get('recalls')
    need(integer(flag) and 1<=flag<=999999999 and isinstance(register,dict)
         and register.get('flag')!=flag and isinstance(slots,list) and slots
         and isinstance(entries,dict) and all(isinstance(z,dict)
         and z.get('set')!=flag and z.get('add')!=flag for z in code)
         and all(isinstance(z,dict) and z.get('flag')!=flag for z in story.get('toggles',[])),
         'invalid recall mode flag')
    occupied={}
    for item in slots:
        need(isinstance(item,dict) and isinstance(item.get('chapters'),list) and len(item['chapters'])==1
             and isinstance(item['chapters'][0],str) and isinstance(item.get('flags'),dict)
             and item['flags'].get(str(flag))==1,'invalid replay slot')
        scene=item['chapters'][0]
        pc=entries.get(scene)
        need(integer(pc) and 0<=pc<len(code) and integer(code[pc].get('target'))
             and code[pc].get('tests')==[dict(flag=flag,op='==',value=0)]
             and occupied.setdefault(pc,scene)==scene,'invalid replay registration point')


def check_controls(theme, story):
    check_staff_menu(theme)
    """Validate all local sprite and table references before loading a screen."""
    atlas=theme.get('controls',{})
    need(isinstance(atlas,dict),'control atlas')
    cells=atlas.get('cells',{})
    need(isinstance(cells,dict) and len(cells)<=768 and all(
        slot in theme.get('sprites',{}) and integer(n) and n in (1,3,4)
        and isinstance(slot,str) and slot.strip() for slot,n in cells.items()),'control cells or file')
    if theme.get('mobileInterface')=='third':
        sizes=atlas.get('sizes')
        need(isinstance(sizes,dict) and cells and set(sizes)==set(cells),'missing mobile button dimensions')
        for name,size in sizes.items():
            need(cells[name]==3 and isinstance(size,list) and len(size)==2 and all(map(integer,size))
                 and 0<size[0]<=2730 and 0<size[1]<=8192 and size[0]*3*size[1]<16000000,'mobile button atlas')
    variants=atlas.get('alternatives',{})
    need(isinstance(variants,dict),'control alternative table')
    for slot,rule in variants.items():
        need(slot in cells and isinstance(rule,dict) and isinstance(rule.get('slot'),str) and
             cells.get(rule['slot'])==cells[slot] and rule['slot'] not in variants and
             integer(rule.get('flag')) and 0<=rule['flag']<=999999999,'invalid alternative')
    flow=story.get('flow',{})
    need(isinstance(flow,dict) and isinstance(flow.get('code',[]),list),'invalid control flow')
    check_chronology(theme,story,atlas,flow)
    ends={r['stopKey'] for r in flow.get('code',[]) if isinstance(r,dict) and r.get('end') is True
          and integer(r.get('stopKey')) and r['stopKey']>=0}
    unlocks=atlas.get('unlocks',[])
    need(isinstance(unlocks,list) and len(unlocks)<=768,'unlock rules')
    if unlocks or 'presentation' in theme:
        sources={r.get('id') for c in story.get('scenes',[]) if isinstance(c,dict)
                 for r in c.get('lines',[]) if isinstance(r,dict) and isinstance(r.get('id'),str)}
    allowed={r['flag'] for r in variants.values()}
    if 'launchChoice' in atlas:
        spec=atlas['launchChoice']
        need(isinstance(spec,dict) and all(integer(spec.get(k)) and 1<=spec[k]<=999999999 for k in ('gate','flag'))
            and spec['flag']!=spec['gate'] and all(integer(spec.get(k)) and 1<=spec[k]<=8192 for k in ('width','height'))
            and isinstance(spec.get('items'),list) and 2<=len(spec['items'])<=16,'invalid launch selector')
        need(any(isinstance(r,dict) and r.get('flag')==spec['gate'] and 'stopKeys' in r for r in unlocks),
             'selector needs an ending event')
        allowed.add(spec['gate'])
        rects=[]
        def hit(area):
            need(isinstance(area,list) and len(area)==4 and all(map(integer,area)),'missing selector area')
            x,y,w,h=area
            need(0<=x<x+w<=spec['width'] and 0<=y<y+h<=spec['height'] and
                 all(x+w<=l or l+dx<=x or y+h<=t or t+dy<=y for l,t,dx,dy in rects),'invalid selector area')
            rects.append(area)
        hit(spec.get('confirm'))
        for item in spec['items']:
            need(isinstance(item,dict) and len(string(item.get('label'),'empty selector caption'))<=80
                 and all(isinstance(item.get(k),str) and item[k] in theme['sprites'] for k in ('plate','active')),
                 'unknown selector appearance')
            hit(item.get('area'))
    for rule in unlocks:
        need(isinstance(rule,dict) and integer(rule.get('flag')) and
             rule['flag'] in allowed,'unknown unlock flag')
        if 'stopKeys' in rule:
            stops=rule['stopKeys']
            need(not {'from','to'} & rule.keys() and isinstance(stops,list) and 0<len(stops)<=4096 and
                 all(integer(k) and k in ends for k in stops) and len(set(stops))==len(stops),'invalid ending unlock')
        else:
            need(all(isinstance(rule.get(k),str) and rule[k] in sources for k in ('from','to')),'invalid unlock transition')
    if 'presentation' in theme:
        run=theme['presentation']
        need(isinstance(run,dict) and integer(run.get('fadeMS')) and 0<=run['fadeMS']<=3000,'invalid fade timing')
        need(integer(run.get('musicFadeMS',0)) and 0<=run.get('musicFadeMS',0)<=120000,'invalid score fade')
        intro,staff=run.get('openingMS'),run.get('creditsMS')
        need(isinstance(intro,list) and 1<=len(intro)<=32 and isinstance(staff,list) and
             staff and len(staff)==len(theme.get('creditPages',[])) and
             all(integer(ms) and 0<ms<=120000 for ms in intro+staff) and
             all('splash'+str(i+1) in theme.get('sprites',{}) for i in range(len(intro))),'invalid staff or intro pages')
        for key,targets,is_stop in [('creditEdges',sources,False),('creditEndKeys',ends,True)]:
            links=run.get(key)
            need(isinstance(links,dict),'invalid staff mapping')
            for start,destinations in links.items():
                need(start in sources and isinstance(destinations,list) and destinations and
                     all((integer(v) if is_stop else isinstance(v,str)) and v in targets for v in destinations),
                     'unknown presentation target')
    if 'navigation' in theme:
        nav=theme['navigation']
        program=flow.get('code',[])
        need(isinstance(nav,dict) and program and isinstance(flow.get('entries'),dict),'navigation table')
        for name in ('paragraph','important','cancelSkip'):
            items=nav.get(name)
            need(isinstance(items,list) and all(integer(n) and 0<=n<len(program) for n in items)
                 and len(items)==len(set(items)),'bad navigation boundaries')
        need(nav['paragraph'] and sorted(nav['paragraph'])==sorted(flow['entries'].values()),'wrong chapter navigation')
        protected=nav.get('endingLocks',[])
        need(isinstance(protected,list) and all(isinstance(k,str) and k in flow['entries'] for k in protected)
             and len(set(protected))==len(protected),'invalid ending control scope')
        marks=nav.get('rewind')
        exceptions=nav.get('exceptFrom')
        need(isinstance(marks,dict) and isinstance(exceptions,dict),'invalid navigation marks')
        for k,label in marks.items():
            need(isinstance(k,str) and re.fullmatch(r'0|[1-9][0-9]{0,8}',k) and int(k)<len(program)
                 and isinstance(label,str) and label in flow['entries'] and len(label.encode())<=256,'navigation anchor')
        need(len(set(marks.values()))==len(marks),'repeated navigation anchor')
        for k,origin in exceptions.items():
            need(k in marks and integer(origin) and 0<=origin<len(program) and isinstance(program[origin],dict)
                 and program[origin].get('target')==int(k),'invalid navigation exclusion edge')
    plans=theme.get('insertPlans',{})
    need(isinstance(plans,dict),'invalid overlay controls')
    if plans:
        listing={r['id']:r for c in story.get('scenes',[]) if isinstance(c,dict)
                 for r in c.get('lines',[]) if isinstance(r,dict) and isinstance(r.get('id'),str)}
        for lid,play in plans.items():
            need(lid in listing and isinstance(play,dict),'invalid overlay source')
            row=listing[lid]
            numbered,tp,prefix=(play.get(k) for k in ('numbered','tp','prefix'))
            need(integer(numbered) and 0<=numbered<=64 and type(tp) is bool and
                 integer(prefix) and 0<=prefix<=23 and 'waitBefore' not in row,'overlay timing')
            old=play.get('previousID')
            if prefix or 'previousID' in play:
                need(isinstance(old,str) and old in listing and old!=lid,'invalid overlay background')
            need(isinstance(row.get('insert'),dict),'missing overlay')
            steps=row['insert'].get('steps')
            need(isinstance(steps,list) and steps and len(steps)==numbered+int(tp),'overlay step count')
            for step in steps:
                need(isinstance(step,dict) and isinstance(step.get('layers'),list) and len(step['layers'])>prefix
                     and step['layers'][:prefix]==steps[0]['layers'][:prefix],'inconsistent base under overlay')
    if 'recallGroupSizes' in atlas:
        sizes=atlas['recallGroupSizes']
        gallery=theme.get('recalls',[])
        need(isinstance(sizes,list) and isinstance(gallery,list),'invalid replay groups')
        previous=set()
        offset=0
        for i,n in enumerate(sizes):
            need(integer(n) and 1<=n<=4096 and offset+n<=len(gallery) and
                 (f'recallGroup_{i}' in cells or f'galleryGroup_{i}' in cells),'invalid replay group')
            name=None
            for k in range(offset,offset+n):
                need(isinstance(gallery[k],dict) and f'recallRow_{k}' in cells,'replay title missing')
                group=string(gallery[k].get('group'),'replay group')
                if name is None:name=group
                need(name==group and name not in previous,'replay group order')
            previous.add(name)
            offset+=n
        need(offset==len(gallery),'unbound replay titles')
    cast=theme.get('cast',[])
    standing=atlas.get('standing',[])
    need(isinstance(standing,list) and len(standing)<=512,'portrait groups')
    for i,group in enumerate(standing):
        need(f'standingGroup_{i}' in cells and isinstance(group,dict),'unbound portrait group')
        for size in ['normal','large']:
            entries=group.get(size)
            need(isinstance(entries,list) and len(entries)<=4096,'invalid portrait view')
            for row in entries:
                need(isinstance(row,dict),'invalid view entry')
                actor,pose=row.get('actorIndex'),row.get('poseIndex')
                need(integer(actor) and integer(pose) and 0<=actor<len(cast)
                     and 0<=pose<len(cast[actor]['poses']),'missing actor or pose')
    groups=atlas.get('pictures',[])
    for key in ['posePageSize','expressionPageSize']:
        n=atlas.get(key,10)
        need(integer(n) and 1<=n<=128,'invalid picker capacity')
    paired=set()
    hair=atlas.get('standingHair',[])
    need(isinstance(hair,list) and len(hair)<=32768,'invalid pose switches')
    for rule in hair:
        need(isinstance(rule,dict),'invalid pose switch')
        a,p,h=(rule.get(k) for k in ('actorIndex','poseIndex','hairPoseIndex'))
        need(all(integer(i)for i in [a,p,h]) and 0<=a<len(cast) and 0<=p<len(cast[a]['poses']) and
             0<=h<len(cast[a]['poses']) and p!=h and (a,p)not in paired,'invalid paired variant')
        paired.add((a,p))
    if 'standingBackgrounds' in atlas:
        pages=atlas['standingBackgrounds']
        need(isinstance(pages,list) and len(pages)<=4096 and all(isinstance(p,list) and 0<len(p)<=128 for p in pages),
             'background pages')
        order=[i for page in pages for i in page]
        need(all(integer(i)for i in order)and sorted(order)==list(range(len(theme.get('backdrops',[])))),'background order')
    if 'standingExpressions' in atlas:
        order=atlas['standingExpressions']
        need(isinstance(order,list) and len(order)==len(cast) and all(
            isinstance(items,list) and all(integer(n)for n in items)
            and sorted(items)==list(range(len(person['faces']))) for items,person in zip(order,cast)),'face order')
    plates=theme.get('pictures',[])
    need(isinstance(groups,list) and len(groups)<=256,'picture groups')
    for group in groups:
        need(isinstance(group,dict) and len(string(group.get('title'),'picture group'))<=96
             and (string(group.get('slot'),'picture control') in cells or 'pictureRegister' in atlas),
             'picture control missing')
        cards=group.get('cards')
        need(isinstance(cards,list) and cards and all(isinstance(c,list) and c for c in cards),'invalid thumbnail groups')
        indices=[i for card in cards for i in card]
        need(all(integer(i) and 0<=i<len(plates) for i in indices)
             and len(indices)==len(set(indices)),'invalid or repeated composition in picture group')
    check_gallery_progress(theme,story,atlas,groups)

def sound_routes(row,transition_sources):
    """An entry may schedule only the two media keys already validated on this row."""
    if 'stageSounds' not in row:return
    profiles=row['stageSounds']
    need('waitBefore' not in row and isinstance(profiles,list) and 1<=len(profiles)<=128,'sound routes')
    used=set()
    for path in profiles:
        need(isinstance(path,dict) and
             set(path)<={'mode','from','durationMS','reducedDurationMS','cues'} and
             path.get('mode') in ('story','catalog','bridge'),'sound route fields')
        before=path.get('from')
        need(isinstance(before,list) and len(before)<=512 and (before or path['mode']!='bridge') and
             all(isinstance(x,str) and x.strip() and len(x.encode('utf8'))<=256 for x in before),'sound origins')
        for identifier in before or [None]:
            origin=path['mode'],identifier
            need(origin not in used,'ambiguous sound origins')
            used.add(origin)
        transition_sources.update(before)
        duration=path.get('durationMS')
        reduced=path.get('reducedDurationMS',duration)
        need(integer(duration) and 0<=duration<=60000 and integer(reduced) and 0<=reduced<=duration,'sound duration')
        cues=path.get('cues')
        need(isinstance(cues,list) and 1<=len(cues)<=64,'sound cue count')
        last=shorter=0
        for cue in cues:
            need(isinstance(cue,dict) and set(cue)<={'atMS','op','reducedMS'} and
                 cue.get('op') in ('playbgm','playse','stopbgm','stopse'),'sound cue fields')
            at=cue.get('atMS')
            short=cue.get('reducedMS',at)
            need(integer(at) and last<=at<=duration and integer(short) and shorter<=short<=min(at,reduced),
                 'sound cue order')
            if cue['op'].startswith('play'):
                key='bgm' if cue['op']=='playbgm' else 'se'
                need(isinstance(row.get(key),str) and row[key].strip(),'unknown sound key')
            last=at
            shorter=short

def check_stage(stage,refs,story):
    need(isinstance(stage,dict),'invalid stage table')
    flags=[stage.get(k) for k in ('depthFlag','musicFlag','effectFlag','eventFlag','alternateFlag',
            'suppressInsertFlag','insertFlag','motionFlag')]
    if 'suppressMotionFlag' in stage:flags.append(stage['suppressMotionFlag'])
    if 'insertBaseFlag' in stage:flags.append(stage['insertBaseFlag'])
    indicator=stage.get('indicator')
    if 'indicator' in stage:
        need(isinstance(indicator,dict),'invalid indicator')
        names=indicator.get('sprites')
        need(isinstance(names,list) and 2<=len(names)<=256 and
            all(isinstance(k,str) and k in story.get('theme',{}).get('sprites',{}) for k in names) and
            len(set(names))==len(names) and all(integer(indicator.get(k)) and 0<=indicator[k]<=16384 for k in ('x','y'))
            and integer(indicator.get('minimum')) and 0<=indicator['minimum']<len(names),'invalid indicator table')
        flags.append(indicator.get('flag'))
    base=stage.get('firstSlot')
    order=stage.get('layout')
    need(isinstance(order,list) and 1<=len(order)<=32 and all(map(integer,order))
         and sorted(order)==list(range(len(order))),'invalid layer order')
    need(integer(base) and 1<=base<=999999900 and all(integer(v) and 1<=v<=999999999 and
         v not in range(base,base+len(order)) for v in flags) and len(set(flags))==len(flags),'colliding stage flags')
    def array(k,limit):
        rows=stage.get(k,[])
        need(isinstance(rows,list) and len(rows)<=limit,'stage table size '+k)
        return rows
    planes=array('planes',65536)
    need(planes,'empty stage table')
    for rows in planes:
        need(isinstance(rows,list) and 1<=len(rows)<=32,'layer count')
        frames({'layers':rows},refs)
    for each in array('orders',128):
        need(isinstance(each,list) and all(map(integer,each)) and sorted(each)==sorted(order),'invalid replacement order')
    for name,folder,limit in [('scores','BGM',1024),('sounds','SE',8192)]:
        for k in array(name,limit):
            need(isinstance(k,str) and re.fullmatch('[a-zA-Z0-9_.-]{1,160}',k),'unsafe stage media')
            refs.add(folder+'/'+k+'.m4a')
    for path in array('movies',1024):
        need(isinstance(path,str) and path.startswith('Movie/'),'unexpected clip')
        media(path)
        refs.add(path)
    actions=array('transitions',4096)
    for cue in actions:
        need(isinstance(cue,dict) and set(cue)<={'kind','color','stepMS','holdMS','count','pulseInMS','pulseOutMS'}
             and cue.get('kind') in ('fade','flash','color','fadeIn','blackout','quake','hold'),'invalid stage event')
        for key,low,high in [('color',0,0xffffff),('stepMS',1,250),('holdMS',0,10000),('count',0,64)]:
            if key in cue:need(integer(cue[key]) and low<=cue[key]<=high,'stage event boundary')
        need(cue['kind']!='hold' or cue.get('holdMS',0)>0,'empty hold')
        if 'pulseInMS' in cue or 'pulseOutMS' in cue:
            need(cue['kind']=='flash' and not {'count','stepMS'}&cue.keys() and 'holdMS' in cue and
                 all(integer(cue.get(k)) and 1<=cue[k]<=10000 for k in ('pulseInMS','pulseOutMS')),
                 'invalid flash envelope')
    groups=stage.get('inserts')
    need(isinstance(groups,dict) and len(groups)<=4096,'invalid stage inserts')
    for k,variants in groups.items():
        need(re.fullmatch('[1-9][0-9]{0,7}',k) and isinstance(variants,list) and 1<=len(variants)<=2,'bad insert')
        for entry in variants:
            need(isinstance(entry,dict) and isinstance(entry.get('steps'),list)
                 and 1<=len(entry['steps'])<=64,'bad insert definition')
            for s in entry['steps']:
                need(integer(s['milliseconds']) and 40<=s['milliseconds']<=12000 and
                     1<=len(s['layers'])<=24,'insert duration')
                frames(s,refs)
    limits={base+n:(0,len(planes))for n in range(len(order))}
    limits[stage['motionFlag']]=(0,len(stage.get('movies',[])))
    if indicator:limits[indicator['flag']]=(0,len(indicator['sprites']))
    limits.update({stage['effectFlag']:(-1,len(stage['sounds'])),stage['musicFlag']:(0,len(stage['scores'])),
        stage['depthFlag']:(0,len(stage['orders'])),stage['eventFlag']:(1,len(actions))})
    for op in story.get('flow',{}).get('code',[]):
        target=op.get('set')
        if 'insertBaseFlag' in stage:
            need(stage['insertBaseFlag'] not in (target,op.get('add')),'read-only insert base')
        if target in limits:
            low,high=limits[target]
            need(integer(op.get('value')) and low<=op['value']<=high,'stage reference outside table')
        elif target==stage['insertFlag']:
            need(str(op['value']) in groups or op['value']==0,'unregistered insert')

def check_archive_compositions(items,cards):
    """Only combine declared cards on a common source canvas, without adding files."""
    need(isinstance(items,list) and len(items)<=4096,'archive composition count')
    if not items:return
    groups={item['group'] for item in cards}
    sources={item['path']:(item['width'],item['height']) for item in cards}
    need(len(sources)==len(cards),'duplicate archive path')
    seen=set()
    for item in items:
        need(isinstance(item,dict) and set(item)=={'group','title','paths'} and
             len(string(item.get('group'),'composition group'))<=64 and item['group'] not in groups and
             len(string(item.get('title'),'composition title'))<=120,'invalid archive composition')
        layers=item['paths']
        need(isinstance(layers,list) and 2<=len(layers)<=12 and
             all(isinstance(path,str) and path in sources for path in layers) and
             len(set(layers))==len(layers) and len({sources[path] for path in layers})==1 and
             tuple(layers) not in seen,'invalid composition layer order or canvas')
        seen.add(tuple(layers))


def shared_reads(groups,ids):
    need(isinstance(groups,list) and len(groups)<=len(ids)//2,'bad read group count')
    used=set()
    for group in groups:
        need(isinstance(group,list) and 2<=len(group)<=32,'bad read group size')
        for key in group:
            need(isinstance(key,str) and key in ids and key not in used,'invalid or duplicate read group member')
            used.add(key)

def validate(story):
    project(story['id'])
    if 'canvas' in story:
        canvas=story['canvas']
        need(isinstance(canvas,dict),'invalid canvas')
        w,h=canvas.get('width'),canvas.get('height')
        need(type(w)==int and type(h)==int and 1<=w<=8192 and 1<=h<=8192 and w*h<=16777216,'invalid canvas size')
    scenes,available,ids,refs=set(),set(),set(),set()
    voices=set()
    channel_samples={}
    channel_identities={}
    if 'performance' in story:check_stage(story['performance'],refs,story)
    if 'theme' in story:
        theme=story['theme']
        need(theme['style'] in ('original','classic','default'),'unknown theme')
        if 'mobileInterface' in theme:need(theme['mobileInterface']=='third' and theme['style']=='original','unknown mobile controls')
        sprites=theme.get('sprites',{})
        backdrops=theme.get('backdrops',[])
        tracks=theme.get('tracks',[])
        need(isinstance(sprites,dict) and len(sprites)<=768,'invalid sprites')
        need(isinstance(backdrops,list) and len(backdrops)<=4096,'invalid backdrops')
        if 'backdropLabels' in theme:
            captions=theme['backdropLabels']
            need(isinstance(captions,list) and len(captions)==len(backdrops) and
                 all(isinstance(x,str) and x.strip() for x in captions),'backdrop label count')
        need(isinstance(tracks,list) and len(tracks)<=256,'invalid tracks')
        for path in [*sprites.values(),*backdrops]:
            need(isinstance(path,str) and path.startswith('Art/'),'invalid graphic')
            media(path)
            refs.add(path)
        if 'mix' in theme:
            mix=theme['mix']
            need(isinstance(mix,dict) and all(type(mix.get(k)) in (float,int) and 0<=mix[k]<=1 for k in
                 ('speech','effects','music')),'invalid mix')
            if 'independentChannels' in mix:
                need(type(mix['independentChannels'])is bool,'invalid volume channel mode')
            master=mix.get('master',1)
            need(type(master) in (float,int) and 0<master<=1,'invalid mix master')
            corrections=mix.get('restored',{})
            need(isinstance(corrections,dict) and len(corrections)<=4096,'invalid gain table')
            for key,clip in corrections.items():
                need(re.fullmatch(r'(?:BGM|SE)/[a-zA-Z0-9_.-]{1,160}\.m4a',key) and isinstance(clip,dict) and
                     integer(clip.get('bytes')) and 1<=clip['bytes']<=512*MIB and
                     type(clip.get('factor')) in (int,float) and 0<clip['factor']<=8 and clip['factor']*master<=1 and
                     isinstance(clip.get('sha256'),str) and re.fullmatch('[a-f0-9]{64}',clip['sha256']),'invalid gain entry')
        if 'cover' in theme:
            box=theme['cover']
            need(isinstance(box,dict) and all(type(box.get(k)) in (int,float) for k in ('top','width','left','caption')),'invalid cover')
            need(.25<=box['top']<=.7 and .36<=box['width']<=.96 and 0<=box['left']<=1 and box['left']+box['width']<=1
                 and 0<=box['caption']<=box['top'],'cover out of bounds')
        if 'guide' in theme:
            pages=theme['guide']
            need(isinstance(pages,list) and len(pages)<=64,'invalid guide')
            for page in pages:
                for k in ['title','body']:string(page.get(k),'guide '+k)
        if 'settingsHelp' in theme:
            hints=theme['settingsHelp']
            need(isinstance(hints,list) and len(hints)<=128,'settings hints')
            keys=set()
            for hint in hints:
                need(isinstance(hint,dict) and integer(hint.get('section')) and -1<=hint['section']<=6,'settings section')
                for k in ('key','title','body'):
                    need(len(string(hint.get(k),'settings '+k)) <= (512 if k=='body' else 96),'settings '+k)
                need(hint['key'] not in keys,'duplicate help key')
                keys.add(hint['key'])
        if 'creditPages' in theme:
            pages=theme['creditPages']
            need(isinstance(pages,list) and len(pages)<=256 and all(x in sprites for x in pages),'credit page missing')
        if 'intro' in theme:
            film=theme['intro']
            need(isinstance(film,dict) and isinstance(film.get('path'),str) and film['path'].startswith('Movie/'),'invalid film')
            media(film['path'])
            refs.add(film['path'])
            cues=film.get('cues',[])
            need(isinstance(cues,list) and len(cues)<=4096,'invalid cues')
            last=0
            for cue in cues:
                need(type(cue.get('start')) in (int,float) and type(cue.get('end')) in (int,float)
                     and last<=cue['start']<cue['end']<=86400,'overlapping cues')
                need(len(string(cue.get('text'),'empty caption').encode())<=4096,'oversize caption')
                last=cue['end']
        for group,prompt in theme.get('choicePrompts',{}).items():
            need(isinstance(group,str) and 1<=len(group.encode())<=64 and isinstance(prompt,list)
                 and len(prompt)==3 and all(isinstance(v,str) and v.strip() for v in prompt),'choice prompt')
        if 'standingShift' in theme:
            need(type(theme['standingShift']) in (int,float) and 0<=theme['standingShift']<=.5,'standing shift outside canvas')
        if 'centreFront' in theme:
            need(type(theme['centreFront']) is bool,'invalid centre layer order')
        slots=story.get('toggles',[])
        extra=theme.get('galleryToggles',[])
        need(isinstance(extra,list) and isinstance(slots,list) and len(slots)+len(extra)<=256,'invalid display switch count')
        known=set()
        for option in slots+extra:
            need(isinstance(option,dict) and integer(option.get('flag')) and type(option.get('enabled'))==bool,'invalid display switch')
            need(option['flag'] not in known and len(string(option.get('label'),'display switch'))<=96,'duplicate or invalid display switch')
            known.add(option['flag'])
        shared=theme.get('sharedGalleryFlags',[])
        copied=theme.get('recallGalleryFlags',[])
        need(isinstance(copied,list) and all(integer(i) and i in {v['flag'] for v in extra} for i in copied)
             and len(set(copied))==len(copied),'invalid gallery flag copy')
        need(isinstance(shared,list) and all(integer(f) and f in {s['flag'] for s in slots} for f in shared),'invalid shared gallery flag')
        separate=theme.get('sourceLayers',[])
        need(isinstance(separate,list) and len(separate)<=32768,'invalid layer list')
        for path in separate:
            need(string(path,'source layer').startswith('Art/'),'source layer outside Art')
            media(path)
            refs.add(path)
        library=theme.get('listening',[])
        need(isinstance(library,list) and len(library)<=32768,'listening library too large')
        clips=set()
        for take in library:
            need(isinstance(take,dict) and take.get('kind')in ('effect','take','sample','startup'),'listening type')
            name=string(take.get('key'),'listening clip')
            need(name not in clips and re.fullmatch('[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}',name),'listening clip key')
            clips.add(name)
            need(integer(take.get('ms')) and 0<take['ms']<=3600000,'listening duration')
            need(len(string(take.get('title'),'listening name'))<=140,'listening title too long')
            if 'sampleChannel' in take:
                ch=take['sampleChannel']
                need(take['kind']=='sample' and integer(ch) and 0<=ch<=255 and ch not in channel_samples,'invalid or duplicate sample channel')
                channel_samples[ch]=take['title']
            source=take.get('source','effect')
            if source=='bonusWAV':
                need(take['kind']=='take' and 'sampleChannel' not in take,'bonus must be a separate take')
                path='Bonus/'+name+'.wav'
                media(path)
                refs.add(path)
                continue
            need(source in ('effect','voiceJA') and (take['kind']!='effect' or source=='effect'),
                 'invalid listening source')
            refs.add(('Voice/ja/' if source=='voiceJA' else 'SE/')+name+'.m4a')
        launch_keys={take['key'] for take in library if take['kind']=='startup'}
        if 'titleEffect' in theme:
            click=theme['titleEffect']
            need(theme.get('mobileInterface')=='third' and theme['style']=='original' and
                 isinstance(click,str) and any(t['key']==click and t['kind']=='effect' and
                     t.get('source','effect')=='effect' and 1<=t['ms']<=500 for t in library),
                 'invalid or unregistered title effect')
            refs.add('SE/'+click+'.m4a')
        if 'launchVoices' in theme:
            launch=theme['launchVoices']
            need(isinstance(launch,list) and 1<=len(launch)<=1024 and
                 all(isinstance(k,str) and k in launch_keys for k in launch),'unregistered launch audio')
        if 'launchTiming' in theme:
            cue=theme['launchTiming']
            need(isinstance(cue,dict) and theme.get('launchVoices'),'launch timing needs registered launch voices')
            holds=cue.get('holdsMS')
            card,delay=cue.get('card'),cue.get('delayMS')
            need(isinstance(holds,list) and 1<=len(holds)<=32 and
                 all(integer(t) and 1<=t<=120000 for t in holds) and
                 integer(card) and 1<=card<=len(holds) and integer(delay) and 0<=delay<holds[card-1] and
                 all('splash'+str(i+1) in sprites for i in range(len(holds))),'invalid launch timing or opening cards')
        if 'voicePreview' in theme:
            need(isinstance(theme['voicePreview'],str) and theme['voicePreview'] in launch_keys,'unknown master volume sample')
        plates=theme.get('pictures',[])
        need(isinstance(plates,list) and len(plates)<=32768,'picture catalogue too large')
        for plate in plates:
            need(isinstance(plate,dict) and (plate.get('bg') or plate.get('layers')),'empty picture')
            frames(plate,refs)
            if 'details' in plate:
                stack=plate['details']
                need(isinstance(stack,list) and 1<=len(stack)<=64,'invalid picture steps')
                for step in stack:
                    need(isinstance(step,dict) and set(step)<={'layers','dim'} and type(step.get('dim',False)) is bool,
                         'invalid detail attributes')
                    need(isinstance(step.get('layers'),list) and 1<=len(step['layers'])<=24 and
                         all(isinstance(layer,dict) and isinstance(layer.get('path'),str) for layer in step['layers']),
                         'invalid detail layers')
                    frames(step,refs)
        for index,targets in [('pictureIndex',{p.get('bg')for p in plates if p.get('bg')}),
                              ('backdropIndex',set(backdrops)),
                              ('sourceLayerIndex',set(separate)),
                              ('sourceLayerOriginals',set(separate))]:
            previews=theme.get(index,{})
            need(isinstance(previews,dict) and set(previews).issubset(targets),'orphaned thumbnail')
            for base,path in previews.items():
                need(index!='sourceLayerOriginals' or path!=base,'repeated colour master')
                need(isinstance(path,str) and path.startswith('Art/'),'invalid thumbnail')
                media(path)
                refs.add(path)
        cards=theme.get('archiveCards',[])
        need(isinstance(cards,list) and len(cards)<=4096,'invalid archive cards')
        card_paths=set()
        for card in cards:
            need(isinstance(card,dict) and len(string(card.get('group'),'archive group'))<=64 and
                 len(string(card.get('title'),'archive title'))<=120,'invalid archive labels')
            w,h=card.get('width'),card.get('height')
            need(integer(w) and integer(h) and 1<=w<=8192 and 1<=h<=8192 and w*h<=16777216,'invalid archive dimensions')
            path=string(card.get('path'),'archive art')
            need(path.startswith('Art/') and path not in card_paths,'invalid or repeated archive art')
            media(path)
            refs.add(path)
            card_paths.add(path)
        check_archive_compositions(theme.get('archiveCompositions',[]),cards)
        cast=theme.get('cast',[])
        need(isinstance(cast,list) and len(cast)<=512,'too many portrait sets')
        check_portrait_atlas(theme,refs)
        for item in cast:
            string(item.get('name'),'portrait name')
            need(isinstance(item.get('poses'),list) and 1<=len(item['poses'])<=512,'portrait poses')
            need(isinstance(item.get('faces'),list) and len(item['faces'])<=512,'portrait faces')
            need(all(isinstance(p,dict) and 'posePreviews' not in p for p in item['poses']),'misplaced pose preview')
            poses={str(i) for i in range(len(item['poses']))}
            for face in item['faces']:
                need(isinstance(face,dict),'invalid expression')
                samples=face.get('posePreviews',{})
                need(isinstance(samples,dict) and set(samples)<=poses,'unknown portrait pose')
                for path in samples.values():
                    need(string(path,'pose sample').startswith('Art/'),'invalid pose sample')
                    media(path)
                    refs.add(path)
            for piece in item['poses']+item['faces']:
                string(piece.get('name'),'portrait label')
                if 'preview' in piece:
                    preview=string(piece['preview'],'portrait thumbnail')
                    need(preview.startswith('Art/'),'invalid portrait thumbnail')
                    media(preview)
                    refs.add(preview)
                path=string(piece.get('path'),'portrait art')
                need(path.startswith('Art/'),path)
                media(path)
                refs.add(path)
        check_controls(theme,story)
        for track in tracks:
            need(isinstance(track,str) and re.fullmatch(r'[a-zA-Z0-9_.-]{1,160}',track),'track key')
            refs.add('BGM/'+track+'.m4a')
        for field in ('titleArt','messageArt','slotArt','choiceArt','stripArt'):
            if theme.get(field):
                need(theme[field].startswith('Art/'),field)
                refs.add(theme[field])
        for key,category in [('extrasBgm','BGM/'),('creditsBgm','BGM/'),('sampleEffect','SE/')]:
            if theme.get(key):
                need(re.fullmatch(r'[a-zA-Z0-9_.-]{1,160}',theme[key]),key)
                refs.add(category+theme[key]+'.m4a')
        if theme.get('titleBgm'):
            need(re.fullmatch(r'[a-zA-Z0-9_.-]{1,160}',theme['titleBgm']),'titleBgm')
            refs.add('BGM/'+theme['titleBgm']+'.m4a')
    transition_sources=set()
    for scene in story['scenes']:
        sid=string(scene['id'],'scene id')
        need(sid not in scenes,'duplicate chapter '+sid)
        scenes.add(sid)
        string(scene['title'],sid)
        if 'section' in scene:string(scene['section'],sid)
        need(type(scene.get('available',True))==bool and isinstance(scene['lines'],list),sid)
        if scene.get('available',True):available.add(sid)
        else:need(not scene['lines'] and not scene.get('choices') and not scene.get('next'),'inactive chapter has content: '+sid)
        for exit_key in ('closing','recallClosing'):
            if exit_key not in scene:continue
            end=scene[exit_key]
            local={q['id'] for q in scene['lines']}
            need(isinstance(end,dict) and end and set(end)<=local,'terminal fade origins '+sid)
            for c in end.values():
                need(isinstance(c,dict) and set(c)<={'kind','color','stepMS','holdMS','stopScoreMS'} and
                     (c.get('kind')=='blackout' or exit_key=='recallClosing' and c.get('kind')=='hold' and
                      integer(c.get('holdMS')) and c['holdMS']>0),'terminal fade '+sid)
                for field,minimum,maximum in [('color',0,0xffffff),('stepMS',1,250),('holdMS',0,10000)]:
                    if field in c:need(integer(c[field]) and minimum<=c[field]<=maximum,'terminal fade field '+sid)
                if 'stopScoreMS' in c:
                    ms=c.get('holdMS',100)+(16*c.get('stepMS',20) if c['kind']=='blackout' else 0)
                    need(exit_key=='recallClosing' and integer(c['stopScoreMS']) and 0<=c['stopScoreMS']<=ms,
                         'replay music cutoff '+sid)
        for row in scene['lines']:
            lid=string(row['id'],'line id')
            need(lid not in ids,'duplicate line '+lid)
            ids.add(lid)
            string(row['zh'],'missing text '+lid)
            ruby_ja(row)
            for attr in ('name','ja','nameJa','place','effect','voice','voiceRole','bgm','se','bg'):
                if attr in row:need(isinstance(row[attr],str),'bad '+attr+' '+lid)
            if 'screenColor' in row:
                need(integer(row['screenColor']) and 0<=row['screenColor']<=0xffffff,'transition color '+lid)
            if 'waitBefore' in row:
                wait = row['waitBefore']
                need(isinstance(wait,dict) and set(wait)=={'canSkip','stopEffect'} and
                     all(type(v) is bool for v in wait.values()),'silent wait '+lid)
            sound_routes(row,transition_sources)
            if 'transitions' in row:
                commands=row['transitions']
                need(isinstance(commands,list) and 1<=len(commands)<=32,'transition list '+lid)
                total=0
                for cue in commands:
                    need(isinstance(cue,dict) and set(cue)<={'kind','stepMS','color','holdMS','count','from','flag','value','useTarget','direct','catalog','bridge','frame'},
                         'transition fields '+lid)
                    if 'bridge' in cue:need(type(cue['bridge']) is bool and (not cue['bridge'] or 'from' in cue),'transition bridge '+lid)
                    if 'catalog' in cue:need(type(cue['catalog']) is bool,'catalog condition '+lid)
                    if 'direct' in cue:
                        need(type(cue['direct']) is bool and not (cue['direct'] and 'from' in cue),
                             'direct entry condition '+lid)
                    if 'flag' in cue or 'value' in cue:
                        need(integer(cue.get('flag')) and integer(cue.get('value')),'transition condition '+lid)
                    if 'useTarget' in cue:need(type(cue['useTarget']) is bool,'transition stage '+lid)
                    kind=cue.get('kind')
                    if 'frame' in cue:
                        v=cue['frame']
                        need(kind in ('fade','fadeIn') and not cue.get('useTarget') and
                             isinstance(v,dict) and set(v)<={'bg','layers'} and
                             (v.get('bg') or v.get('layers')) and
                             ('bg' not in v or isinstance(v['bg'],str) and v['bg'].startswith('Art/')) and
                             isinstance(v.get('layers',[]),list) and
                             all(isinstance(l,dict) and isinstance(l.get('path'),str) for l in v.get('layers',[])),
                             'intermediate artwork '+lid)
                        frames(v,refs)
                    need(kind in ('color','blackout','fadeIn','flash','quake','fade','hold'),'transition kind '+lid)
                    need(kind!='color' or 'color' in cue,'transition color missing '+lid)
                    need(kind=='flash' or 'count' not in cue,'transition count '+lid)
                    for key,low,high in [('color',0,0xffffff),('stepMS',1,250),('holdMS',0,10000),('count',0,64)]:
                        if key in cue:need(integer(cue[key]) and low<=cue[key]<=high,'transition value '+lid)
                    if 'from' in cue:
                        origins=cue['from']
                        need(isinstance(origins,list) and 1<=len(origins)<=256 and
                             all(isinstance(x,str) and x.strip() and len(x.encode('utf8'))<=256 for x in origins)
                             and len(set(origins))==len(origins),'transition origins '+lid)
                        transition_sources.update(origins)
                    ramp=16*cue.get('stepMS',20)
                    ms={'color':2*ramp+cue.get('holdMS',1000),'blackout':ramp+cue.get('holdMS',100),
                        'fadeIn':ramp+cue.get('holdMS',0),'hold':cue.get('holdMS',0),
                        'flash':cue.get('holdMS',133)+2*cue.get('stepMS',34)*cue.get('count',0),
                        'quake':cue.get('holdMS',500),'fade':cue.get('holdMS',350)}[kind]
                    total+=ms
                    need(ms>0 and total<=60000,'transition time '+lid)
            if 'localSpeech' in row:
                plan=row['localSpeech']
                need(isinstance(plan,dict) and plan.get('project')==story['id'] and plan.get('id')==lid,'speech source '+lid)
                need(row.get('voice') and plan.get('take')==row['voice'] and row.get('ja'),'speech recording '+lid)
                need(plan.get('caption')==row['zh'] and plan.get('actor')==(row.get('voiceRole') or row.get('name') or row.get('nameJa')),'speech binding '+lid)
                need(1<=len(string(plan.get('input'),'speech text'))<=72 and
                     re.fullmatch('[0-9a-f]{64}',string(plan.get('sourceSHA256'),'speech digest')),'speech digest '+lid)
            if 'voiceChannel' in row:
                need(integer(row['voiceChannel']) and 0<=row['voiceChannel']<=255,'voice group '+lid)
                if row.get('voice') and row['voiceChannel'] and scene.get('available',True):
                    who=(row.get('voiceRole') or row.get('name') or row.get('nameJa') or '').strip()
                    if who:channel_identities.setdefault(row['voiceChannel'],set()).add(who)
            frames(row,refs)
            if 'insert' in row:
                insert=row['insert']
                need(isinstance(insert,dict) and ('flag' not in insert or integer(insert['flag'])),lid)
                steps=insert.get('steps')
                need(isinstance(steps,list) and 1<=len(steps)<=64,lid)
                for step in steps:
                    need(integer(step.get('milliseconds')) and 40<=step['milliseconds']<=12000,lid)
                    need(isinstance(step.get('layers'),list) and 1<=len(step['layers'])<=24,lid)
                    frames(step,refs)
            if 'variant' in row:
                a=row['variant']
                need(integer(a['flag']) and integer(a['value']),lid)
                if 'screenColor' in a:
                    need(integer(a['screenColor']) and 0<=a['screenColor']<=0xffffff,'variant transition color '+lid)
                if 'clear' in a:need(type(a['clear']) is bool,'invalid clear flag')
                frames(a,refs)
            for attr,folder in [('se','SE'),('bgm','BGM'),('voice','Voice/ja')]:
                if row.get(attr):
                    need(re.fullmatch(r'[a-zA-Z0-9_.-]{1,160}',row[attr]),lid)
                    path=folder+'/'+row[attr]+'.m4a'
                    if attr=='voice':voices.add(row[attr])
                    else:refs.add(path)
    need(transition_sources<=ids,'unknown transition origin')
    need(set((story.get('theme') or {}).get('mix',{}).get('restored',{}))<=refs,'unused mix correction')
    sample_roles=set()
    for ch,role in channel_samples.items():
        if ch:
            need(channel_identities.get(ch)=={role} and role not in sample_roles,'wrong sample role for channel '+str(ch))
            sample_roles.add(role)
    need(ids and story.get('start',story['scenes'][0]['id']) in available,'missing start')
    for sc in story['scenes']:
        if 'interlude' in sc:need(type(sc['interlude'])==bool,'bad scene kind')
        if 'next' in sc:need(sc['next'] in available and not sc.get('choices'),sc['id'])
        for opt in sc.get('choices',[]):
            need(opt['target'] in available,sc['id'])
            string(opt['label'],sc['id'])
    for toggle in story.get('toggles',[]):
        need(integer(toggle['flag']) and type(toggle['enabled'])==bool,'invalid setting')
        string(toggle['label'],'setting label')
    if 'flow' in story:
        flow=story['flow'];code=flow['code']
        def target(x):
            need(integer(x) and 0<=x<len(code),'unknown pc '+str(x))
        target(flow['start'])
        if flow.get('additional') is not None:target(flow['additional'])
        for sid,pc in flow['entries'].items():
            need(sid in available,'unknown chapter '+sid);target(pc)
        seen=set()
        stop_keys=set()
        for pc,op in enumerate(code):
            kinds=set(op)&{'choices','line','set','add','target','end','unavailable'}
            need(len(kinds)==1,'invalid opcode '+str(pc))
            kind=kinds.pop()
            if kind=='line':
                need(op['line'] in ids,op['line'])
                seen.add(op['line'])
            if 'stopKey' in op:
                key=op['stopKey']
                need(kind in ('choices','end','unavailable') and integer(key) and key>=0 and key not in stop_keys,'invalid save anchor')
                stop_keys.add(key)
            if 'preset' in op:
                need(kind=='choices' and len(op['choices'])==2 and len(string(op['preset'],'preset').encode())<=64,'bad branch preset')
            if kind=='choices':
                need(1<=len(op['choices'])<=64,'invalid menu size')
                for opt in op['choices']:
                    target(opt['target']);string(opt['label'],pc);tests(opt.get('tests',[]),pc)
                    if 'labelJa' in opt:
                        need(isinstance(opt['labelJa'],str) and len(opt['labelJa'].encode())<=512,'choice locale '+str(pc))
            if kind in ('set','add'):need(integer(op[kind]) and integer(op['value']),pc)
            if kind in ('end','unavailable'):need(op[kind] is True,pc)
            if kind=='target':target(op['target']);tests(op.get('tests',[]),pc)
            if kind in ('line','set','add') or op.get('tests'):target(pc+1)
        recovery=flow.get('legacyMenus',[])
        need(isinstance(recovery,list) and len(recovery)<=128,'invalid old save menu list')
        for menu in recovery:
            need(isinstance(menu,dict) and set(menu)=={'stopKey','choices'},'invalid old save menu')
            k=menu['stopKey']
            need(integer(k) and k>=0 and k not in stop_keys,'old save key conflict')
            stop_keys.add(k)
            need(isinstance(menu['choices'],list) and 1<=len(menu['choices'])<=64,'bad old save choices')
            for opt in menu['choices']:
                need(isinstance(opt,dict) and set(opt)=={'label','target'},'invalid old save choice')
                need(len(string(opt['label'],'previous label').encode())<=512,'old save label too long')
                target(opt['target'])
        for sc in story['scenes']:
            if sc['id'] in flow['entries']:
                need(all(x['id'] in seen for x in sc['lines']),'unreferenced line in '+sc['id'])
    recalls=story.get('theme',{}).get('recalls',[])
    recall_delay=story.get('theme',{}).get('recallDelayMS',0)
    need(integer(recall_delay) and 0<=recall_delay<=1000,'invalid gallery start wait')
    need(isinstance(recalls,list) and len(recalls)<=4096,'invalid chapter replay catalogue')
    keys=set()
    reserved={c['flag'] for c in story.get('toggles',[])}
    for route in recalls:
        need(isinstance(route,dict),'invalid replay')
        rid=project(route.get('id'))
        need(rid not in keys,'duplicate replay')
        keys.add(rid)
        need(len(string(route.get('group'),'replay group'))<=64 and integer(route.get('number'))
             and 1<=route['number']<=4096,'invalid replay group')
        sections=route.get('chapters')
        need(isinstance(sections,list) and 1<=len(sections)<=16 and
             all(isinstance(s,str) and s in available for s in sections),'unknown replay chapter')
        flags=route.get('flags')
        need(isinstance(flags,dict) and len(flags)<=64 and
             all(isinstance(k,str) and re.fullmatch(r'(?:0|[1-9][0-9]{0,8})',k) and int(k) not in reserved
                 and integer(v) and -1_000_000<=v<=1_000_000 for k,v in flags.items()),'invalid replay flags')
    if any('routes' in s or 'originalPages' in s for s in story['scenes']):
        directory(story,available,ids,keys)
    if 'sharedReadGroups' in story:shared_reads(story['sharedReadGroups'],ids)
    for path in refs:media(path)
    return dict(project=story['id'],scenes=len(scenes),active=len(available),lines=len(ids),voice_keys=len(voices)),refs,voices,ids,scenes
def local(root,rel):
    parts=prefix(rel)
    f=root
    for part in parts:
        f=f/part
        need(not f.is_symlink() and not getattr(f,'is_junction',lambda:False)(),rel)
    need(f.is_file() and f.resolve().is_relative_to(root.resolve()),'missing '+rel)
    return f
def loadbook(root):
    if (root/'book.json').is_file():
        meta=dec(local(root,'book.json').read_bytes())
        order=meta.pop('chapters')
        need(all(k.startswith('Chapters/') and k.endswith('.json') for k in order),'bad chapter list')
        meta['scenes']=[dec(local(root,k).read_bytes()) for k in order]
        if meta.pop('useFlowFile',False):meta['flow']=dec(local(root,'flow.json').read_bytes())
        return meta
    return dec(local(root,'story.json').read_bytes())
def locale(doc,ids=None,scenes=None):
    need(doc and not set(doc)-{'lines','titles'},'unknown locale section')
    need(doc.get('lines') or doc.get('titles'),'empty locale')
    for lid,entry in doc.get('lines',{}).items():
        need(ids is None or lid in ids,'unknown line '+lid)
        need(entry and not set(entry)-{'text','name'},lid)
        for text in entry.values():string(text,lid)
    for sid,name in doc.get('titles',{}).items():
        need(scenes is None or sid in scenes,'unknown chapter '+sid);string(name,sid)
def content(root):
    story=loadbook(root)
    stats,refs,voices,_,_=validate(story)
    files={'story.json':enc(story)}
    for path in sorted(refs):files[path]=local(root,path)
    for name in sorted(voices):
        options=['Voice/'+lang+'/'+name+'.m4a' for lang in ('ja','zh')]
        need(any((root/p).is_file() for p in options),'missing voice '+name)
        for path in options:
            if (root/path).exists():files[path]=local(root,path)
    return files,stats
def patch(directory,proj,book=None):
    project(proj)
    lineids=scenes=None
    if book:
        stats,_,_,lineids,scenes=validate(loadbook(book))
        need(stats['project']==proj,'patch belongs to another project')
    files={}
    for p in sorted(directory.rglob('*')):
        if not p.is_file():continue
        rel=p.relative_to(directory).as_posix()
        path=local(directory,rel)
        if rel in ('Locales/zh.json','Locales/ja.json'):
            d=dec(path.read_bytes());locale(d,lineids,scenes);files[rel]=enc(d)
        else:media(rel);files[rel]=path
    return files
def opened(data):
    return io.BytesIO(data) if isinstance(data,bytes) else Path(data).open('rb')
def transfer(src,n=None,dest=None):
    digest=hashlib.sha256()
    total=0
    while n is None or total<n:
        chunk=src.read(MIB if n is None else min(MIB,n-total))
        if not chunk:break
        digest.update(chunk);total+=len(chunk)
        if dest:dest.write(chunk)
    return total,digest.hexdigest()
def paths_ok(items,mode):
    need(mode in ('full','patch') and 0<len(items)<=120000,'invalid manifest')
    names=set()
    for e in items:
        path=e['path']
        if path not in ({'story.json'} if mode=='full' else {'Locales/zh.json','Locales/ja.json'}):media(path)
        norm=key(path)
        need(norm not in names,'duplicate path '+path)
        names.add(norm)
        need(integer(e['size']) and 0<e['size']<=512*MIB and re.fullmatch('[0-9a-f]{64}',e['sha256']),path)
        if path=='story.json':need(e['size']<=192*MIB,'story too large')
    if mode=='full':need('story.json' in names,'no story.json')
def build(path,files,proj,mode='full'):
    entries=[]
    for name,data in sorted(files.items()):
        with opened(data) as stream:size,digest=transfer(stream)
        entries.append(dict(path=name,size=size,sha256=digest))
    paths_ok(entries,mode)
    header=enc(dict(mode=mode,project=project(proj),files=entries))
    need(len(header)<=32*MIB,'oversize manifest')
    path=Path(path);path.parent.mkdir(exist_ok=True,parents=True)
    tmp=None
    try:
        with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as output:
            tmp=Path(output.name)
            output.write(MAGIC+struct.pack('<Q',len(header))+header)
            for entry in entries:
                with opened(files[entry['path']]) as src:n,sha=transfer(src,dest=output)
                need(n==entry['size'] and sha==entry['sha256'],'source changed: '+entry['path'])
        os.replace(tmp,path)
    finally:
        if tmp and tmp.exists():tmp.unlink()
    return {'mode':mode,'files':len(files),'bytes':path.stat().st_size}
def verify(path):
    with Path(path).open('rb') as f:
        need(f.read(8)==MAGIC,'invalid header')
        length,=struct.unpack('<Q',f.read(8));need(0<length<=32*MIB,'manifest too large')
        meta=dec(f.read(length));items=meta['files'];mode=meta['mode'];project(meta['project'])
        paths_ok(items,mode)
        stats={}
        names={item['path'] for item in items}
        for item in items:
            name=item['path']
            isjson=name.endswith('.json')
            static=io.BytesIO() if isjson else None
            n,sha=transfer(f,item['size'],static)
            need(n==item['size'] and sha==item['sha256'],'damaged '+name)
            if name=='story.json':
                stats,refs,voices,_,_=validate(dec(static.getvalue()))
                need(stats['project']==meta['project'],'id mismatch')
                need(refs.issubset(names),'missing references '+str(sorted(refs-names)[:2]))
                for voice in voices:need(any('Voice/'+lang+'/'+voice+'.m4a' in names for lang in ('ja','zh')),voice)
            elif isjson:locale(dec(static.getvalue()))
        need(f.read(1)==b'','trailing bytes')
    return dict(mode=mode,files=len(items),**stats)
def main():
    cli=argparse.ArgumentParser(description=__doc__)
    commands=cli.add_subparsers(dest='op',required=True)
    v=commands.add_parser('verify');v.add_argument('path',type=Path)
    for op in ('check','pack','patch'):
        q=commands.add_parser(op);q.add_argument('root',type=Path)
        if op!='check':q.add_argument('out',type=Path)
        if op=='patch':
            q.add_argument('--project',required=True);q.add_argument('--base',type=Path)
    opts=cli.parse_args()
    if opts.op=='verify':stats=verify(opts.path)
    elif opts.op=='patch':
        files=patch(opts.root,opts.project,opts.base)
        stats=build(opts.out,files,opts.project,'patch')
    else:
        files,stats=content(opts.root)
        if opts.op=='pack':stats.update(build(opts.out,files,stats['project']))
    print(json.dumps(stats,ensure_ascii=False))
if __name__=='__main__':
    try:main()
    except (ValueError,OSError,KeyError,TypeError,IndexError,struct.error) as err:
        print('Error:',err,file=sys.stderr)
        sys.exit(1)
