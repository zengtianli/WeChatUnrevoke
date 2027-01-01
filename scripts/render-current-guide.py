#!/usr/bin/env python3
"""Render current production SwiftUI views with explicit fictional status fixtures.

This is an offscreen visual guide, never a patch/restore demonstration or benchmark.
The real ContentView uses its model injection seam with automatic startup disabled.
A disposable bundle's doctor-only fixture supplies states; no real WeChat is read.
"""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import argparse, datetime, hashlib, json, os, plistlib, shutil, subprocess, sys, uuid

sys.path.insert(0, str(Path(__file__).resolve().parent / 'accept'))
from _common import run as common_run, xcode_env

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / 'build/current-guide'
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--snapshots-only', action='store_true', help='Render current views for comparison without replacing an existing video')
parser.add_argument('--out', type=Path, default=ROOT / 'docs/demo')
options = parser.parse_args()
OUT = options.out.resolve()
if options.snapshots_only and OUT == ROOT / 'docs/demo':
    parser.error('--snapshots-only requires a separate --out directory')
WORK.mkdir(parents=True, exist_ok=True)
OUT.mkdir(parents=True, exist_ok=True)
ENV = xcode_env()
VERSION = plistlib.loads((ROOT / 'Info.plist').read_bytes())['CFBundleShortVersionString']
SOURCE_HASHES = {p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in (ROOT/'Sources').glob('*.swift')}
# Every production file: a hand-kept list breaks whenever a view starts using another one. UnrevokeApp.swift also
# holds types the views use (menu bar, notification names), so it goes in as a copy without its @main.
APP_ENTRY = WORK / 'entry/UnrevokeApp.swift'
APP_ENTRY.parent.mkdir(exist_ok=True)
_entry = (ROOT/'Sources/UnrevokeApp.swift').read_text()
if _entry.count('\n@main\n') != 1:
    raise SystemExit('UnrevokeApp.swift must carry exactly one @main line')
APP_ENTRY.write_text(_entry.replace('\n@main\n', '\n'))
PRODUCT_SOURCES = sorted([p for p in (ROOT/'Sources').glob('*.swift') if p.name != APP_ENTRY.name] + [APP_ENTRY],
                         key=lambda p: p.name)
CATALOG = ROOT / 'Localizable.xcstrings'
CATALOG_HASH = hashlib.sha256(CATALOG.read_bytes()).hexdigest()
SOURCE_COMMIT = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()

def run(*args, **kwargs):
    try:
        result = common_run([str(x) for x in args], env=kwargs.pop('env', ENV), **kwargs)
    except subprocess.CalledProcessError as error:
        print(error.stdout or str(error), file=sys.stderr, flush=True)
        raise
    if result.strip():
        print(result.strip())

(WORK / 'Capture.swift').write_text(r'''
import AppKit
import SwiftUI
@main struct Capture {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.applicationIconImage = NSImage(contentsOfFile: CommandLine.arguments[2])
    app.applicationIconImage.setName(NSImage.applicationIconName)
    app.appearance = NSAppearance(named: .aqua)
    Task { @MainActor in
      do {
        let bundleID = Bundle.main.bundleIdentifier!
        precondition(bundleID.hasPrefix("io.github.zengtianli.unrevoke.offscreen-guide."))
        precondition(L.btn_protect == "开启防撤回", "The Chinese guide requires the production Chinese string catalog")
        precondition(Engine.weChatPath == ProcessInfo.processInfo.environment["UNREVOKE_GUIDE_TARGET"])
        defer { UserDefaults.standard.removePersistentDomain(forName: bundleID) }
        let model = AppModel(confirmAction: { _, _, _ in false })
        model.autoRepatch = false
        defer { model.stop() }
        await model.refresh()
        guard model.status != nil, model.errorMessage == nil else {
          throw NSError(domain: "Guide", code: 1, userInfo: [NSLocalizedDescriptionKey: model.errorMessage ?? "Missing fixture state"])
        }
        let view = NSHostingView(rootView: ContentView(model: model, automaticallyStart: false)
          .transaction { $0.animation = nil; $0.disablesAnimations = true }
          .environment(\.colorScheme, .light).background(Color(nsColor: .windowBackgroundColor)))
        view.frame = NSRect(x: 0, y: 0, width: 620, height: 640)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        precondition(!window.isVisible && !window.isKeyWindow)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
      } catch {
        fputs("Guide render failed: \(error)\n", stderr)
        exit(1)
      }
      exit(0)
    }
    app.run()
  }
}
''')
APP = WORK / 'Guide.app'
(APP / 'Contents/MacOS').mkdir(parents=True, exist_ok=True)
(APP / 'Contents/Resources').mkdir(parents=True, exist_ok=True)
(APP / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':f'io.github.zengtianli.unrevoke.offscreen-guide.{uuid.uuid4().hex}','CFBundleExecutable':'Guide','CFBundlePackageType':'APPL','CFBundleShortVersionString':VERSION,'CFBundleDevelopmentRegion':'en','CFBundleLocalizations':['en','zh-Hans'],'LSUIElement':True}))
run('xcrun', 'xcstringstool', 'compile', CATALOG, '--output-directory', APP/'Contents/Resources')
target = WORK / 'WeChat-fixture.app'
target.mkdir(exist_ok=True)
engine = APP / 'Contents/Resources/wechattweak'
engine.write_text('''#!/bin/sh
set -eu
[ "$1" = "doctor" ] && [ "$2" = "-a" ] && [ "$3" = "$UNREVOKE_GUIDE_TARGET" ] || exit 91
cat "$UNREVOKE_GUIDE_FIXTURE"
''')
engine.chmod(0o755)
lane_module = Path(os.environ.get('SIM_LANE_MODULE', Path.home()/'Dev/tools/dev/lib/tools/macapp/ios/sim_lane.py'))
# Fixture or caption edits need no new build: reuse the binary while its sources are byte-identical.
stamp = WORK/'guide-build.json'
wanted = {'sources': {p.name: SOURCE_HASHES[p.name] for p in PRODUCT_SOURCES},
          'capture': hashlib.sha256((WORK/'Capture.swift').read_bytes()).hexdigest()}
binary = APP/'Contents/MacOS/Guide'
def cached():
    if not (stamp.is_file() and binary.is_file()): return False
    saved = json.loads(stamp.read_text())
    return saved == {**wanted, 'binary': hashlib.sha256(binary.read_bytes()).hexdigest()}
if lane_module.is_file():
    sys.path.insert(0, str(lane_module.parent))
    import sim_lane
if cached():
    pass
elif lane_module.is_file():
    project = WORK/'GuideProject'
    (project/'Sources').mkdir(parents=True, exist_ok=True)
    shutil.rmtree(project/'Sources')
    (project/'Sources').mkdir()
    for path in PRODUCT_SOURCES:
        shutil.copyfile(path, project/'Sources'/path.name)
    shutil.copyfile(WORK/'Capture.swift', project/'Sources/Capture.swift')
    shutil.copyfile(APP/'Contents/Info.plist', project/'Info.plist')
    spec = {'name':'Guide', 'targets':{'Guide':{'type':'application','platform':'macOS',
        'deploymentTarget':'13.0','sources':['Sources'],'info':{'path':'Info.plist'},
        'settings':{'base':{'PRODUCT_BUNDLE_IDENTIFIER':plistlib.loads((project/'Info.plist').read_bytes())['CFBundleIdentifier'],
                            'SWIFT_VERSION':'5.0'}}}}}
    (project/'project.yml').write_text(json.dumps(spec))
    try:
        built = sim_lane.build(project, 'Guide', 'mac', 'Release')
    except sim_lane.Busy as error:
        print(error, file=sys.stderr)
        sys.exit(75)
    (WORK/'sdk-build.json').write_text(json.dumps(built,ensure_ascii=False,indent=2)+'\n')
    shutil.copyfile(Path(built['app_path'])/'Contents/MacOS/Guide', APP/'Contents/MacOS/Guide')
    (APP/'Contents/MacOS/Guide').chmod(0o755)
else:
    run('xcrun','swiftc','-parse-as-library',*PRODUCT_SOURCES,WORK/'Capture.swift','-o',APP/'Contents/MacOS/Guide')
stamp.write_text(json.dumps({**wanted, 'binary': hashlib.sha256(binary.read_bytes()).hexdigest()}))
if not options.snapshots_only and not ((WORK/'caption').is_file() and (WORK/'caption').stat().st_mtime > (ROOT/'scripts/demo-caption.swift').stat().st_mtime):
    if lane_module.is_file():
        try:
            with sim_lane.BuildSlot('unrevoke guide captions', wait=0):
                run('xcrun','swiftc',ROOT/'scripts/demo-caption.swift','-o',WORK/'caption')
        except sim_lane.Busy as error:
            print(error, file=sys.stderr)
            sys.exit(75)
    else:
        run('xcrun','swiftc',ROOT/'scripts/demo-caption.swift','-o',WORK/'caption')
scenes = [
    ('unprotected','01 · 检查当前状态','未打补丁时，主按钮显示「开启防撤回」','虚构状态 · 仅展示当前界面，不执行写入'),
    ('protected','02 · 两项结果分别说明','防撤回与拦截更新均生效时，可重新检查或还原','虚构状态 · 未操作真实微信或消息'),
    ('antiRevokeOnly','03 · 防撤回已经生效','App Store 版没有可拦截的内置更新器','虚构状态 · 两项功能独立，不必重复打补丁'),
]
segments=[]; cues=['WEBVTT\n']; encoders=ThreadPoolExecutor(max_workers=3); encodings=[]
def encode(image, overlay, segment):
    run('ffmpeg','-v','error','-loop','1','-i',image,'-loop','1','-i',overlay,'-filter_complex_threads','1','-filter_complex','[0:v]scale=620:640,pad=720:840:50:65:color=0xf6f8f3,setsar=1[body];[body][1:v]overlay=0:0:shortest=1[v]','-map','[v]','-t','7','-r','24','-an','-c:v','libx264','-threads',str(max(1, (os.cpu_count() or 1)//3)),'-preset','fast','-crf','20','-pix_fmt','yuv420p','-movflags','+faststart','-y',segment)
for i,(state,title,line1,line2) in enumerate(scenes):
    fixture={'overall':state,'build':'示例版本','app_path':str(target),'config_known':True,'config_targets':['revoke','update'],'running':False,'writable':True,'install_channel':'appStore' if state=='antiRevokeOnly' else 'direct','host_arch':'arm64','arch_supported':True,'signature':'valid','sip':'enabled','entitlements_ok':True,'entitlement_key_count':15,'anti_revoke_keeptip':'pristine' if state=='unprotected' else 'patched','update_block':'notApplicable' if state=='antiRevokeOnly' else ('pristine' if state=='unprotected' else 'patched'),'update_source':'App Store' if state=='antiRevokeOnly' else 'config'}
    spec=WORK/f'{state}.json';spec.write_text(json.dumps(fixture,ensure_ascii=False))
    image=OUT/f'current-{state}.png'
    run(APP/'Contents/MacOS/Guide',image,ROOT/'icon/AppIcon.png','-AppleLanguages','(zh-Hans)','-AppleLocale','zh_CN','-weChatPath',target,'-secondWeChatPath',str(target)+'.second/WeChat2.app','-everProtected','NO',env={**ENV,'UNREVOKE_GUIDE_FIXTURE':str(spec),'UNREVOKE_GUIDE_TARGET':str(target)})
    if options.snapshots_only:
        continue
    caption=WORK/f'{state}-caption.json';caption.write_text(json.dumps({'title':title,'line1':line1,'line2':line2},ensure_ascii=False))
    overlay=WORK/f'{state}-overlay.png';run(WORK/'caption',caption,overlay)
    segment=WORK/f'{state}.mp4'
    encodings.append(encoders.submit(encode, image, overlay, segment))
    segments.append(segment)
    cues.append(f'00:00:{i*7:02}.000 --> 00:00:{(i+1)*7:02}.000\n{line1}\n{line2}\n')
if options.snapshots_only:
    encoders.shutdown(wait=True)
    sources={p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in (ROOT/'Sources').glob('*.swift')}
    assert sources == SOURCE_HASHES, 'Sources changed during rendering'
    assert plistlib.loads((ROOT/'Info.plist').read_bytes())['CFBundleShortVersionString'] == VERSION, 'Version changed during rendering'
    (OUT/'snapshots.json').write_text(json.dumps({'version':VERSION,'source_sha256':sources,
        'files':{p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in OUT.glob('current-*.png')}},ensure_ascii=False,indent=2)+'\n')
    print('Current UI comparison snapshots rendered:',OUT)
    sys.exit(0)
try:
    for encoding in encodings:
        encoding.result()
finally:
    encoders.shutdown(wait=True, cancel_futures=True)
concat=WORK/'concat.txt';concat.write_text(''.join(f"file '{p}'\n" for p in segments))
run('ffmpeg','-v','error','-f','concat','-safe','0','-i',concat,'-c','copy','-movflags','+faststart','-y',OUT/'current-guide.mp4')
(OUT/'current-guide.vtt').write_text('\n'.join(cues))
sources={p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in (ROOT/'Sources').glob('*.swift')}
assert sources == SOURCE_HASHES, 'Sources changed during rendering; rerun with stable inputs'
assert plistlib.loads((ROOT/'Info.plist').read_bytes())['CFBundleShortVersionString'] == VERSION, 'Version changed during rendering'
files={p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in OUT.glob('current-*') if p.suffix in ('.png','.mp4','.vtt')}
assert hashlib.sha256(CATALOG.read_bytes()).hexdigest() == CATALOG_HASH, 'String catalog changed during rendering'
record = {'version': VERSION, 'recorded_at': datetime.datetime.now().astimezone().isoformat(timespec='seconds'),
          'source_commit': SOURCE_COMMIT, 'recording_scope': 'working_tree',
          'method': 'Current production ContentView and Chinese string catalog rendered offscreen with three fictional doctor states. The fixture allows only a read of its own state.',
          'source_sha256': sources, 'catalog_sha256': CATALOG_HASH, 'duration_seconds': 21, 'files': files}
(OUT/'current-guide.json').write_text(json.dumps(record,ensure_ascii=False,indent=2)+'\n')
print('Current UI guide rendered:',OUT/'current-guide.mp4')
