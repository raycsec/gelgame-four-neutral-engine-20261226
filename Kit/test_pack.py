import ffpack as kit
from pathlib import Path
import copy,tempfile, unittest,struct,json
EXAMPLE=Path(__file__).resolve().parent/'Examples'
class PackTests(unittest.TestCase):
    def setUp(self):
        self.folder=tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.out=Path(self.folder.name)/'example.ffpack'
        self.root=EXAMPLE/'Clock'
        self.story=kit.loadbook(self.root)
    def test_roundtrip(self):
        files,stats=kit.content(self.root)
        self.assertEqual(stats['lines'],4)
        kit.build(self.out,files,stats['project'])
        first=self.out.read_bytes()
        self.assertEqual(kit.verify(self.out)['active'],3)
        kit.build(self.out,files,stats['project'])
        self.assertEqual(first,self.out.read_bytes())
        self.assertEqual(first[:8],b'FFPACK01')
        length=struct.unpack('<Q',first[8:16])[0]
        self.assertEqual(len(kit.dec(first[16:16+length])['files']),1)
    def test_settings_help(self):
        data=copy.deepcopy(self.story)
        data['theme']={'style':'original','sprites':{}}
        valid=dict(section=0,key='music',title='音乐',body='调整音量。')
        data['theme']['settingsHelp']=[valid]
        kit.validate(data)
        for bad in [None,{},[valid,valid],[None],[dict(valid,key='')],[dict(valid,body=' '*3)],
                    [dict(valid,section=7)],[dict(valid,section=True)],[dict(valid,body='x'*513)]]:
            data['theme']['settingsHelp']=bad
            with self.assertRaises(ValueError):kit.validate(data)

    def test_silent_wait(self):
        data=copy.deepcopy(self.story)
        row=data['scenes'][0]['lines'][0]
        row['waitBefore']={'canSkip':True,'stopEffect':False}
        kit.validate(data)
        for bad in [[],{},True,{'canSkip':1,'stopEffect':False},
                    {'canSkip':True,'stopEffect':False,'voice':'extra'}]:
            row['waitBefore']=bad
            with self.assertRaises(ValueError):kit.validate(data)

    def test_stage_audio(self):
        data=copy.deepcopy(self.story)
        origin,row=data['scenes'][0]['lines'][:2]
        actions=[dict(atMS=0,op="playse"),dict(atMS=366,op="stopse"),
                 dict(atMS=450,reducedMS=390,op="stopbgm"),dict(atMS=450,reducedMS=390,op="playbgm")]
        route={"mode":"story","from":[origin['id']],"durationMS":500,"reducedDurationMS":400,"cues":actions}
        row.update(bgm="music",se="bell",transitions=[dict(kind='hold',holdMS=500)],
                   stageSounds=[route,dict(route,mode="bridge"),dict(route,mode="catalog",**{"from":[]})])
        kit.validate(data)
        for invalid in [[],[None],[{}],[route,route],[dict(route,durationMS=True)],
                        [dict(route,mode="bad")],[dict(route,mode="bridge",**{"from":[]})],
                        [dict(route,**{"from":["missing"]})],[dict(route,**{"from":[origin['id']]*2})],
                        [dict(route,cues=[])],[dict(route,cues=actions[::-1])],
                        [dict(route,cues=[dict(atMS=10,op="playse",key="other")])],
                        [dict(route,cues=[dict(atMS=10,op="stopse",reducedMS=11)])],
                        [dict(route,cues=[dict(atMS=10,op="load")])],
                        [dict(route,reducedDurationMS=389)]]:
            row["stageSounds"]=invalid
            with self.assertRaises(ValueError):kit.validate(data)
        row["stageSounds"]=[route]
        for key in ("se","bgm"):
            value=row.pop(key)
            with self.assertRaises(ValueError):kit.validate(data)
            row[key]=value
        row["waitBefore"]=dict(canSkip=False,stopEffect=True)
        with self.assertRaises(ValueError):kit.validate(data)

    def test_staff_menu(self):
        data=copy.deepcopy(self.story)
        theme=data["theme"]={"style":"original","tracks":["library"]}
        theme["sprites"]={k:"Art/ui/"+k+".png" for k in ("entry","background","back","exit","tile","page")}
        item=dict(kind="hint",button="tile",page="page",x=104,y=112)
        spec=dict(music="library",entry="entry",background="background",back="back",exit="exit",
                  items=[item],rows=[1])
        theme["staffMenu"]=spec
        kit.validate(data)
        for invalid in [[],{},dict(spec,rows=[0]),dict(spec,music="missing"),
                        dict(spec,back="exit"),dict(spec,items=[dict(item,x=1025)]),
                        dict(spec,items=[dict(item,kind="script")]),
                        dict(spec,items=[dict(item,x=910,y=5)]),dict(spec,items=[dict(item,y=-1)])]:
            theme["staffMenu"]=invalid
            with self.assertRaises(ValueError):kit.validate(data)

    def test_route_transitions(self):
        data=copy.deepcopy(self.story)
        origin,row=data['scenes'][0]['lines'][:2]
        cue=dict(kind='color',color=0xffffff,stepMS=120,holdMS=1000,**{'from':[origin['id']]})
        row['transitions']=[cue,dict(kind='flash',count=3)]
        kit.validate(data)
        for commands in [[],[None],[{}],[dict(kind='color')],[dict(cue,color=True)],
                         [dict(cue,stepMS=0)],[dict(cue,count=3)],[dict(cue,holdMS=-1)],
                         [dict(cue,**{'from':['missing']})],[cue]*14]:
            row['transitions']=commands
            with self.assertRaises(ValueError):kit.validate(data)

    def test_transition_art(self):
        data=copy.deepcopy(self.story)
        first,row=data['scenes'][0]['lines'][:2]
        pose=dict(path='Art/pose.png',x=12,tests=[dict(flag=9,op='==',value=1)])
        step=dict(kind='fade',frame=dict(bg='Art/sky.png',layers=[pose]),holdMS=100)
        row['transitions']=[step,dict(kind='fadeIn',frame=dict(bg='Art/sky.png')),
                            dict(kind='fade',bridge=True,**{'from':[first['id']]})]
        _,refs,*_=kit.validate(data)
        self.assertTrue({'Art/pose.png','Art/sky.png'}<=refs)
        for bad in [dict(step,kind='flash'),dict(step,useTarget=True),dict(step,bridge=True),
                    dict(step,direct=True,**{'from':[first['id']]}),dict(step,catalog='false')]:
            row['transitions']=[bad]
            with self.assertRaises(ValueError):kit.validate(data)
        for frame in [None,[],{},dict(bg=2),dict(layers=[]),dict(layers=[None]),dict(layers=[dict(path='BGM/a.mp4')]),
                      dict(bg='Art/../out.png'),dict(layers=[dict(pose,width=0)]),dict(bg='Art/a.png',voice='x')]:
            row['transitions']=[dict(step,frame=frame)]
            with self.assertRaises(ValueError):kit.validate(data)

    def test_gallery_ending(self):
        data=copy.deepcopy(self.story)
        scene=data['scenes'][0]
        key=scene['lines'][0]['id']
        data.setdefault('theme',dict(style='original',sprites={}))['recallDelayMS']=32
        scene['recallClosing']={key:dict(kind='hold',holdMS=300)}
        scene['closing']={key:dict(kind='blackout',holdMS=0)}
        kit.validate(data)
        for wrong in [{}, {'lost':dict(kind='blackout')}, {key:dict(kind='fade')},
                      {key:dict(kind='hold',holdMS=0)}, {key:dict(kind='blackout',holdMS=-1)}]:
            scene['recallClosing']=wrong
            with self.assertRaises(ValueError):kit.validate(data)
        del scene['recallClosing']
        data['theme']['recallDelayMS']=1001
        with self.assertRaises(ValueError):kit.validate(data)

    def test_atlas(self):
        data=copy.deepcopy(self.story)
        data['theme']={'style':'original','sprites':{'title':'Art/menu/title.png'},
                       'tracks':['track01'],'backdrops':['Art/sky.png']}
        _,refs,*_=kit.validate(data)
        self.assertTrue({'Art/menu/title.png','Art/sky.png','BGM/track01.m4a'}.issubset(refs))
        for key,bad in [('sprites',{'oops':'Art/../outside.png'}),('tracks',['../../']),('backdrops',['file://a.png'])]:
            unsafe=copy.deepcopy(data)
            unsafe['theme'][key]=bad
            with self.assertRaises(ValueError):kit.validate(unsafe)
    def test_native_controls(self):
        data=copy.deepcopy(self.story)
        slots=['galleryGroup_0','galleryDone','standingGroup_0']
        keys=[s['lines'][0]['id'] for s in data['scenes'][:2]]
        cells={slot:3 for slot in slots}
        atlas=dict(cells=cells,alternatives={slots[0]:dict(slot=slots[1],flag=12)},
                   unlocks=[{'flag':12,'from':keys[0],'to':keys[1]}],
                   standing=[dict(normal=[dict(actorIndex=0,poseIndex=0)],large=[])],
                   standingBackgrounds=[[0]],standingExpressions=[[0]],
                   standingHair=[dict(actorIndex=0,poseIndex=0,hairPoseIndex=1)],posePageSize=10,expressionPageSize=28,
                   pictures=[dict(title='Harbor',slot=slots[0],cards=[[0,1],[2]])])
        timing=dict(fadeMS=320,openingMS=[4000],creditsMS=[6000],creditEdges={keys[0]:[keys[1]]},creditEndKeys={})
        sprites={s:'Art/'+s+'.png' for s in slots+['staff','splash1']}
        data['theme']=dict(style='original',sprites=sprites,controls=atlas,creditPages=['staff'],presentation=timing,
                           backdrops=['Art/pier.png'],pictures=[{'bg':'Art/p'+str(n)+'.png'} for n in range(3)],
                           cast=[dict(name='Pilot',poses=[dict(name=x,path='Art/'+x+'.png') for x in ['Hat','Scarf']],
                                      faces=[dict(name='Smile',path='Art/smile.png')])])
        _,media,*_=kit.validate(data)
        self.assertTrue(set(sprites.values())<=media)
        for panel,field,bad in [
            ('controls','cells',{**cells,slots[1]:1}),('controls','cells',{**cells,slots[2]:True}),
            ('controls','unlocks',[{'flag':12,'from':keys[0],'to':'gone'}]),
            ('controls','unlocks',[{'flag':12,'stopKeys':[-1]}]),
            ('controls','alternatives',{slots[0]:dict(flag=12,slot=slots[0])}),
            ('controls','standingBackgrounds',[[0],[0]]),('controls','standingExpressions',[[1]]),
            ('controls','standingHair',[dict(actorIndex=0,poseIndex=1,hairPoseIndex=1)]),
            ('controls','standingHair',atlas['standingHair']*2),
            ('controls','posePageSize',0),('controls','expressionPageSize',129),
            ('controls','pictures',[dict(title='Port',slot=slots[0],cards=[[0],[0]])]),
            ('controls','pictures',[dict(title='Port',slot=slots[0],cards=[[]])]),
            ('controls','recallGroupSizes',[1]),('presentation','openingMS',[500,500]),
            ('presentation','creditEdges',{keys[0]:['gone']}),('presentation','creditEndKeys',{keys[1]:[100]}),
            ('presentation','fadeMS',-1),('presentation','creditsMS',[True]),('presentation','creditsMS',[0])
        ]:
            broken=copy.deepcopy(data)
            broken['theme'][panel][field]=bad
            with self.subTest(field=field,bad=bad),self.assertRaises(ValueError):kit.validate(broken)

    def test_gallery_collection(self):
        data=copy.deepcopy(self.story)
        ids=[c['lines'][0]['id'] for c in data['scenes'][:2]]
        names=('0123456789abcdef','fedcba9876543210')
        slot='galleryGroup_0'
        cards=[dict(position=2,groups=[dict(key=names[0],indices=[0,0])]),
               dict(position=18,groups=[dict(key=names[1],indices=[1,2])])]
        events={ids[0]:dict(regular=names[0]),ids[1]:dict(flag=44,value=1,matching=names[1])}
        atlas=dict(cells={slot:3},pictures=[dict(title='Fog',slot=slot,cards=[[0],[1,2]],progress=cards)],
                   pictureMarks=events)
        keys=[slot,'galleryPending']+['gallery'+role+'_'+str(i) for i in range(20) for role in ('Closed','Counter')]
        data['theme']=dict(style='original',controls=atlas,sprites={k:'Art/'+k+'.png'for k in keys},
                           pictures=[{'bg':'Art/p'+str(n)+'.png'}for n in range(3)])
        kit.validate(data)
        for field,value in [('position',18),('position',True),('position',20),('groups',[]),
                            ('groups',[dict(key=names[0],indices=[1])]),('groups',[dict(key=names[1],indices=[0])])]:
            broken=copy.deepcopy(data)
            broken['theme']['controls']['pictures'][0]['progress'][0][field]=value
            with self.subTest(field=field,value=value),self.assertRaises(ValueError):kit.validate(broken)
        for spans in ([1,1],[False,0],[0],[-1,0],[65,0]):
            bad=copy.deepcopy(data)
            bad['theme']['controls']['pictures'][0]['progress'][0]['groups'][0]['steps']=spans
            with self.subTest(spans=spans),self.assertRaises(ValueError):kit.validate(bad)
        for field,value in [('flag',True),('regular',None),('value',-10**30),('matching','missing')]:
            bad=copy.deepcopy(data)
            bad['theme']['controls']['pictureMarks'][ids[1]][field]=value
            with self.subTest(field=field,value=value),self.assertRaises(ValueError):kit.validate(bad)
        broken=copy.deepcopy(data)
        del broken['theme']['sprites']['galleryClosed_11']
        with self.assertRaises(ValueError):kit.validate(broken)
        for grants in ({},{'missing':events[ids[0]],ids[1]:events[ids[1]]},
                       {ids[0]:events[ids[0]],ids[1]:dict(matching=names[1])}):
            bad=copy.deepcopy(data)
            bad['theme']['controls']['pictureMarks']=grants
            with self.assertRaises(ValueError):kit.validate(bad)

    def test_insert_plans(self):
        data=copy.deepcopy(self.story)
        old,line=[scene['lines'][0] for scene in data['scenes'][:2]]
        old['bg']='Art/sky.png'
        line['insert']=dict(steps=[dict(milliseconds=1000,layers=[dict(path=old['bg']),dict(path='Art/'+label+'.png')])
                                   for label in ('rain','stars')])
        timing=dict(numbered=1,tp=True,prefix=1,previousID=old['id'])
        data['theme']=dict(style='original',insertPlans={line['id']:timing})
        kit.validate(data)
        for update in [dict(tp=False),dict(tp=1),dict(prefix=2),dict(numbered=-1),
                       dict(previousID=line['id']),dict(previousID='lost'),dict(prefix=None)]:
            invalid=copy.deepcopy(data)
            invalid['theme']['insertPlans'][line['id']].update(update)
            with self.subTest(update=update),self.assertRaises(ValueError):kit.validate(invalid)
        line['insert']['steps'][1]['layers'][0]['path']='Art/cloud.png'
        with self.assertRaises(ValueError):kit.validate(data)

    def test_optional_media(self):
        t=self.story
        piece=dict(path='Art/coat.png',name='coat')
        t['theme']=dict(style='original',cast=[dict(name='M',poses=[piece],faces=[])],
            intro=dict(path='Movie/intro.mp4',cues=[dict(start=1,end=2,text='At the lighthouse')]),
            cover=dict(top=.53,left=.03,width=.55,caption=.46))
        row=t['scenes'][0]['lines'][0]
        row['layers']=[dict(path='Art/rain.png',tests=[dict(flag=21,op='!=',value=0)])]
        row['insert']=dict(steps=[dict(milliseconds=70,layers=[dict(path='Art/blink.png')])])
        _,refs,*_=kit.validate(t)
        self.assertEqual(refs,{'Art/coat.png','Movie/intro.mp4','Art/rain.png','Art/blink.png'})
        for name in ['Movie/../a.mp4','Movie/intro.mov','Movie/a.mp4/a.mp4','Movie/.mp4','Movie/one.mp4\\x']:
            with self.assertRaises(ValueError):kit.media(name)
        row['insert']['steps'][0]['milliseconds']=0
        with self.assertRaises(ValueError):kit.validate(t)
        row.pop('insert')
        t['theme']['intro']['cues'].append(dict(start=1.5,end=2.5,text='Overlapping'))
        with self.assertRaises(ValueError):kit.validate(t)
        t['theme'].pop('intro')
        row['layers'][0]['tests'][0]['op']='bad'
        with self.assertRaises(ValueError):kit.validate(t)

    def test_replay_segments(self):
        t=copy.deepcopy(self.story)
        cue=dict(id='short',group='Clock',number=1,chapters=[s['id'] for s in t['scenes'][:2]],flags={'2':0})
        t['theme']=dict(style='original',recalls=[cue])
        t['toggles']=[dict(flag=212,label='Glass',enabled=True)]
        kit.validate(t)
        for entries in [[cue,cue],[dict(cue,chapters=['bad'])],[dict(cue,chapters=[])],
                        [dict(cue,flags={'212':1})],[dict(cue,id='a/../b')],[dict(cue,flags={'012':1})]]:
            t['theme']['recalls']=entries
            with self.assertRaises(ValueError):kit.validate(t)

    def test_chapter_directory(self):
        data=copy.deepcopy(self.story)
        scene=data['scenes'][0]
        scene['originalPages']=[dict(id='note',position=2,zh='Clock')]
        route=dict(id='catalog-a',title='Pier',detail='',count=2,flags={'9999':0,'-1':1},
                   choices={'12':0},nextScene='tower')
        scene['routes']=[route]
        data['flow']=dict(start=0,entries={'pier':0},code=[
            dict(line='p.1'),dict(stopKey=12,choices=[
                dict(label='Invisible',target=3,tests=[dict(flag=1,op='==',value=1)]),
                dict(label='Visible',target=2)]),dict(line='p.2'),dict(end=True)])
        self.assertEqual(kit.validate(data)[0]['lines'],4)
        for bad in [dict(choices={'12':1}),dict(choices={'999':0}),dict(choices={}),
                    dict(flags={'9992':1}),dict(flags={'-0':1}),dict(count=1),dict(nextScene='lost')]:
            scene['routes']=[dict(route,**bad)]
            with self.assertRaises(ValueError):kit.validate(data)
        scene['routes']=[route,route]
        with self.assertRaises(ValueError):kit.validate(data)
        scene['routes']=[route]
        for bad in [dict(id='p.1'),dict(position=0),dict(zh=''),dict(target=2)]:
            scene['originalPages']=[{**dict(id='extra',position=1,zh='Extra'),**bad}]
            with self.assertRaises(ValueError):kit.validate(data)

    def test_gallery_sequences(self):
        t=copy.deepcopy(self.story)
        detail=dict(layers=[dict(path='Art/hand.png',tests=[dict(flag=31,op='==',value=1)])],dim=True)
        picture=dict(bg='Art/clock.png',details=[detail])
        t['theme']=dict(style='original',pictures=[picture])
        self.assertEqual(kit.validate(t)[1],{'Art/clock.png','Art/hand.png'})
        for bad in [[],[detail]*65,[{}],[dict(detail,dim=3)],[dict(detail,layers=[])],
                    [dict(detail,layers=[None])],[dict(detail,layers=[dict(path='Art/../bad.png')])]]:
            picture['details']=bad
            with self.assertRaises(ValueError):kit.validate(t)

    def test_original_previews(self):
        t=copy.deepcopy(self.story)
        t['theme']=dict(style='original',pictures=[dict(bg='Art/harbor.png')],backdrops=['Art/sky.png'],
            pictureIndex={'Art/harbor.png':'Art/cover.png'},backdropIndex={'Art/sky.png':'Art/thumb.png'},
            cast=[dict(name='Test',poses=[dict(name='A',path='Art/pose.png')],
                  faces=[dict(name='B',path='Art/face.png',preview='Art/tiny.png')])])
        _,refs,*_=kit.validate(t)
        self.assertEqual(len(refs),7)
        for index,key in [('pictureIndex','Art/bad.png'), ('backdropIndex','Art/bad.png')]:
            bad=copy.deepcopy(t)
            bad['theme'][index][key]='Art/thumb.png'
            with self.assertRaises(ValueError):kit.validate(bad)
        t['theme']['cast'][0]['faces'][0]['preview']='Art/../x.png'
        with self.assertRaises(ValueError):kit.validate(t)
    def test_source_art(self):
        t=copy.deepcopy(self.story)
        card=dict(title='Original',group='Earlier',width=201,height=113,path='Art/card.png')
        t['theme']=dict(style='original',sourceLayers=['Art/layer.png'],archiveCards=[card],
            sourceLayerIndex={'Art/layer.png':'Art/tiny.png'},sourceLayerOriginals={'Art/layer.png':'Art/sRGB.png'},
            cast=[dict(name='Cast',poses=[dict(name='Day',path='Art/day.png')],
                       faces=[dict(name='Rain',path='Art/face.png',posePreviews={'0':'Art/drop.png'})])])
        _,refs,*_=kit.validate(t)
        self.assertEqual(refs,{'Art/'+k+'.png' for k in ['day','face','drop','layer','card','tiny','sRGB']})
        for entry in [dict(card,width=False),dict(card,height=0),dict(card,width=8192,height=8192),
                      dict(card,path='Art/../bad.png'),dict(card,title=''),dict(card,group='')]:
            with self.assertRaises(ValueError):kit.validate(dict(t,theme=dict(t['theme'],archiveCards=[entry])))
        for key,value in [('archiveCards',[card,card]),('sourceLayerIndex',{'Art/other.png':'Art/tiny.png'}),
                          ('sourceLayerOriginals',{'Art/layer.png':'Art/layer.png'})]:
            with self.assertRaises(ValueError):kit.validate(dict(t,theme={**t['theme'],key:value}))
        for preview in [{'1':'Art/a.png'},{'00':'Art/a.png'},{'0':'Art/../x.png'}, None]:
            t['theme']['cast'][0]['faces'][0]['posePreviews']=preview
            with self.assertRaises(ValueError):kit.validate(t)
    def test_catalogue(self):
        t=self.story
        t['theme']=dict(style='original',standingShift=0.1875,centreFront=False,
                        pictures=[dict(bg='Art/pier.png',layers=[dict(path='Art/day.png')])])
        _,refs,*_=kit.validate(t)
        self.assertEqual(refs,{'Art/day.png','Art/pier.png'})
        for key,value in [('standingShift',0.7),('centreFront',1),('pictures',[{}]),
                          ('pictures',[{'bg':'Art/../outside.png'}])]:
            bad=copy.deepcopy(t)
            bad['theme'][key]=value
            with self.assertRaises(ValueError):kit.validate(bad)
    def test_canvas(self):
        a=copy.deepcopy(self.story)
        for dims in ((960,540),(640,480),(1280,720),(1920,1080),(3840,2160)):
            a['canvas']=dict(zip(['width','height'],dims))
            kit.validate(a)
        for dims in ((0,480),(True,512),(12000,1080),(6000,6000),(1080.0,1440)):
            a['canvas']=dict(zip(['width','height'],dims))
            with self.assertRaises(ValueError): kit.validate(a)
    def test_locale(self):
        p=kit.patch(EXAMPLE/'Polish',self.story['id'],self.root)
        kit.build(self.out,p,self.story['id'],'patch')
        self.assertEqual(kit.verify(self.out)['mode'],'patch')
        with self.assertRaises(ValueError):kit.patch(EXAMPLE/'Polish','org.example.wrong',self.root)
        with self.assertRaises(ValueError):kit.locale({'lines':{'bogus':{'text':'unknown'}}},{'good'})
    def test_data_integrity(self):
        data=kit.enc(self.story)
        kit.build(self.out,{'story.json':data},self.story['id'])
        raw=self.out.read_bytes()
        for bad in (raw[:-1],raw+b'!',raw[:-1]+b'X',b'0'+raw[1:]):
            self.out.write_bytes(bad)
            with self.assertRaises(ValueError):kit.verify(self.out)
    def test_paths(self):
        for name in ('/Art/file.png','Art/../private.png','Art/.dir/file.png','Voice/zh/name.aac',
                     'Art/file.exe','Art/file.png:alt','Art/name\\file.png','Art/./file.png'):
            with self.assertRaises(ValueError):kit.media(name)
        with self.assertRaises(ValueError):
            kit.build(self.out,{'Art/test.png':b'a','Art/TEST.png':b'b'},self.story['id'],'patch')
    def test_structure(self):
        s=self.story
        new=copy.deepcopy(s)
        new['scenes'][0]['choices'][0]['target']='missing'
        with self.assertRaises(ValueError):kit.validate(new)
        new=copy.deepcopy(s)
        new['scenes'][1]['lines'][0]['id']='p.1'
        with self.assertRaises(ValueError):kit.validate(new)
        with self.assertRaises(ValueError):kit.dec(b'{"k":1,"k":2}')
    def test_control_flow(self):
        s=self.story
        s['flow']={'start':0,'entries':{'pier':0},'code':[{'line':'p.1'},{'set':2,'value':0},
            {'target':3,'tests':[{'flag':2,'op':'==','value':0}]},{'line':'p.2'},{'end':True}]}
        kit.validate(s)
        s['flow']['code'][2]['target']=5
        with self.assertRaises(ValueError):kit.validate(s)
if __name__=='__main__':unittest.main()
