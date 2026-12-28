"""Exercise the built-in compiler using only PBX metadata and referenced inputs."""
from pathlib import Path
import ctypes
import json
import os
import plistlib
import subprocess
import sys
import tempfile

engine = Path(sys.argv[1]).resolve()
elf_frameworks = sys.platform not in ('cygwin', 'msys') and (
    sys.platform != 'darwin' or os.environ.get('GNUSTEP_SYSROOT') or os.environ.get('GNUSTEP_TOOLCHAIN'))
with tempfile.TemporaryDirectory(prefix='pc-native-pbx-') as temporary:
    root = Path(temporary)
    # Desktop entries go to the test's folders, never the user's.
    os.environ['XDG_DATA_HOME'] = str(root / 'data')
    os.environ['XDG_DATA_DIRS'] = str(root / 'system')
    project = root / 'Fixture.xcodeproj'
    project.mkdir()
    library = root / 'Dependency/Library.xcodeproj'
    library.mkdir(parents=True)
    (root / 'GNUmakefile').write_text('$(error Source GNUmakefile must never be read)\n')
    (root / 'Excluded.m').write_text('#error Non-member source compiled\n')
    (root / 'Message.txt').write_text('original')
    (root / 'Info.plist').write_bytes(plistlib.dumps({
        'CFBundleDocumentTypes': [{'CFBundleTypeName':'Fixture Text', 'LSItemContentTypes':['org.fixture.text'], 'NSDocumentClass':'FixtureDocument'}],
        'UTExportedTypeDeclarations': [{'UTTypeIdentifier':'org.fixture.text', 'UTTypeTagSpecification':{'public.filename-extension':'fixture'}}]}))
    (root / 'Settings.xcconfig').write_text('FIXTURE = 7\nGCC_PREPROCESSOR_DEFINITIONS = FIXTURE=$(FIXTURE)\n'
                                           'CLANG_ENABLE_OBJC_ARC = YES\nOTHER_CFLAGS = -fno-bounds-safety\n')
    (root / 'Main.m').write_text('''#import <Foundation/Foundation.h>
#import <AppKit/NSColor.h>
#import <AppKit/NSGraphics.h>
#import <Carbon/Carbon.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <unicode/ustring.h>
#include <unicode/ucol.h>
#if FIXTURE != 7
#error XCConfig settings were not applied
#endif
#if !__has_feature(objc_arc)
#error Target ARC setting ignored
#endif
extern NSString *Message(void);
extern int DependencyValue(void);
extern int ClientValue(void);
@interface LibraryObject : NSObject
@end
int main(void) { @autoreleasepool {
 NSString *path=[[NSBundle mainBundle] pathForResource:@"Message" ofType:@"txt"];
 NSString *text=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
 if(![text isEqual:Message()] || DependencyValue()!=42 || ClientValue()!=42) return 1;
 NSColor *divider = [[NSColor colorNamed:@"dividerColor"] colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
 if (!divider || divider.redComponent != 0.25 || divider.alphaComponent != 0.5) return 2;
 const UChar sample[] = { 'x', 0 };
 if (u_strlen(sample) != 1) return 3;
 UErrorCode icuError = U_ZERO_ERROR;
 UCollator *collator = ucol_open("en", &icuError);
 if (U_FAILURE(icuError) || !collator) return 4;
 ucol_close(collator);
 if (kVK_ANSI_A == kVK_ANSI_B) return 5;
 if (![[UTType typeWithFilenameExtension:@"png"].identifier isEqual:@"public.png"]) return 6;
#if defined(__linux__)
 NSBundle *libraryBundle = [NSBundle bundleForClass:[LibraryObject class]];
 if (![[libraryBundle.bundlePath lastPathComponent] isEqual:@"Library.framework"] ||
     ![libraryBundle pathForResource:@"LibraryResource" ofType:@"txt"]) return 7;
#endif
 puts(text.UTF8String);
} return 0; }
''')
    for name, value in [('Original', 'original'), ('Added', 'added')]:
        (root / (name + '.m')).write_text('#import <Foundation/Foundation.h>\n#if __has_feature(objc_arc)\n#error Per-file ARC override ignored\n#endif\nNSString *Message(void) { return @"' + value + '"; }\n')
    (library.parent / 'Dependency.c').write_text('int HandleSizeMode = 42;\nint DependencyValue(void) { return HandleSizeMode; }\n')
    (library.parent / 'Library.h').write_text('int DependencyValue(void);\n')
    (library.parent / 'LibraryObject.m').write_text('#import <Foundation/Foundation.h>\n@interface LibraryObject : NSObject\n@end\n@implementation LibraryObject\n@end\n')
    (library.parent / 'LibraryResource.txt').write_text('framework resource\n')
    def config(name):
        return {'isa': 'XCBuildConfiguration', 'name': name, 'baseConfigurationReference': 'SETTINGS', 'buildSettings': {'PRODUCT_NAME': '$(TARGET_NAME)', 'SUPPORTED_PLATFORMS': 'gnustep', 'INFOPLIST_KEY_CFBundleIconFile': 'icon.png', 'INFOPLIST_FILE': 'Info.plist'}}
    objects = {
      'PROJECT': {'isa':'PBXProject','mainGroup':'GROUP','targets':['APP'],'buildConfigurationList':'CONFIGS'},
      'GROUP': {'isa':'PBXGroup','children':['MAIN','ORIGINAL','ADDED','EXCLUDED','RESOURCE','SUBPROJECT','SETTINGS']},
      'APP': {'isa':'PBXNativeTarget','name':'Fixture','productType':'com.apple.product-type.application','productReference':'PRODUCT','buildConfigurationList':'CONFIGS','buildPhases':['SOURCES','RESOURCES','LINK']},
      'PRODUCT': {'isa':'PBXFileReference','path':'Fixture.app','sourceTree':'BUILT_PRODUCTS_DIR'},
      'CONFIGS': {'isa':'XCConfigurationList','buildConfigurations':['DEBUG','RELEASE']},
      'DEBUG': config('Debug'), 'RELEASE': config('Release'),
      'SOURCES': {'isa':'PBXSourcesBuildPhase','files':['MAIN_BUILD','ORIGINAL_BUILD']},
      'RESOURCES': {'isa':'PBXResourcesBuildPhase','files':['RESOURCE_BUILD']},
      'LINK': {'isa':'PBXFrameworksBuildPhase','files':['LIB_BUILD','ICU_BUILD','CARBON_BUILD','UTI_BUILD','ZLIB_BUILD','SECURITY_BUILD','NOTIFICATIONS_BUILD','NETWORK_BUILD','IOKIT_BUILD']},
      'LIB_BUILD': {'isa':'PBXBuildFile','fileRef':'LIB_PROXY'},
      'LIB_PROXY': {'isa':'PBXReferenceProxy','path':'Library.framework','remoteRef':'PROXY','sourceTree':'BUILT_PRODUCTS_DIR'},
      'ICU_BUILD': {'isa':'PBXBuildFile','fileRef':'ICU'},
      'ICU': {'isa':'PBXFileReference','path':'usr/lib/libicucore.tbd','sourceTree':'SDKROOT'},
      'CARBON_BUILD': {'isa':'PBXBuildFile','fileRef':'CARBON'},
      'CARBON': {'isa':'PBXFileReference','path':'System/Library/Frameworks/Carbon.framework','sourceTree':'SDKROOT'},
      'UTI_BUILD': {'isa':'PBXBuildFile','fileRef':'UTI'},
      'UTI': {'isa':'PBXFileReference','path':'System/Library/Frameworks/UniformTypeIdentifiers.framework','sourceTree':'SDKROOT'},
      'ZLIB_BUILD': {'isa':'PBXBuildFile','fileRef':'ZLIB'},
      'ZLIB': {'isa':'PBXFileReference','path':'usr/lib/libz.tbd','sourceTree':'SDKROOT'},
      'SECURITY_BUILD': {'isa':'PBXBuildFile','fileRef':'SECURITY'},
      'SECURITY': {'isa':'PBXFileReference','path':'System/Library/Frameworks/Security.framework','sourceTree':'SDKROOT'},
      'NOTIFICATIONS_BUILD': {'isa':'PBXBuildFile','fileRef':'NOTIFICATIONS'},
      'NOTIFICATIONS': {'isa':'PBXFileReference','path':'System/Library/Frameworks/UserNotifications.framework','sourceTree':'SDKROOT'},
      'NETWORK_BUILD': {'isa':'PBXBuildFile','fileRef':'NETWORK'},
      'NETWORK': {'isa':'PBXFileReference','path':'System/Library/Frameworks/Network.framework','sourceTree':'SDKROOT'},
      'IOKIT_BUILD': {'isa':'PBXBuildFile','fileRef':'IOKIT'},
      'IOKIT': {'isa':'PBXFileReference','path':'System/Library/Frameworks/IOKit.framework','sourceTree':'SDKROOT'},
      'PROXY': {'isa':'PBXContainerItemProxy','containerPortal':'SUBPROJECT','remoteGlobalIDString':'LIB_PRODUCT'},
    }
    for key, name in [('MAIN','Main.m'),('ORIGINAL','Original.m'),('ADDED','Added.m'),('EXCLUDED','Excluded.m'),('RESOURCE','Message.txt'),('SETTINGS','Settings.xcconfig'),('SUBPROJECT','Dependency/Library.xcodeproj')]:
        objects[key] = {'isa':'PBXFileReference','path':name,'sourceTree':'<group>'}
        objects[key+'_BUILD'] = {'isa':'PBXBuildFile','fileRef':key,
                                 'settings':{'COMPILER_FLAGS':'-fno-bounds-safety -fno-objc-arc'}
                                 if key in ('ORIGINAL','ADDED') else {}}
    dep = {
      'PROJECT': {'isa':'PBXProject','mainGroup':'GROUP','targets':['LIB'],'buildConfigurationList':'CONFIGS'},
      'GROUP': {'isa':'PBXGroup','children':['SOURCE','HEADER','OBJC_SOURCE','RESOURCE']},
      'LIB': {'isa':'PBXNativeTarget','name':'Library','productType':'com.apple.product-type.framework','productReference':'LIB_PRODUCT','buildConfigurationList':'CONFIGS','buildPhases':['HEADERS','SOURCES','LINK','RESOURCES']},
      'HEADER': {'isa':'PBXFileReference','path':'Library.h','sourceTree':'<group>'},
      'HEADER_BUILD': {'isa':'PBXBuildFile','fileRef':'HEADER','settings':{'ATTRIBUTES':['Public']}},
      'HEADERS': {'isa':'PBXHeadersBuildPhase','files':['HEADER_BUILD']},
      'LIB_PRODUCT': {'isa':'PBXFileReference','path':'Library.framework','sourceTree':'BUILT_PRODUCTS_DIR'},
      'SOURCE': {'isa':'PBXFileReference','path':'Dependency.c','sourceTree':'<group>'},
      'SOURCE_BUILD': {'isa':'PBXBuildFile','fileRef':'SOURCE'},
      'OBJC_SOURCE': {'isa':'PBXFileReference','path':'LibraryObject.m','sourceTree':'<group>'},
      'OBJC_BUILD': {'isa':'PBXBuildFile','fileRef':'OBJC_SOURCE'},
      'SOURCES': {'isa':'PBXSourcesBuildPhase','files':['SOURCE_BUILD','OBJC_BUILD']},
      'RESOURCE': {'isa':'PBXFileReference','path':'LibraryResource.txt','sourceTree':'<group>'},
      'RESOURCE_BUILD': {'isa':'PBXBuildFile','fileRef':'RESOURCE'},
      'RESOURCES': {'isa':'PBXResourcesBuildPhase','files':['RESOURCE_BUILD']},
      'LINK': {'isa':'PBXFrameworksBuildPhase','files':['XML_BUILD']},
      'XML_BUILD': {'isa':'PBXBuildFile','fileRef':'XML'},
      'XML': {'isa':'PBXFileReference','path':'usr/lib/libxml2.tbd','sourceTree':'SDKROOT'},
      'CONFIGS': {'isa':'XCConfigurationList','buildConfigurations':['DEBUG','RELEASE']},
      'DEBUG': {'isa':'XCBuildConfiguration','name':'Debug','buildSettings':{}},
      'RELEASE': {'isa':'XCBuildConfiguration','name':'Release','buildSettings':{}},
    }
    def save():
        (project/'project.pbxproj').write_bytes(plistlib.dumps({'rootObject':'PROJECT','objects':objects}))
        (library/'project.pbxproj').write_bytes(plistlib.dumps({'rootObject':'PROJECT','objects':dep}))
    # A separate macOS application target must not make GNUstep ambiguous.
    objects['PROJECT']['targets'].append('MAC_APP')
    objects['MAC_APP'] = dict(objects['APP'], name='MacFixture', buildConfigurationList='MAC_CONFIGS', buildPhases=['MAC_SOURCES'])
    objects['MAC_CONFIGS'] = {'isa':'XCConfigurationList','buildConfigurations':['MAC_DEBUG','MAC_RELEASE']}
    colors = root / 'Images.xcassets' / 'Colors'
    divider_set = colors / 'dividerColor.colorset' / 'Contents.json'
    divider_set.parent.mkdir(parents=True)
    divider_set.write_text(json.dumps({'colors': [{'idiom': 'universal', 'color': {
        'color-space': 'srgb', 'components': {'red': '0.25', 'green': '0.5', 'blue': '0.75', 'alpha': '0.5'}}}]}))
    theme = colors / 'Theme'
    namespaced = theme / 'dividerColor.colorset' / 'Contents.json'
    namespaced.parent.mkdir(parents=True)
    (theme / 'Contents.json').write_text(json.dumps({'properties': {'provides-namespace': True}}))
    namespaced.write_text(divider_set.read_text())
    for name in ('DEBUG','RELEASE'):
        objects['MAC_'+name] = {'isa':'XCBuildConfiguration','name':name.title(),'buildSettings':{'SUPPORTED_PLATFORMS':'macosx'}}
    objects['MAC_SOURCES'] = {'isa':'PBXSourcesBuildPhase','files':['EXCLUDED_BUILD']}
    (root/'Images.xcassets/AppIcon.appiconset').mkdir(parents=True)
    (root/'Images.xcassets/AppIcon.appiconset/icon.png').write_bytes(b'fixture-raster-resource')
    (root/'Images.xcassets/AppIcon.appiconset/icon_512.png').write_bytes(b'fixture-app-icon')
    (root/'Images.xcassets/AppIcon.appiconset/icon_1024.png').write_bytes(b'fixture-large-icon')
    (root/'Images.xcassets/AppIcon.appiconset/Contents.json').write_text(json.dumps({'images': [
        {'size':'16x16','scale':'1x','filename':'icon.png'}, {'size':'256x256','scale':'2x','filename':'icon_512.png'},
        {'size':'512x512','scale':'2x','filename':'icon_1024.png'}, {'size':'32x32','scale':'1x'}]}))
    for name in ('DEBUG','RELEASE'):
        objects[name]['buildSettings']['ASSETCATALOG_COMPILER_APPICON_NAME'] = 'AppIcon'
    objects['GROUP']['children'].append('ASSETS')
    objects['ASSETS'] = {'isa':'PBXFileReference','path':'Images.xcassets','sourceTree':'<group>'}
    objects['ASSETS_BUILD'] = {'isa':'PBXBuildFile','fileRef':'ASSETS'}
    objects['RESOURCES']['files'].append('ASSETS_BUILD')
    # Icon Composer documents are not copied, and one that is missing doesn't stop the build.
    (root/'Composer.icon/Assets').mkdir(parents=True)
    (root/'Composer.icon/icon.json').write_text(json.dumps({'groups': [{'layers': [{'image-name': 'top.png'}]}]}))
    (root/'Composer.icon/Assets/top.png').write_bytes(b'fixture-composer-layer')
    for key, path in (('COMPOSER', 'Composer.icon'), ('MISSING_ICON', 'Missing.icon')):
        objects['GROUP']['children'].append(key)
        objects[key] = {'isa':'PBXFileReference','path':path,'lastKnownFileType':'folder.iconcomposer.icon','sourceTree':'<group>'}
        objects[key+'_BUILD'] = {'isa':'PBXBuildFile','fileRef':key}
        objects['RESOURCES']['files'].append(key+'_BUILD')
    save()
    command=[sys.executable,str(engine),'--project',str(project),'--theme','Default']
    plan=json.loads(subprocess.check_output([*command,'--describe'],text=True))
    assert [t['target'] for t in plan['targets']]==['Library','Fixture']

    # Xcode also links a subproject's product using a plain built-product
    # reference. The registered project need not be in the main group.
    objects['GROUP']['children'].remove('SUBPROJECT')
    objects['PROJECT']['projectReferences'] = [{'ProjectRef':'SUBPROJECT','ProductGroup':'SUBPRODUCTS'}]
    objects['SUBPRODUCTS'] = {'isa':'PBXGroup','children':['LIB_PROXY']}
    objects['LIB_DIRECT'] = {'isa':'PBXFileReference','path':'Library.framework','sourceTree':'BUILT_PRODUCTS_DIR'}
    objects['LIB_BUILD']['fileRef'] = 'LIB_DIRECT'
    save()
    plan=json.loads(subprocess.check_output([*command,'--describe'],text=True))
    assert [t['target'] for t in plan['targets']]==['Library','Fixture']

    # Two targets producing the same framework are ambiguous without
    # platform information or an explicit target dependency.
    dep['PROJECT']['targets'].append('LIB_ALT')
    dep['LIB_ALT'] = dict(dep['LIB'], name='OtherLibrary', productReference='LIB_ALT_PRODUCT')
    dep['LIB_ALT_PRODUCT'] = dict(dep['LIB_PRODUCT'])
    save()
    ambiguous = subprocess.run([*command,'--describe'], capture_output=True, text=True)
    assert ambiguous.returncode != 0 and 'Ambiguous build product Library.framework' in ambiguous.stderr, ambiguous.stderr
    assert 'referenced by Fixture' in ambiguous.stderr and 'file LIB_DIRECT, configuration Debug' in ambiguous.stderr
    assert 'target LIB, product LIB_PRODUCT' in ambiguous.stderr and 'target LIB_ALT, product LIB_ALT_PRODUCT' in ambiguous.stderr

    # A subproject product proxy identifies the exact product even when two
    # targets produce frameworks with the same filename.
    objects['LIB_BUILD']['fileRef'] = 'LIB_PROXY'
    objects['PROXY']['remoteGlobalIDString'] = 'LIB_ALT_PRODUCT'
    save()
    plan=json.loads(subprocess.check_output([*command,'--describe'], text=True))
    assert [t['target'] for t in plan['targets']]==['OtherLibrary','Fixture']
    objects['LIB_BUILD']['fileRef'] = 'LIB_DIRECT'
    objects['PROXY']['remoteGlobalIDString'] = 'LIB_PRODUCT'

    dep['ALT_CONFIGS'] = {'isa':'XCConfigurationList','buildConfigurations':['ALT_DEBUG','ALT_RELEASE']}
    for configuration in ('DEBUG','RELEASE'):
        dep['ALT_'+configuration] = dict(dep[configuration], buildSettings={'SDKROOT':'iphoneos'})
    dep['LIB_ALT']['buildConfigurationList'] = 'ALT_CONFIGS'
    save()
    plan=json.loads(subprocess.check_output([*command,'--describe'], text=True))
    assert [t['target'] for t in plan['targets']]==['Library','Fixture']

    for configuration in ('DEBUG','RELEASE'):
        dep['ALT_'+configuration]['buildSettings'] = {'SUPPORTED_PLATFORMS':['iphoneos','iphonesimulator']}
    save()
    plan=json.loads(subprocess.check_output([*command,'--describe'], text=True))
    assert [t['target'] for t in plan['targets']]==['Library','Fixture']

    # A multiplatform framework can still be a desktop dependency.
    for configuration in ('DEBUG','RELEASE'):
        dep['ALT_'+configuration]['buildSettings'] = {'SDKROOT':'iphoneos','SUPPORTED_PLATFORMS':'iphoneos macosx'}
    save()
    ambiguous = subprocess.run([*command,'--describe'], capture_output=True, text=True)
    assert ambiguous.returncode != 0 and 'Ambiguous build product Library.framework' in ambiguous.stderr, ambiguous.stderr

    for configuration in ('DEBUG','RELEASE'):
        dep['ALT_'+configuration]['buildSettings'] = {'SDKROOT':'gnustep'}
    save()
    plan=json.loads(subprocess.check_output([*command,'--describe'], text=True))
    assert [t['target'] for t in plan['targets']]==['OtherLibrary','Fixture']
    objects['TARGET_PROXY'] = {'isa':'PBXContainerItemProxy','containerPortal':'SUBPROJECT','remoteGlobalIDString':'LIB'}
    objects['TARGET_DEPENDENCY'] = {'isa':'PBXTargetDependency','targetProxy':'TARGET_PROXY'}
    objects['APP']['dependencies'] = ['TARGET_DEPENDENCY']
    save()
    plan=json.loads(subprocess.check_output([*command,'--describe'],text=True))
    assert [t['target'] for t in plan['targets']]==['Library','Fixture']

    # A product may have a different name in its build configuration, and
    # a scheme may name the subproject target directly by BuildableReference.
    dep['LIB_PRODUCT']['path'] = 'FormerLibrary.framework'
    dep['LIB_ALT_PRODUCT']['path'] = 'OtherLibrary.framework'
    for configuration in ('DEBUG','RELEASE'):
        dep[configuration]['buildSettings']['PRODUCT_NAME'] = 'Library'
        dep['ALT_'+configuration]['buildSettings']['PRODUCT_NAME'] = 'OtherLibrary'
    save()
    plan=json.loads(subprocess.check_output([*command,'--describe'], text=True))
    assert [t['target'] for t in plan['targets']]==['Library','Fixture']

    # A framework can link a sibling already registered in the root project,
    # even when its own project has no reference to that sibling.
    sibling = root / 'Sibling/Client.xcodeproj'
    sibling.mkdir(parents=True)
    client_global = 'HandleSizeMode' if elf_frameworks else 'ClientHandleSizeMode'
    (sibling.parent/'Client.c').write_text(f'int {client_global} = 17;\nint ClientMode(void) {{ return {client_global}; }}\n'
                                         'extern int DependencyValue(void);\nint ClientValue(void) { return DependencyValue(); }\n')
    client = {
      'PROJECT': {'isa':'PBXProject','mainGroup':'GROUP','targets':['CLIENT'],'buildConfigurationList':'CONFIGS'},
      'GROUP': {'isa':'PBXGroup','children':['SOURCE','LIB_REF']},
      'CLIENT': {'isa':'PBXNativeTarget','name':'Client','productType':'com.apple.product-type.framework','productReference':'PRODUCT','buildConfigurationList':'CONFIGS','buildPhases':['SOURCES','LINK']},
      'PRODUCT': {'isa':'PBXFileReference','path':'Client.framework','sourceTree':'BUILT_PRODUCTS_DIR'},
      'SOURCE': {'isa':'PBXFileReference','path':'Client.c','sourceTree':'<group>'},
      'SOURCE_BUILD': {'isa':'PBXBuildFile','fileRef':'SOURCE'},
      'SOURCES': {'isa':'PBXSourcesBuildPhase','files':['SOURCE_BUILD']},
      'LIB_REF': {'isa':'PBXFileReference','path':'Library.framework','sourceTree':'BUILT_PRODUCTS_DIR'},
      'LIB_BUILD': {'isa':'PBXBuildFile','fileRef':'LIB_REF'},
      'LINK': {'isa':'PBXFrameworksBuildPhase','files':['LIB_BUILD']},
      'CONFIGS': {'isa':'XCConfigurationList','buildConfigurations':['DEBUG','RELEASE']},
      'DEBUG': {'isa':'XCBuildConfiguration','name':'Debug','buildSettings':{}},
      'RELEASE': {'isa':'XCBuildConfiguration','name':'Release','buildSettings':{}},
    }
    (sibling/'project.pbxproj').write_bytes(plistlib.dumps({'rootObject':'PROJECT','objects':client}))
    objects['CLIENT_PROJECT'] = {'isa':'PBXFileReference','path':'Sibling/Client.xcodeproj','sourceTree':'SOURCE_ROOT'}
    objects['CLIENT_PRODUCTS'] = {'isa':'PBXGroup','children':[]}
    objects['PROJECT']['projectReferences'].append({'ProjectRef':'CLIENT_PROJECT','ProductGroup':'CLIENT_PRODUCTS'})
    objects['LIB_DIRECT']['path'] = 'Client.framework'
    objects['APP'].pop('dependencies')
    save()
    plan=json.loads(subprocess.check_output([*command,'--describe'], text=True))
    assert [t['target'] for t in plan['targets']]==['Library','Client','Fixture']

    objects['PROJECT'].pop('projectReferences')
    save()
    command += ['--target-reference', str(project), 'APP', '--target-reference', str(library), 'LIB',
                '--target-reference', str(sibling), 'CLIENT']
    plan=json.loads(subprocess.check_output([*command,'--describe'], text=True))
    assert [t['target'] for t in plan['targets']]==['Library','Client','Fixture']
    executable=Path(plan['executable'])
    def build(extra=()):
        result=subprocess.run([*command,*extra],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
        if result.returncode: raise AssertionError(result.stdout)
    build()
    assert subprocess.check_output([executable],text=True).strip()=='original'
    if elf_frameworks:
        # A plug-in links to the embedded frameworks without incorporating
        # their object files. Identically named globals remain independent.
        frameworks = executable.parent / 'Frameworks'
        library_bundle = frameworks / 'Library.framework'
        client_bundle = frameworks / 'Client.framework'
        assert (library_bundle / 'Library').read_bytes().startswith(b'\x7fELF')
        assert (client_bundle / 'Client').read_bytes().startswith(b'\x7fELF')
        assert (executable.parent / 'PrivateFrameworks/Library.framework/Library').is_file()
        assert (library_bundle / 'Headers/Library.h').read_text()=='int DependencyValue(void);\n'
        plugin_source = root / 'Plugin.c'
        plugin_source.write_text('#include "Library.h"\nextern int ClientMode(void);\n'
                                 'int PluginProbe(void) { return DependencyValue() * 100 + ClientMode(); }\n')
        plugins = executable.parent / 'PlugIns'
        plugins.mkdir()
        plugin = plugins / 'Plugin.so'
        subprocess.run([os.environ.get('CC', 'clang'), '-shared', '-fPIC',
                        '-I' + str(library_bundle / 'Headers'), str(plugin_source),
                        '-L' + str(library_bundle), '-L' + str(client_bundle), '-lLibrary', '-lClient',
                        '-Wl,-rpath,$ORIGIN/../Frameworks/Library.framework/Versions/A',
                        '-Wl,-rpath,$ORIGIN/../Frameworks/Client.framework/Versions/A', '-o', str(plugin)], check=True)
        loaded = ctypes.CDLL(str(plugin))
        assert loaded.PluginProbe()==4217, 'Framework-local HandleSizeMode symbols were interposed'
    # Swift imports a framework target as the module its umbrella header makes.
    module_map=(Path(plan['build_directory'])/'Headers/module.modulemap').read_text()
    assert 'module Library {\n  umbrella header "Library/Library.h"' in module_map, module_map
    resources = executable.parent/'Resources'
    assert (resources/'icon.png').read_bytes() == b'fixture-raster-resource'
    assert (resources/'Colors/dividerColor.colorset/Contents.json').read_bytes() == divider_set.read_bytes()
    assert (resources/'Colors/Theme/dividerColor.colorset/Contents.json').read_bytes() == namespaced.read_bytes()
    info = plistlib.loads((resources/'Info-gnustep.plist').read_bytes())
    assert info['CFBundleIconFile']=='icon.png'
    # The app icon set's largest image up to 512 pixels is the application's icon.
    assert info['NSIcon']=='AppIcon.png' and (resources/'AppIcon.png').read_bytes()==b'fixture-app-icon'
    assert not (resources/'Composer.icon').exists() and not (resources/'Missing.icon').exists()
    assert info['CFBundleDocumentTypes'][0]['CFBundleTypeName']=='org.fixture.text'
    assert info['CFBundleDocumentTypes'][0]['CFBundleTypeExtensions']==['fixture']
    # --desktop-entry registers the application for the desktop, as a package
    # would, from the build folder; clean takes it away again.
    identifier = info.get('CFBundleIdentifier') or executable.name
    entry = root/'data/applications'/f'{identifier}.desktop'
    assert not entry.exists(), 'registered without --desktop-entry'
    os.environ['LD_LIBRARY_PATH'] = os.environ.get('LD_LIBRARY_PATH') or '/opt/fixture lib'
    build(['--desktop-entry'])
    fields = dict(line.split('=', 1) for line in entry.read_text().splitlines()[1:])
    library_path = os.environ['LD_LIBRARY_PATH'].replace('%', '%%')
    assert fields['Type']=='Application' and fields['Name']==(info.get('CFBundleDisplayName') or info.get('CFBundleName') or executable.name)
    assert fields['TryExec']==str(executable) and fields['StartupWMClass']==executable.name
    assert fields['Exec'].startswith('env ') and fields['Exec'].endswith(' %F') and str(executable) in fields['Exec']
    assert f'LD_LIBRARY_PATH={library_path}' in fields['Exec'], fields['Exec']
    assert fields['Icon']==str(resources/'AppIcon.png') and fields['X-ProjectCenter-Build']=='true'
    # An entry ProjectCenter didn't write is the user's, and a package's wins.
    entry.write_text('[Desktop Entry]\nType=Application\nName=Mine\nExec=mine\n')
    build(['--desktop-entry'])
    assert 'Name=Mine' in entry.read_text(), 'replaced the user\'s desktop entry'
    entry.unlink()
    (root/'system/applications').mkdir(parents=True)
    (root/'system/applications'/entry.name).write_text('[Desktop Entry]\nType=Application\nName=Package\nExec=package\n')
    build(['--desktop-entry'])
    assert not entry.exists(), 'hid the package\'s desktop entry'
    (root/'system/applications'/entry.name).unlink()
    build(['--desktop-entry'])
    assert entry.exists()
    build(['--desktop-entry', '--action', 'clean'])
    assert not entry.exists() and not executable.exists(), 'clean left the desktop entry'
    build()
    before=executable.stat().st_mtime_ns
    concurrent=[subprocess.Popen(command,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True) for _ in range(2)]
    for process in concurrent:
        text,_=process.communicate()
        assert process.returncode==0,text
    build()
    assert before==executable.stat().st_mtime_ns,'Unchanged project relinked'
    objects['SOURCES']['files']=['MAIN_BUILD','ADDED_BUILD']
    (root/'Message.txt').write_text('added')
    save(); build()
    assert subprocess.check_output([executable],text=True).strip()=='added'
    build(['--configuration','Release'])
    release=Path(json.loads(subprocess.check_output([*command,'--configuration','Release','--describe'],text=True))['executable'])
    assert release!=executable and release.exists()
    framework_command = [sys.executable, str(engine), '--project', str(project),
                         '--target-reference', str(library), 'LIB',
                         '--build-dir', str(root / 'isolated-framework')]
    framework = json.loads(subprocess.check_output([*framework_command, '--describe'], text=True))
    assert [entry['target'] for entry in framework['targets']] == ['Library']
    subprocess.run(framework_command, check=True)
    framework_product = Path(framework['executable'])
    assert framework_product.read_bytes().startswith(b'\x7fELF' if elf_frameworks else b'!<arch>\n')
    subprocess.run([*framework_command, '--action', 'clean'], check=True)
    assert not framework_product.exists() and executable.exists() and release.exists()
    if elf_frameworks:
        # A framework explicitly configured as static still produces an archive.
        dep['DEBUG']['buildSettings']['MACH_O_TYPE'] = 'staticlib'
        save()
        static_plan = json.loads(subprocess.check_output([*framework_command, '--describe'], text=True))
        subprocess.run(framework_command, check=True)
        assert Path(static_plan['executable']).read_bytes().startswith(b'!<arch>\n')
        subprocess.run([*framework_command, '--action', 'clean'], check=True)
        dep['DEBUG']['buildSettings'].pop('MACH_O_TYPE')
        save()
    # A GNUstep option of the built target reaches its dependencies too.
    for name in ('DEBUG','RELEASE'):
        objects[name]['buildSettings']['GNUSTEP_SUPPRESS_NON_PORTABLE_CODE_WARNINGS'] = 'YES'
    (library.parent / 'Dependency.c').write_text('#ifndef GS_SUPPRESS_NON_PORTABLE_CODE_WARNINGS\n#error GNUstep option not passed on\n#endif\n'
                                                 'int DependencyValue(void) { return 42; }\n')
    save(); build()
    assert subprocess.check_output([executable],text=True).strip()=='added'

    # A script in a dependency generates a header before its C sources are
    # compiled. A later script sees the already built library.
    version_input = library.parent / 'Version.txt'
    version_input.write_text('42\n')
    dep['DEBUG']['buildSettings']['CURRENT_PROJECT_VERSION'] = '42'
    dep['SCRIPT'] = {'isa':'PBXShellScriptBuildPhase','name':'Generate Header','shellPath':'/bin/sh',
                     'runOnlyForDeploymentPostprocessing':'1',
                     'inputPaths':['$(PROJECT_DIR)/Version.txt'], 'outputPaths':['${DERIVED_FILE_DIR}/BuildNumber.h'],
                     'shellScript':'test "$CURRENT_PROJECT_VERSION" = 42 || exit 1\n'
                                   'test "$SCRIPT_INPUT_FILE_COUNT" = 1 || exit 2\n'
                                   'test "$SCRIPT_OUTPUT_FILE_0" = "$DERIVED_FILE_DIR/BuildNumber.h" || exit 3\n'
                                   'printf "#define BUILD_NUMBER %s\\n" "$(cat "$SCRIPT_INPUT_FILE_0")" > "$SCRIPT_OUTPUT_FILE_0"'}
    dep['LIB']['buildPhases'].insert(1, 'SCRIPT')
    dep['POST_SCRIPT'] = {'isa':'PBXShellScriptBuildPhase','name':'Verify Library',
                          'inputPaths':['$(TARGET_BUILD_DIR)/$(EXECUTABLE_PATH)'],
                          'outputPaths':['$(DERIVED_FILE_DIR)/LibraryVerified'],
                          'shellScript':'test -f "$SCRIPT_INPUT_FILE_0" || exit 4\n'
                                        'printf verified > "$SCRIPT_OUTPUT_FILE_0"'}
    dep['LIB']['buildPhases'].append('POST_SCRIPT')
    (library.parent / 'Dependency.c').write_text('#include "BuildNumber.h"\n'
                                                 'int DependencyValue(void) { return BUILD_NUMBER; }\n')
    save(); build()
    assert subprocess.check_output([executable],text=True).strip()=='added'
    generated, = Path(plan['build_directory']).glob('Library-*/DerivedSources/BuildNumber.h')
    assert generated.read_text()=='#define BUILD_NUMBER 42\n'
    assert generated.with_name('LibraryVerified').read_text()=='verified'
    generated_time = generated.stat().st_mtime_ns
    build()
    assert generated.stat().st_mtime_ns==generated_time, 'Unchanged script ran again'
    version_input.write_text('42 /* updated */\n')
    build()
    assert generated.read_text()=='#define BUILD_NUMBER 42 /* updated */\n'
    assert subprocess.check_output([executable],text=True).strip()=='added'

    # A failing script identifies the exact phase and target in the dependency.
    dep['FAIL_SCRIPT'] = {'isa':'PBXShellScriptBuildPhase','name':'Fail Script','shellScript':'exit 9'}
    dep['LIB']['buildPhases'].append('FAIL_SCRIPT')
    save()
    failed = subprocess.run(command, capture_output=True, text=True)
    assert failed.returncode != 0 and 'Shell build phase' in failed.stderr, failed.stderr
    assert "'Fail Script' (phase #7, ID FAIL_SCRIPT) in target 'Library'" in failed.stderr, failed.stderr
    assert str(library) in failed.stderr and 'configuration Debug' in failed.stderr and 'exit status 9' in failed.stderr, failed.stderr
    dep['LIB']['buildPhases'].remove('FAIL_SCRIPT')
    del dep['FAIL_SCRIPT']
    save()

    # A script between Link Binary With Libraries and Copy Bundle Resources
    # can generate a localized resource that is copied in the same build.
    credits = root / 'Glyphs/en.lproj'
    credits.mkdir(parents=True)
    (credits / 'Credits.md').write_text('First credits\n')
    (root / 'markdown.css').write_text('body {}\n')
    converter = root / 'mkd2html'
    converter.write_text('#!/bin/sh\ntest "$1" = -css && test -f "$2" || exit 1\ncat "$3"\n')
    converter.chmod(0o755)
    objects['CREDITS_HTML'] = {'isa':'PBXFileReference','path':'Glyphs/en.lproj/Credits.html','sourceTree':'SOURCE_ROOT'}
    objects['CREDITS_BUILD'] = {'isa':'PBXBuildFile','fileRef':'CREDITS_HTML'}
    objects['GROUP']['children'].append('CREDITS_HTML')
    objects['RESOURCES']['files'].append('CREDITS_BUILD')
    objects['CREDITS_SCRIPT'] = {'isa':'PBXShellScriptBuildPhase','name':'Generate Credits',
                                 'inputPaths':['$(SRCROOT)/mkd2html','$(SRCROOT)/markdown.css','$(SRCROOT)/Glyphs/en.lproj/Credits.md'],
                                 'outputPaths':['$(SRCROOT)/Glyphs/en.lproj/Credits.html'],
                                 'shellScript':'"$SRCROOT/mkd2html" -css markdown.css "$SRCROOT/Glyphs/en.lproj/Credits.md" > "$SRCROOT/Glyphs/en.lproj/Credits.html"'}
    objects['VERIFY_CREDITS'] = {'isa':'PBXShellScriptBuildPhase','name':'Verify Credits',
                                 'shellScript':'test -f "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/en.lproj/Credits.html"'}
    objects['APP']['buildPhases'] = ['SOURCES','LINK','CREDITS_SCRIPT','RESOURCES','VERIFY_CREDITS']
    save(); build()
    bundled_credits = resources / 'en.lproj/Credits.html'
    assert bundled_credits.read_text()=='First credits\n'
    (credits / 'Credits.md').write_text('Updated credits\n')
    build()
    assert bundled_credits.read_text()=='Updated credits\n'

    if elf_frameworks:
        # A link error should open the referencing source even if the object
        # has no debug information, or lld only names a shared library.
        main_source = root / 'Main.m'
        original_main = main_source.read_text()
        main_source.write_text(original_main + 'extern int MissingFromApp(void);\n'
                               'int MissingAppReference(void) { return MissingFromApp(); }\n')
        reference_line = len(original_main.splitlines()) + 2
        original_flags = objects['MAIN_BUILD']['settings'].copy()
        objects['MAIN_BUILD']['settings']['COMPILER_FLAGS'] = '-g'
        save()
        failed = subprocess.run(command, capture_output=True, text=True)
        assert failed.returncode != 0 and f'{main_source.resolve()}:{reference_line}:0: error: undefined symbol: MissingFromApp' in failed.stderr, failed.stderr
        objects['MAIN_BUILD']['settings']['COMPILER_FLAGS'] = '-g0'
        save()
        failed = subprocess.run(command, capture_output=True, text=True)
        assert failed.returncode != 0 and f'{main_source.resolve()}:0:0: error: undefined symbol: MissingFromApp' in failed.stderr, failed.stderr
        main_source.write_text(original_main)
        objects['MAIN_BUILD']['settings'] = original_flags
        dependency_source = library.parent / 'Dependency.c'
        original_dependency = dependency_source.read_text()
        dependency_source.write_text(original_dependency + 'extern int MissingFromFramework(void);\n'
                                     'int MissingLibraryReference(void) { return MissingFromFramework(); }\n')
        save()
        failed = subprocess.run(command, capture_output=True, text=True)
        assert failed.returncode != 0 and any(
            line.startswith(f'{dependency_source.resolve()}:0:0: error: undefined ') and line.endswith(': MissingFromFramework')
            for line in failed.stderr.splitlines()), failed.stderr
        dependency_source.write_text(original_dependency)

    build(['--action','clean'])
    assert not executable.exists() and release.exists(),'Clean affected another configuration'
    assert not (root/'GNUstep/ProjectCenter.plist').exists()
print('PASS built-in PBX compiler: native target selection, raster assets, bundle settings, source membership, external project product, framework module map, xcconfig, ARC overrides, GNUstep options, resources, concurrent/incremental build, configuration, clean; no makefile/script/sidecar required')
