"""Compile a static library whose sources need Xcode's prefix header and header search path rules,
and a scanner made from a lex file.

Nothing that is built is run, so this also works with a cross toolchain:
python3 Tests/NativeXcodeBuildSettings.py Framework/Resources/pc-xcode-build.py
"""
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

engine = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory(prefix='pc native settings ') as temporary:
    root = Path(temporary).resolve()
    project = root / 'Fixture.xcodeproj'
    project.mkdir()

    def write(path, text):
        path = root / path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    write('Prefix.pch', '#define FROM_PREFIX 1\n#ifdef __OBJC__\n#import <Foundation/Foundation.h>\n#endif\n'
                        '#ifdef __cplusplus\n#include <map>\n#endif\n')
    # Frameworks/** is the folder itself and every folder in it.
    write('Frameworks/text/src/format.h', '#define TEXT_FORMAT 1\n')
    write('Frameworks/.hidden/hidden.h', '#define HIDDEN 1\n')
    write('Plain/plain.h', '#define PLAIN 1\n')
    write('Plain/Nested/nested.h', '#define NESTED 1\n')
    # A system header's warnings are not reported.
    write('System Headers/vendor/vendor.h', '#define VENDOR 1\nstatic inline int vendor(void) { int unused_in_vendor; return 1; }\n')
    write('Flags.h', '#define FROM_FLAGS 1\n')
    check = ('#if !FROM_PREFIX\n#error prefix header not included\n#endif\n'
             '#define Fixture 7\n#if NAME != 7 || COMMON != 1 || SECOND != 2 || !FROM_FLAGS\n'
             '#error settings in compiler flags not put in\n#endif\n'
             '#undef Fixture\n#define Debug 3\n#if FILE_SETTING != 3\n#error settings in a file\'s flags not put in\n#endif\n#undef Debug\n')
    headers = ('#include <text/src/format.h>\n#include <format.h>\n#include <plain.h>\n#include <vendor/vendor.h>\n'
               '#if __has_include(<nested.h>)\n#error a plain search path was searched recursively\n#endif\n'
               '#if __has_include(<hidden.h>)\n#error a hidden folder was searched\n#endif\n')
    cpp = check + headers + 'int {0}() {{ std::map<int, int> values; return (int)values.size(); }}\n'
    sources = {'C.c': check + headers + 'int c(void) { return TEXT_FORMAT + PLAIN + VENDOR; }\n',
               'ObjC.m': check + headers + 'NSString *objc(void) { return @"objc"; }\n',
               'ObjCpp.mm': check + headers + 'NSString *objcpp() { return @"objcpp"; }\n'}
    # A lex file is made into a scanner in its language (.lm: Objective-C), with LEXFLAGS.
    sources['Scanner.lm'] = ('%{\n' + check + '%}\n%option reentrant noyywrap nounput noinput\n%%\n'
                             '[a-z]+ { return 1; }\n.|\\n { }\n%%\n')
    for index, suffix in enumerate(('cc', 'cpp', 'cxx', 'c++')):
        sources['Cpp%d.%s' % (index, suffix)] = cpp.format('cpp%d' % index)
    for name, text in sources.items():
        write(name, text)
    settings = {'PRODUCT_NAME': '$(TARGET_NAME)', 'GCC_PREFIX_HEADER': '$(SRCROOT)/Prefix.pch',
                'DEPENDENCIES': '$(SRCROOT)/System Headers',
                # Settings in flags are put in, also in a path with spaces.
                'COMMON_FLAGS': ['-DCOMMON=1', '-DSECOND=2'],
                'OTHER_CFLAGS': ['$(inherited)', '-DNAME=$(TARGET_NAME)', '$(COMMON_FLAGS)', '$(MISSING_FLAGS)',
                                 '-include', '$(SRCROOT)/Flags.h'],
                'HEADER_SEARCH_PATHS': ['"$(SRCROOT)/Frameworks/**"', '$(SRCROOT)/Plain', '$(SRCROOT)/Missing/**'],
                'SYSTEM_HEADER_SEARCH_PATHS': '"$(DEPENDENCIES)"', 'LEXFLAGS': '-Pfixture_'}
    objects = {
        'PROJECT': {'isa': 'PBXProject', 'mainGroup': 'GROUP', 'targets': ['LIB'], 'buildConfigurationList': 'CONFIGS'},
        'GROUP': {'isa': 'PBXGroup', 'children': list(sources)},
        'LIB': {'isa': 'PBXNativeTarget', 'name': 'Fixture', 'productType': 'com.apple.product-type.library.static',
                'productReference': 'PRODUCT', 'buildConfigurationList': 'CONFIGS', 'buildPhases': ['SOURCES']},
        'PRODUCT': {'isa': 'PBXFileReference', 'path': 'libFixture.a', 'sourceTree': 'BUILT_PRODUCTS_DIR'},
        'CONFIGS': {'isa': 'XCConfigurationList', 'buildConfigurations': ['DEBUG']},
        'DEBUG': {'isa': 'XCBuildConfiguration', 'name': 'Debug', 'buildSettings': settings},
        'SOURCES': {'isa': 'PBXSourcesBuildPhase', 'files': ['BUILD ' + name for name in sources]},
    }
    for name in sources:
        objects[name] = {'isa': 'PBXFileReference', 'path': name, 'sourceTree': '<group>'}
        objects['BUILD ' + name] = {'isa': 'PBXBuildFile', 'fileRef': name,
                                    'settings': {'COMPILER_FLAGS': '-DFILE_SETTING=$(CONFIGURATION)'}}
    (project / 'project.pbxproj').write_bytes(plistlib.dumps({'rootObject': 'PROJECT', 'objects': objects}))
    result = subprocess.run([sys.executable, str(engine), '--project', str(project), '--target', 'Fixture'],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    assert result.returncode == 0, result.stdout
    assert len(list(root.glob('build/**/*.o'))) == len(sources), result.stdout
    assert 'unused_in_vendor' not in result.stdout, result.stdout
    scanners = list(root.glob('build/**/DerivedSources/Scanner.yy.m'))
    assert len(scanners) == 1 and 'fixture_lex_init' in scanners[0].read_text(), result.stdout
print('PASS built-in PBX compiler: prefix header in C and C++ sources, recursive and system header search paths, C++ file suffixes, settings in compiler flags, lex files')
