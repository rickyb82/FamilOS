from pathlib import Path
import argparse, hashlib, json, plistlib

parser = argparse.ArgumentParser()
parser.add_argument('--fixture', type=Path, help='Private captured transfer resource; omitted from source')
args = parser.parse_args()

root = Path(__file__).resolve().parent
objects = {}
def ident(s): return hashlib.sha1(s.encode()).hexdigest()[:24].upper()
def obj(name, body):
    key = ident(name); objects[key] = body; return key
def arr(v): return '(' + ','.join(v) + ',)'
def quote(s): return json.dumps(s)

source_refs, source_builds = [], []
for path in sorted(root.glob('*.swift')):
    source = obj('source-'+path.name, f'isa=PBXFileReference; lastKnownFileType=sourcecode.swift; path={quote(path.name)}; sourceTree="<group>";')
    source_refs.append(source)
    source_builds.append(obj('build-'+path.name, f'isa=PBXBuildFile; fileRef={source};'))
resource_refs, resource_builds = [], []
for path in sorted([*root.glob('*.png'), *root.glob('*.xcassets')]):
    ref = obj('image-'+path.name, f'isa=PBXFileReference; lastKnownFileType={'folder.assetcatalog' if path.suffix == '.xcassets' else 'image.png'}; path={quote(path.name)}; sourceTree="<group>";')
    resource_refs.append(ref)
    resource_builds.append(obj('image-build-'+path.name, f'isa=PBXBuildFile; fileRef={ref};'))
if args.fixture:
    fixture = args.fixture.resolve(strict=True)
    assert fixture.name == 'RecordedCoverTransfer.json'
    ref = obj('fixture', f'isa=PBXFileReference; lastKnownFileType=text.json; name=RecordedCoverTransfer.json; path={quote(str(fixture))}; sourceTree="<absolute>";')
    resource_refs.append(ref)
    resource_builds.append(obj('fixture-build', f'isa=PBXBuildFile; fileRef={ref};'))
product = obj('product', 'isa=PBXFileReference; explicitFileType=wrapper.application; path=CoverProbe.app; sourceTree=BUILT_PRODUCTS_DIR;')
products = obj('products', f'isa=PBXGroup; children={arr([product])}; name=Products; sourceTree="<group>";')
main = obj('main', f'isa=PBXGroup; children={arr(source_refs+resource_refs+[products])}; sourceTree="<group>";')
sources = obj('sources', f'isa=PBXSourcesBuildPhase; buildActionMask=2147483647; files={arr(source_builds)}; runOnlyForDeploymentPostprocessing=0;')
frameworks = obj('frameworks', 'isa=PBXFrameworksBuildPhase; buildActionMask=2147483647; files=(); runOnlyForDeploymentPostprocessing=0;')
resources = obj('resources', f'isa=PBXResourcesBuildPhase; buildActionMask=2147483647; files={arr(resource_builds) if resource_builds else "()"}; runOnlyForDeploymentPostprocessing=0;')
def configs(prefix, settings):
    ids = []
    for mode in ['Debug', 'Release']:
        merged = {**settings, 'SWIFT_OPTIMIZATION_LEVEL': '-Onone' if mode == 'Debug' else '-O'}
        ids.append(obj(prefix+mode, 'isa=XCBuildConfiguration; buildSettings={' + ''.join(quote(k)+'='+quote(v)+';' for k,v in merged.items()) + '}; name='+mode+';'))
    return obj(prefix+'List', f'isa=XCConfigurationList; buildConfigurations={arr(ids)}; defaultConfigurationIsVisible=0; defaultConfigurationName=Release;')
proj_conf = configs('project', {'SDKROOT':'iphoneos','IPHONEOS_DEPLOYMENT_TARGET':'17.0','SWIFT_VERSION':'5.0','CLANG_ENABLE_MODULES':'YES','TARGETED_DEVICE_FAMILY':'1','SWIFT_STRICT_CONCURRENCY':'minimal'})
app_conf = configs('app', {'ASSETCATALOG_COMPILER_APPICON_NAME':'AppIcon','PRODUCT_NAME':'$(TARGET_NAME)','PRODUCT_BUNDLE_IDENTIFIER':'com.familos.coverprobe','INFOPLIST_FILE':'Info.plist','GENERATE_INFOPLIST_FILE':'NO','CODE_SIGN_STYLE':'Automatic','CODE_SIGN_ENTITLEMENTS':'CoverProbe.entitlements','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks'})
target = obj('target', f'isa=PBXNativeTarget; buildConfigurationList={app_conf}; buildPhases={arr([sources,frameworks,resources])}; buildRules=(); dependencies=(); name=CoverProbe; productName=CoverProbe; productReference={product}; productType="com.apple.product-type.application";')
project = obj('project', f'isa=PBXProject; attributes={{LastUpgradeCheck=2710; TargetAttributes={{{target}={{CreatedOnToolsVersion=27.1; SystemCapabilities={{com.apple.NearFieldCommunicationTagReading={{enabled=1;}};}};}};}};}}; buildConfigurationList={proj_conf}; compatibilityVersion="Xcode 14.0"; developmentRegion=it; knownRegions=(it,en,Base); mainGroup={main}; productRefGroup={products}; projectDirPath=""; projectRoot=""; targets={arr([target])};')
proj = root/'CoverProbe.xcodeproj'; proj.mkdir(exist_ok=True)
(proj/'project.pbxproj').write_text('// !$*UTF8*$!\n{archiveVersion=1; classes={}; objectVersion=56; objects={\n'+''.join(k+'={'+v+'};\n' for k,v in objects.items())+'}; rootObject='+project+';}\n')
schemes = proj/'xcshareddata/xcschemes'; schemes.mkdir(parents=True, exist_ok=True)
(schemes/'CoverProbe.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?><Scheme LastUpgradeVersion="2710" version="1.3"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="CoverProbe.app" BlueprintName="CoverProbe" ReferencedContainer="container:CoverProbe.xcodeproj"/></BuildActionEntry></BuildActionEntries></BuildAction><LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB"><BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="CoverProbe.app" BlueprintName="CoverProbe" ReferencedContainer="container:CoverProbe.xcodeproj"/></BuildableProductRunnable></LaunchAction><AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/></Scheme>''')
info = {'CFBundleDisplayName':'Cover Studio','CFBundleName':'CoverProbe','CFBundleIdentifier':'$(PRODUCT_BUNDLE_IDENTIFIER)','CFBundleExecutable':'$(EXECUTABLE_NAME)','CFBundlePackageType':'APPL','CFBundleShortVersionString':'2.0','CFBundleVersion':'11','NSCameraUsageDescription':'Inquadra il QR di FamilOS per associare la tua galleria personale.', 'CFBundleURLTypes':[{'CFBundleURLName':'com.familos.coverstudio','CFBundleURLSchemes':['familos-cover']}], 'LSRequiresIPhoneOS':True,'UIApplicationSceneManifest':{'UIApplicationSupportsMultipleScenes':False},'UILaunchScreen':{},'UISupportedInterfaceOrientations':['UIInterfaceOrientationPortrait'],'NFCReaderUsageDescription':'Legge la tua cover e-ink e invia le immagini che scegli per aggiornare il display e verificare le risposte NFC.','com.apple.developer.nfc.readersession.iso7816.select-identifiers':['D2760000850101'],'com.apple.developer.nfc.readersession.felica.systemcodes':['12FC']}
with (root/'Info.plist').open('wb') as f: plistlib.dump(info,f)
with (root/'CoverProbe.entitlements').open('wb') as f: plistlib.dump({'com.apple.developer.nfc.readersession.formats':['TAG']},f)
print('Progetto CoverProbe generato')
