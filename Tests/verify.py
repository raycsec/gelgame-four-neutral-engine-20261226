import sys
from pathlib import Path
from plistlib import loads
import struct
app=Path(sys.argv[1])
plist=loads((app/'Info.plist').read_bytes())
landscape={'UIInterfaceOrientationLandscapeLeft','UIInterfaceOrientationLandscapeRight'}
assert set(plist['UISupportedInterfaceOrientations'])==landscape
assert set(plist['UISupportedInterfaceOrientations~ipad']) == landscape|{'UIInterfaceOrientationPortrait','UIInterfaceOrientationPortraitUpsideDown'}
assert str(plist['UIRequiresFullScreenIgnoredStartingWithVersion']) == '26'
assert plist['UIRequiresFullScreen'] is True
assert plist['CADisableMinimumFrameDurationOnPhone'] is True
assert plist['LSSupportsGameMode'] is True
assert plist['GCSupportsGameMode'] is True
print('Verified Game Mode opt-in for current releases and iOS 18.')
assert 'PNG' in plist['NSPhotoLibraryAddUsageDescription']
assert 'NSPhotoLibraryUsageDescription' not in plist
assert (app/'default.metallib').stat().st_size > 0
print('Verified precompiled Metal shaders and add-only Photos usage.')
settings=loads((app/'Settings.bundle'/'Root.plist').read_bytes())
items={v['Key']:v for v in settings['PreferenceSpecifiers'] if 'Key' in v}
assert len(items)==sum('Key' in v for v in settings['PreferenceSpecifiers'])
defaults={
    'RendererCadence':'high','RendererResolution':'screen','RendererMetalFX':True,
    'RendererFrameCounter':False,'MetalHUDForceEnabled':False,'RendererPreload':True,'RendererColorMode':'perceptual',
    'RendererHDRDisplay':False,'SpeechLocalMandarin':False,'SpeechPreloadDepth':'2',
    'RendererFreshCapture':False,'RendererNativeThumbnails':False,'RendererSoftware':False,
    'RendererReducedFilter':'auto','RendererFullFilter':'auto'}
assert set(items)==set(defaults)
for key,default in defaults.items():
    option=items[key]
    assert type(option['DefaultValue']) is type(default) and option['DefaultValue']==default
    assert option['Type']==('PSToggleSwitchSpecifier' if type(default) is bool else 'PSMultiValueSpecifier')
for key in ['RendererReducedFilter','RendererFullFilter']:
    assert items[key]['Values']==['auto','linear','nearest'] and items[key]['Titles']==['自动','线性','最近邻']
assert items['SpeechPreloadDepth']['Values']==['1','2','3']
assert items['RendererColorMode']['Values']==['perceptual','linear','hdr']
cadence=items['RendererCadence']
assert '90' in cadence['Titles'][cadence['Values'].index('hz90')]
for key in ['RendererCadence','RendererResolution','RendererColorMode']:
    option=items[key]
    assert len(option['Values'])==len(option['Titles']) and option['DefaultValue'] in option['Values']
print('Verified 15 system Settings options, including compatibility controls and opt-in on-device speech.')
assert set(plist['UIDeviceFamily'])=={1,2}
with (app/plist['CFBundleExecutable']).open('rb') as f:
    assert struct.unpack('<II',f.read(8))==(0xfeedfacf,0x0100000c)
print('Verified ARM64, landscape iPhone, resizable iPadOS 26 window for landscape game host.')
