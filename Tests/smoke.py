"""Install on two Apple simulators using only the built-in sample."""
import sys, json, subprocess, pathlib, plistlib, time
def x(*args,timeout=210):
    return subprocess.check_output(['xcrun','simctl',*map(str,args)],timeout=timeout,text=True)
app=pathlib.Path(sys.argv[1]).resolve()
# Exercise standalone icon files in our simulator build without any project art.
info=plistlib.loads((app/'Info.plist').read_bytes())
bundle=info['CFBundleIdentifier']
source=pathlib.Path('Assets.xcassets/Regalia.appiconset/Icon.png')
if source.is_file() and app.name=='Fairies.app':
    icons={'Lens60x60@2x':120,'Lens60x60@3x':180,'Lens76x76':76,
           'Lens76x76@2x':152,'Lens83.5x83.5@2x':167,'Lens40x40@2x':80,
           'Lens40x40@3x':120,'Lens29x29@2x':58,'Lens29x29@3x':87}
    for key,px in icons.items():
        subprocess.run(['sips','-z',str(px),str(px),str(source),'--out',str(app/(key+'.png'))],check=True,stdout=subprocess.DEVNULL)
    for suffix,names in [('', ['Lens60x60','Lens40x40','Lens29x29']),
                         ('~ipad',['Lens76x76','Lens83.5x83.5','Lens40x40','Lens29x29'])]:
        info['CFBundleIcons'+suffix]={'CFBundlePrimaryIcon':{'CFBundleIconFiles':names}}
    info['CFBundleIconFiles']=['Lens60x60','Lens76x76','Lens83.5x83.5','Lens40x40','Lens29x29']
    (app/'Info.plist').write_bytes(plistlib.dumps(info,fmt=plistlib.FMT_BINARY))
    (app/'Assets.car').unlink(missing_ok=True)
    print('Testing file-based icon variant',flush=True)
available=json.loads(x('list','devices','available','-j'))['devices']
screens=pathlib.Path('Screens')
screens.mkdir(exist_ok=True)
product=sys.argv[2]
assert product in ('iPhone','iPad')
for product in (product,):
    options=[d for sdk,devices in available.items() if '.iOS-' in sdk for d in devices if d['name'].startswith(product)]
    if not options:
        print(list(available));raise SystemExit('No '+product+' simulator')
    names=['iPhone 17 Pro'] if product=='iPhone' else ['iPad Pro 11-inch (M4)','iPad Pro 11-inch (M5)']
    target=next((name for name in names if any(d['name']==name for d in options)),None)
    if not target: raise SystemExit('Unavailable simulator: '+str(names))
    candidates=[(sdk,d) for sdk,devices in available.items() if '.iOS-' in sdk for d in devices if d['name']==target]
    sdk,picked=max(candidates,key=lambda p:tuple(int(n) for n in p[0].split('.iOS-')[1].split('-')))
    print('Runtime',sdk,flush=True)
    print('Testing',picked['name'],flush=True)
    dev=picked['udid']
    print('Booting single simulator',flush=True)
    x('bootstatus',dev,'-b',timeout=600)
    print('Ready to install',flush=True)
    try:
        x('install',dev,app)
        # Scoped to the throwaway simulator and this test app. The device
        # binary still requests add-only access on the first deliberate save.
        x('privacy',dev,'grant','photos-add',bundle)
        for mode,arguments in [('Library',[]),('Reader',['-UITestDemo']),
                               ('ClassicHome',['-ClassicDemo']),
                               ('ClassicReading',['-ClassicDemo','-UITestDemo']),
                               ('ClassicSlots',['-ClassicDemo','-ClassicSlots']),
                               ('RenderProof',['-ClassicDemo','-RenderProof','-UITestDemo',
                                              '-RendererCadence','high','-RendererResolution','p1080',
                                              '-RendererFrameCounter','YES','-RendererMetalFX','YES'])]:
            try:
                result=x('launch','--terminate-running-process',dev,bundle,*arguments,timeout=300)
            except (subprocess.TimeoutExpired,subprocess.CalledProcessError):
                print('Cold launch unavailable, restarting this simulator', flush=True)
                subprocess.run(['xcrun','simctl','shutdown',dev],timeout=140)
                x('bootstatus',dev,'-b',timeout=480)
                result=x('launch','--terminate-running-process',dev,bundle,*arguments,timeout=240)
            pid=result.strip().split(':')[-1].strip()
            print(mode,pid,flush=True)
            assert pid.isdigit()
            time.sleep(5)
            if mode=='RenderProof':
                docs=pathlib.Path(x('get_app_container',dev,bundle,'data').strip())/'Documents'
                proof=docs/'render-proof.json'
                for _ in range(25):
                    if proof.is_file() and (docs/'orientation-proof.json').is_file():break
                    time.sleep(1)
                data=json.loads(proof.read_text())
                assert data['export']=='1280x720 PNG' and data['source-pixel-probes']=='5'
                orientation=json.loads((docs/'orientation-proof.json').read_bytes())
                assert orientation['bottomDeferred'] is True,orientation
                assert orientation['landscape'] and orientation['content'][0]>orientation['content'][1],orientation
                if product=='iPad':
                    assert orientation['locked'],orientation
                    assert sorted(orientation['content'])==sorted(orientation['container']),orientation
                data['geometry']=orientation
                assert data['resolution']=='p1080' and data['cadence']=='high'
                assert data['counter']=='true' and data['enable-fx']=='true'
                if data['renderer']=='Metal':
                    assert data['scaled-pixel-probes']=='3' and data['retained-planes']=='1'
                    assert data['color-conversion']=='sRGB-float-sRGB within one level'
                    assert '1.6' in data['EDR-probes']
                    assert all(data['scale-'+k] in ('Metal','MetalFX') for k in ['perceptual','linear','hdr'])
                    display=docs/'display-proof.json'
                    for _ in range(25):
                        if display.is_file(): break
                        time.sleep(1)
                    info=json.loads(display.read_text())
                    assert info['pixels']==[1920,1080],info
                    assert info['options'][1:]==[1,1],info
                    assert info['completed'] is True,info
                    assert info['footprint'] > 0 and 'MiB' in info['metrics'] and 'ANE' not in info['metrics'],info
                    data['drawable']=info
                print('Scene verification',data,flush=True)
                (screens/(product+'-render.json')).write_text(json.dumps(data))
            x('io',dev,'screenshot',screens/(product+'-'+mode+'.png'))
            listing=x('spawn',dev,'launchctl','list')
            matches=[line for line in listing.splitlines() if bundle in line and line.split()[0]==pid]
            if not matches:
                print([line for line in listing.splitlines() if bundle in line])
                raise RuntimeError('The app stopped before its screenshot')
            x('terminate',dev,bundle)
        # Only the synthetic build uses this test hook. It opens the app's public
        # Settings URL in the isolated simulator for a separate OS-rendered screenshot.
        x('launch','--terminate-running-process',dev,bundle,'-ClassicDemo','-VisitSettings')
        time.sleep(26)
        x('io',dev,'screenshot',screens/(product+'-SystemSettings.png'))
        subprocess.run(['xcrun','simctl','terminate',dev,bundle],timeout=45)
        (screens/(product+'.txt')).write_text(picked['name']+'\n')
        if product=='iPhone':
            pathlib.Path('phone-udid').write_text(dev)
        else:
            pathlib.Path('tablet-udid').write_text(dev)
    finally:
        if sys.exc_info()[0] is not None:subprocess.run(['xcrun','simctl','shutdown',dev],timeout=150)

