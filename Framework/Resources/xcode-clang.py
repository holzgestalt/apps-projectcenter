"""clang for Xcode's own build system, with a GNUstep cross toolchain.

make-toolchain.sh installs it as <toolchain>/bin/xcode-clang, and the toolchain's
Xcode settings (xcode/GNUstep.xcconfig) make it Xcode's CC, LD and LDPLUSPLUS
when a target's GNUSTEP_PLATFORM names a Linux distribution. Xcode then
compiles and links as for the Mac, with this in place of Apple's clang.

Xcode hands it the arguments it gives Apple's clang: a macOS target and SDK,
framework search paths, and ld64's options. It turns those into the
toolchain's: its Linux target and sysroot, GNUstep's flags, ELF linking with
lld, and GNUstep's libraries for Apple's frameworks. What the toolchain's clang
wrapper then does (the sysroot, lld) is unchanged.
"""
import os
from pathlib import Path
import shlex
import subprocess
import sys


BIN = Path(__file__).resolve().parent
TOOLCHAIN = BIN.parent
CLANG = BIN / 'clang'
GNUSTEP_CONFIG = BIN / 'gnustep-config'
XCODE = TOOLCHAIN / 'xcode'

# Options that only make sense to Apple's clang and the macOS SDK; the number
# of arguments each takes.
DROPPED = {
    '-isysroot': 1, '-ivfsstatcache': 1, '-fasm-blocks': 0, '-fobjc-link-runtime': 0,
    '-fapplication-extension': 0, '-gmodules': 0, '-fmodules': 0, '-fcxx-modules': 0,
    '-stdlib=libc++': 0, '-ObjC': 0, '-headerpad_max_install_names': 0,
    '-compatibility_version': 1, '-current_version': 1, '-install_name': 1,
    '-bundle_loader': 1, '-exported_symbols_list': 1, '-unexported_symbols_list': 1,
}
DROPPED_PREFIXES = ('-mmacosx-version-min=', '-mmacos-version-min=', '-fmodules-', '-fmodule-name=',
                    '-fbuild-session-', '-fmodule-map-file=', '-fimplicit-module-maps',
                    '-fbuiltin-module-map', '-fprebuilt-module-path=')

# ld64's options as -Xlinker or -Wl: dropped, with the number of arguments that
# follow. Unknown ones are passed on, so lld says what it doesn't know.
LD64 = {
    '-reproducible': 0, '-no_warn_duplicate_libraries': 0, '-no_deduplicate': 0,
    '-object_path_lto': 1, '-dependency_info': 1, '-add_ast_path': 1, '-final_output': 1,
    '-platform_version': 3, '-objc_abi_version': 1, '-no_adhoc_codesign': 0,
    '-adhoc_codesign': 0, '-export_dynamic': 0, '-search_paths_first': 0,
    '-no_application_extension': 0, '-application_extension': 0, '-debug_variant': 0,
    '-install_name': 1, '-headerpad_max_install_names': 0, '-dead_strip_dylibs': 0,
    '-warn_unused_dylibs': 0, '-no_warn_inits': 0, '-sectcreate': 3, '-alias': 2,
    '-order_file': 1, '-map': 1, '-ld_classic': 0, '-ld64': 0, '-ld_new': 0,
}

# Apple's frameworks and the GNUstep libraries in their place. Foundation and
# AppKit (@) are gnustep-config's, which are always linked.
FRAMEWORKS = {
    'Foundation': ['@base'],
    'AppKit': ['@gui'],
    'Cocoa': ['@gui'],
    'Carbon': [],  # GNUstep supplies the virtual key codes in Carbon/Carbon.h.
    'CoreFoundation': ['-lgnustep-corebase'],
    'CoreGraphics': ['-lopal'],
    'ApplicationServices': ['-lopal', '-lgnustep-corebase'],
    'IOKit': [],  # There is no Apple IOKit library in GNUstep.
    'Network': [],  # There is no Apple Network library in GNUstep.
    'Quartz': ['-lQuartzCore'],  # Quartz reexports QuartzCore on macOS.
    'QuartzCore': ['-lQuartzCore'],
    'Security': [],  # There is no Apple Security library in GNUstep.
    'UniformTypeIdentifiers': ['@gui'],
    'UserNotifications': [],  # GNUstep's NSUserNotification is in Foundation.
}

# Apple's libicucore combines the ICU libraries supplied separately on Linux.
ICU_LIBRARIES = ('-licui18n', '-licuuc', '-licudata')

# GNUstep's own flags that Xcode decides itself.
GNUSTEP_FLAGS_LEFT_OUT = ('-MMD', '-MP', '-Wall', '-g', '-I.')


def fail(message):
    print(f'error: xcode-clang: {message}', file=sys.stderr)
    sys.exit(1)


def gnustep_config(option):
    result = subprocess.run([str(GNUSTEP_CONFIG), option], capture_output=True, text=True)
    if result.returncode != 0:
        fail(f'gnustep-config {option} failed: {result.stderr.strip()}')
    home = os.path.expanduser('~/GNUstep')
    flags = []
    for flag in shlex.split(result.stdout):
        if flag in GNUSTEP_FLAGS_LEFT_OUT or flag.startswith('-O') or flag.startswith(('-I' + home, '-L' + home)):
            continue
        flags.append(flag)
    return flags


def toolchain_triple():
    # The clang wrapper names it: --target=<triple>.
    for line in CLANG.read_text().splitlines():
        if line.startswith('exec ') and '--target=' in line:
            return line.split('--target=', 1)[1].split()[0].strip("'\"")
    fail(f'{CLANG} is not a cross toolchain\'s clang')


def check_architecture(target):
    # Xcode's -target arm64-apple-macos13.0: the architecture has to be the
    # toolchain's, since Xcode builds each of ARCHS separately.
    arch = target.split('-', 1)[0]
    machine = {'arm64': 'aarch64', 'arm64e': 'aarch64', 'x86_64': 'x86_64'}.get(arch, arch)
    triple = toolchain_triple()
    if not triple.startswith(machine + '-'):
        fail(f'Xcode builds for {arch}, but the toolchain {TOOLCHAIN.name} is for {triple}: '
             'set ARCHS to the toolchain\'s architecture')


def linker_options(options, linker_args, rpaths):
    i = 0
    while i < len(options):
        option = options[i]
        if option in LD64:
            i += 1 + LD64[option]
            continue
        if option == '-rpath' and i + 1 < len(options):
            rpaths.append(options[i + 1])
            i += 2
            continue
        if option == '-licucore' or (option == '-l' and options[i + 1:i + 2] == ['icucore']):
            linker_args.extend(ICU_LIBRARIES)
            i += 2 if option == '-l' else 1
            continue
        linker_args.append(option)
        i += 1


def is_linux_library(path):
    with open(path, 'rb') as file:
        magic = file.read(8)
    if magic.startswith(b'\x7fELF'):
        return True
    if magic in (b'!<arch>\n', b'!<thin>\n'):
        # An archive can hold either ELF or Mach-O object files.
        headers = subprocess.run([BIN / 'readelf', '-h', path], capture_output=True)
        return b'ELF Header:' in headers.stdout
    return False


def write_dependency_info(path, inputs, output):
    # ld64's format, which Xcode reads after linking: a version record, then
    # the inputs (0x10) and the output (0x40).
    data = bytearray(b'\x00xcode-clang\x00')
    for item in inputs:
        data += b'\x10' + os.fsencode(item) + b'\x00'
    data += b'\x40' + os.fsencode(output) + b'\x00'
    Path(path).write_bytes(bytes(data))


def main(argv):
    if not CLANG.is_file():
        fail(f'{CLANG} is missing: install xcode-clang into a cross toolchain\'s bin folder')
    compiling = any(a in ('-c', '-E', '-S', '-M', '-MM', '-fsyntax-only') for a in argv) or not argv
    if any(a in ('--version', '-v', '-###') for a in argv) and not any(a.endswith(('.m', '.c', '.o')) for a in argv):
        compiling = True
    out = []
    linker_args = []        # -Xlinker options, passed on after rewriting
    rpaths = []
    frameworks = []
    search = []             # -F folders, for frameworks the project builds
    inputs = []
    output = None
    dependency_info = None
    shared = False
    i = 0
    while i < len(argv):
        a = argv[i]
        nxt = argv[i + 1] if i + 1 < len(argv) else None
        if a == '-target' and nxt is not None:
            check_architecture(nxt)
            i += 2
            continue
        if a.startswith('--target='):
            check_architecture(a.split('=', 1)[1])
            i += 1
            continue
        if a in DROPPED:
            i += 1 + DROPPED[a]
            continue
        if a.startswith(DROPPED_PREFIXES):
            i += 1
            continue
        if a == '-F' and nxt is not None:
            search.append(nxt)
            if compiling:
                out += [a, nxt]
            i += 2
            continue
        if a.startswith('-F'):
            search.append(a[2:])
            if compiling:
                out.append(a)
            i += 1
            continue
        if not compiling:
            if a == '-filelist' and nxt is not None:
                for line in Path(nxt.split(',')[0]).read_text().splitlines():
                    if line.strip():
                        inputs.append(line.strip())
                        out.append(line.strip())
                i += 2
                continue
            if a == '-Xlinker' and nxt is not None:
                # Collected, then rewritten together: some take arguments of
                # their own, each in its own -Xlinker.
                options = []
                while i < len(argv) and argv[i] == '-Xlinker' and i + 1 < len(argv):
                    options.append(argv[i + 1])
                    i += 2
                if '-dependency_info' in options:
                    dependency_info = options[options.index('-dependency_info') + 1]
                linker_options(options, linker_args, rpaths)
                continue
            if a.startswith('-Wl,'):
                linker_options(a[4:].split(','), linker_args, rpaths)
                i += 1
                continue
            if a in ('-framework', '-weak_framework') and nxt is not None:
                frameworks.append(nxt)
                i += 2
                continue
            if a in ('-dynamiclib', '-bundle'):
                shared = True
                i += 1
                continue
            if a == '-dead_strip':
                linker_args.append('--gc-sections')
                i += 1
                continue
            if a == '-lc++':
                out.append('-lstdc++')
                i += 1
                continue
            if a == '-licucore' or (a == '-l' and nxt == 'icucore'):
                out.extend(ICU_LIBRARIES)
                i += 2 if a == '-l' else 1
                continue
            if not a.startswith('-') and Path(a).name in ('libicucore.tbd', 'libicucore.dylib') \
                    and (argv[i - 1] if i else '') != '-o':
                out.extend(ICU_LIBRARIES)
                i += 1
                continue
            if not a.startswith('-') and ('.framework/' in a or a.endswith(('.dylib', '.tbd'))) \
                    and (argv[i - 1] if i else '') != '-o' and Path(a).is_file() and not is_linux_library(a):
                # A framework or library built for the Mac, such as one of a
                # subproject, which Xcode links by its path.
                print(f'warning: xcode-clang: {a} is built for the Mac; it is not linked', file=sys.stderr)
                i += 1
                continue
            if a == '-o' and nxt is not None:
                output = nxt
            elif a.endswith(('.o', '.a', '.so')) and not a.startswith('-'):
                inputs.append(a)
        out.append(a)
        i += 1

    if compiling:
        include = XCODE / 'include'
        command = [str(CLANG), *gnustep_config('--objc-flags'), '-Wno-unknown-warning-option',
                   '-Qunused-arguments']
        if include.is_dir():
            command += ['-idirafter', str(include)]
        command += out
    else:
        libraries = []
        for name in frameworks:
            mapped = FRAMEWORKS.get(name)
            if mapped is None:
                # One the project builds itself: its library in its bundle, if
                # it was built for Linux too (not a Mac framework, such as one
                # of a subproject that is built for the Mac).
                candidates = [Path(folder) / f'{name}.framework' / name for folder in search]
                candidates = [candidate for candidate in candidates if candidate.is_file()]
                built = next((candidate for candidate in candidates if is_linux_library(candidate)), None)
                if built:
                    libraries.append(str(built))
                else:
                    reason = 'is built for the Mac' if candidates else 'has no GNUstep counterpart'
                    print(f'warning: xcode-clang: {name}.framework {reason}; it is not linked',
                          file=sys.stderr)
                continue
            for library in mapped:
                if not library.startswith('@') and library not in libraries:
                    libraries.append(library)
        # Without Clang modules nothing links Apple's frameworks by itself, as
        # Xcode's autolinking does on the Mac: GNUstep's libraries are linked
        # always, and only the ones used become dependencies.
        gnustep = gnustep_config('--gui-libs')
        # Cocoa code calls GCD with nothing linked, as libSystem holds it on the
        # Mac; AppKit.h brings in Opal's CoreGraphics where it is installed.
        folders = [Path(flag[2:]) for flag in gnustep if flag.startswith('-L')]
        optional = [library for library in ('-ldispatch', '-lgnustep-corebase', '-lopal')
                    if library not in libraries
                    and any((folder / f'lib{library[2:]}.so').exists() for folder in folders)]
        command = [str(CLANG), *out, '-Wl,--as-needed', *libraries, *gnustep, *optional,
                   '-Wl,--no-as-needed']
        if shared:
            command.append('-shared')
        for path in rpaths:
            path = path.replace('@executable_path', '$ORIGIN').replace('@loader_path', '$ORIGIN')
            if '@rpath' not in path:
                command.append(f'-Wl,-rpath,{path}')
        command += [f'-Wl,{option}' for option in linker_args]
    result = subprocess.run(command)
    if result.returncode == 0 and dependency_info and output:
        write_dependency_info(dependency_info, inputs, output)
    if os.environ.get('XCODE_CLANG_VERBOSE'):
        print(shlex.join(command), file=sys.stderr)
    return result.returncode


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
