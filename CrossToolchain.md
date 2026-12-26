# Cross toolchain: Debian packages and RPMs without Docker

ProjectCenter makes a GNUstep cross toolchain for Debian or Fedora on a Mac or Linux.
It needs no Docker, virtual machine or root. Any project can use the installation for
an incremental cross-build or to package a GNUstep target with Archive.

```bash
brew install llvm lld make cmake pkgconf dpkg rpm
```

`dpkg` is for Debian toolchains, `rpm` (rpmbuild) for Fedora ones.

## In ProjectCenter

1. Open **Toolchains…** from the app menu. This window works with every project closed.
   It discovers existing installations under `~/gnustep-toolchains`. Use **Register…**
   to add an existing installation from another folder.
2. Choose **New…** to make a Debian or Fedora toolchain for arm64 or x86_64.
   The window shows the setup log and has **Stop** and **Update** controls.
   Update refreshes the sources and rebuilds the parts that changed.
3. In a project window, choose its GNUstep scheme and select the installation from
   **Destination**. **Build** compiles and links the target and **Clean** removes products
   for that selection. Cross-build products are under `build/ProjectCenter/Cross`,
   separated by installation, scheme and configuration.
4. To package a build, use **Archive**. In Deployment, **Archive Target** combines the
   package format and toolchain in one choice. Pick an installation or use
   **Other Toolchain Folder…** for an existing path. **Automatic** uses the standard
   toolchain for each selected architecture when cross-building.

The GNUstep sources are the folders in the `GNUstepSources` user default, as for the
container (`defaults write org.gnustep.ProjectCenter GNUstepSources ~/Code/gnuStep` for
the Xcode build of ProjectCenter, domain `ProjectCenter` for the GNUstep build). Missing ones
are cloned: from the holzgestalt forks where there is one, libdispatch from swiftlang,
the rest from gnustep.

## From the command line

The scripts are ProjectCenter's resources, in `Framework/Resources`:

```bash
Framework/Resources/make-toolchain.sh --sources ~/Code/gnuStep              # Debian trixie arm64
Framework/Resources/make-toolchain.sh --arch amd64 --sources ~/Code/gnuStep
Framework/Resources/make-toolchain.sh --distribution fedora --sources ~/Code/gnuStep  # Fedora 45 aarch64
```

The default folder is `~/gnustep-toolchains/<distribution>-<release>-<arch>`, with the
architecture in the distribution's words, and `--sources` defaults to `$GNUSTEP_SOURCES`. Each step logs to `logs/<step>.log`.

Each step compiles with `--jobs` jobs, by default one per core. libs-opal is built at the
same time as libs-gui, and GSPDFIcons as libs-back, as neither builds on the other and
much of a step is configure and linking, which use one core. The log says when each step is done and how long it took, and
gives a line a minute while one runs.

### Rebuilding

Running it again on a toolchain that is there only does the steps that changed; the log
says `unchanged` for the others. A step is done again when:

- its source changed: the contents of its folder, local edits included, or the commit of
  a source that is cloned;
- the public headers, makefiles or version of a library it builds on changed. Editing a
  `.m` file in libs-base rebuilds libs-base, not libs-gui;
- how the script builds it changed.

The sysroot step always looks for newer packages of the distribution, and unpacks only those.
The package is made again when anything in it was.

`--only STEP` does a step even if nothing changed, and `--from STEP` does it and all
after it. `--from sysroot` makes everything again. What a step installed before is removed
first, and put back if the step fails or is stopped, so the toolchain stays usable. A
toolchain from before this was added is built in full once.

## From Xcode

Xcode's own build system can build a target for Linux with a toolchain, without
ProjectCenter: a build setting picks the platform, **Build** compiles and links the
target with the toolchain's compiler, and **Archive** makes a Debian package of it.
Xcode can't be given a Linux platform or SDK, so the target stays a macOS one to
Xcode (`SDKROOT = macosx`, "My Mac" as destination), and the toolchain stands in for
the tools that make Mach-O. The `xcode` step of `make-toolchain.sh` installs them:

| In the toolchain | What it does |
| --- | --- |
| `bin/xcode-clang` | Xcode's `CC`, `LD` and `LDPLUSPLUS`. It turns Xcode's arguments for Apple's clang (`-target arm64-apple-macos…`, `-isysroot`, `-filelist`, ld64's `-Xlinker` options, `-framework`) into the toolchain clang's: its Linux target and sysroot, `gnustep-config`'s flags, ELF linking with lld, and GNUstep's libraries for Apple's frameworks (linked `--as-needed`, as Clang modules link frameworks on the Mac). It writes ld64's dependency info, which Xcode reads. |
| `xcode/bin/ibtool` | Xcode's `IBC_EXEC`. GNUstep loads XIBs, not the NIBArchive format of Apple's compiled nibs (which `ibtool` writes for any XIB with newer features, whatever the deployment target), so it copies each XIB into the bundle as it is, as ProjectCenter's builds do. Storyboards still go to Apple's `ibtool`. |
| `xcode/bin/actool` | Xcode's `ASSETCATALOG_EXEC`. GNUstep can't read `Assets.car`: it copies the catalogs' images into the bundle by their file names, and the app icon set's largest image as `<AppIcon>.png`, which becomes `CFBundleIconFile`, as ProjectCenter's builds do. |
| `xcode/bin/package` | Archive's packaging (below). |
| `xcode/include/TargetConditionals.h` | Apple's header, which Xcode projects include and GNUstep doesn't have. |
| `xcode/GNUstep.xcconfig` | The build settings that use them. |

For a toolchain made before, install them with `make-toolchain.sh --only xcode`.

### Setting up a target

1. Copy `GNUstep.xcconfig` from a toolchain's `xcode` folder into the project. Make it
   the target's configuration file (Project → Info → Configurations), or
   `#include "GNUstep.xcconfig"` from the one the target has.
2. In the target's Build Settings, set **`GNUSTEP_PLATFORM`** (User-Defined) to `Debian`.
   Empty, the target builds for the Mac as before. `GNUSTEP_ARCH` (`arm64` or `x86_64`,
   default this Mac's) picks the toolchain with it, `~/gnustep-toolchains/debian-trixie-arm64`
   for instance (`GNUSTEP_TOOLCHAIN_Debian_arm64` names another folder).
3. Sources only for the Mac go into **`GNUSTEP_EXCLUDED_SOURCE_FILE_NAMES`**, file
   names or patterns that the Linux build leaves out (Xcode's
   `EXCLUDED_SOURCE_FILE_NAMES`). The Mac build still compiles them.
4. A Run Script phase only for the Mac can end early for Linux:
   `[ -z "$GNUSTEP_TOOLCHAIN" ] || exit 0`.
5. For Archive, add a **Run Script** phase at the end, with **For install builds only**
   on, and `$(TARGET_BUILD_DIR)/$(EXECUTABLE_PATH)` and
   `$(TARGET_BUILD_DIR)/$(INFOPLIST_PATH)` as input files:

   ```sh
   if [ -n "$GNUSTEP_TOOLCHAIN" ]; then
     exec "$GNUSTEP_TOOLCHAIN/xcode/bin/package"
   fi
   ```

Then ⌘B builds the target's Linux binary, and Product → Archive puts
`<product>_<version>_<arch>.deb` into the archive's `Products` folder (Organizer → Show
in Finder). Neither can run it: that needs a Linux machine.

With `GNUSTEP_PLATFORM` set, the xcconfig changes only what the Linux build needs, and
for the Mac it keeps the project's own values (`$(inherited)`): the compiler, linker
and `ibtool`; one architecture (`EXCLUDED_ARCHS`, `ONLY_ACTIVE_ARCH = NO`); no Clang
modules (GNUstep has none for Apple's frameworks: `#import`, not `@import`); DWARF
in the binary instead of a dSYM, which `dsymutil` makes only from Mach-O; no code
signing or Apple's `strip`; and no script sandboxing, since packaging reads the
toolchain. A setting the target itself sets in its Build Settings still wins over the
xcconfig.

Frameworks that GNUstep has no counterpart for (WebKit, say) and frameworks built for
the Mac (a subproject's, such as Sparkle, which the setting doesn't reach) are not
linked: `xcode-clang` warns about each, and packaging leaves them out of the bundle.
The code that uses them has to be left out too (step 3).

EditGlyphData isn't set up this way: it has a target of its own for Linux, which
ProjectCenter builds without these settings.

### Archive

The Run Script phase does nothing for the Mac or for Build. For Archive (and
`xcodebuild install`) it turns Xcode's application bundle into a GNUstep one, as
ProjectCenter's Archive packages it: `<App>.app/<App>` (stripped with the toolchain's
`strip`), `Resources` from `Contents/Resources`, and `Resources/Info-gnustep.plist`
from the Info.plist. It installs it in `/usr/lib/GNUstep/Applications`, with GNUstep
inside the bundle (`GNUstep/run` starts it), a command in `/usr/bin` and a desktop
entry. The `Depends` come from the toolchain's `debian-depends`. Build settings:

- `GNUSTEP_PACKAGE_NAME`: default the product name in lower case.
- `GNUSTEP_INCLUDE_GNUSTEP`: `NO` leaves GNUstep out and depends on
  `projectcenter-gnustep`, the toolchain's package of it.
- `GNUSTEP_MAINTAINER`: default your name.

### Not yet

- Fedora: packaging makes Debian packages only, and Build with a Fedora toolchain
  hasn't been tried.
- Themes (GTK4Native): the application isn't linked with one; GNUstep uses its
  default theme, or the one in the `GSTheme` default.
- Swift: `SWIFT_EXEC` isn't set, so Swift files are compiled for the Mac.
- Asset catalogs: only raster images and the app icon; colours, symbols and data sets
  are left out.
- Frameworks the project builds for Linux are linked and packaged, but that hasn't
  been tried with one.
- The packages have not been run on Linux yet.

## Swift

**Make Toolchain…** installs Swift in every toolchain (`make-toolchain.sh --swift`),
since a toolchain serves all projects. It is Swift with Objective-C interop for GNUstep,
from the GNUstep Swift toolchain (below), so Swift files can `import AppKit`. Setting the
`GNUstepSwift` default to NO leaves Swift out. The defaults live in the same domain as `GNUstepSources`:
`org.gnustep.ProjectCenter` for ProjectCenter built with Xcode, `ProjectCenter` for the
GNUstep build.

### Stock Swift

With `GNUstepSwiftObjCInterop` set to NO (`make-toolchain.sh --no-swift-objc-interop`),
the toolchain gets stock Swift instead, which can't import AppKit:

```bash
defaults write org.gnustep.ProjectCenter GNUstepSwiftObjCInterop -bool NO
```

The compiler is this computer's `swiftc`: Xcode's on a Mac (`xcrun --find swiftc`),
else the one on the PATH, or `GNUstepSwiftCompiler`. The programs it compiles need
Swift's Linux runtime of the same Swift version, which the step takes from swift.org's
Debian 12 release of that version for the target's architecture (also for Fedora,
whose glibc is newer). It downloads the release once (about 1.1 GB, continued if
interrupted), checks it with swift.org's PGP keys (`gpg`: `brew install gnupg`), keeps
only what building for Linux needs (Swift's Linux libraries and modules and the headers,
about 250 MB) in
`~/gnustep-toolchains/swift/<version>-<platform>` for all toolchains, and removes the
download. `GNUstepSwiftResources` (`--swift-resources`) names another runtime's
`usr/lib/swift` instead. On Linux building for its own architecture, the compiler's
own runtime is used, and Swift is installed when a `swiftc` is found.

Xcode's compiler isn't the one swift.org's Linux release was built with, so it uses
only the modules that come with interface files: the standard library, concurrency,
`Glibc`, `Synchronization`, `Observation` and regular expressions. swift.org's own
`Foundation` and `Dispatch` for Linux can't be imported with it; a GNUstep application
uses GNUstep's Foundation, which Swift reaches through libs-swift's bridge. For
swift.org's Foundation, set `GNUstepSwiftCompiler` to the `swiftc` of swift.org's macOS
toolchain of the same release as the runtime.

The step installs `bin/swiftc` in the deployment toolchain and the target Swift
runtime in its sysroot's `/opt/gnustep/lib`. Where the runtime comes with
`swift-backtrace`, which prints the backtrace of a crashed Swift program, it goes into
`lib/libexec/swift/linux`, where the runtime looks for it, and **Include GNUstep** takes
it into the bundle. For stock Swift it also installs the `GNUstepSwift`
subclass bridge from [holzgestalt/libs-swift](https://github.com/holzgestalt/libs-swift):
the `libs-swift` checkout in `GNUstepSources` (or one named `Swift`, as before), which
is updated and listed with the other sources. Without one, the step clones libs-swift
into `GNUstepSources`, so it stays there for later runs; without a `GNUstepSources`
folder, it clones it for that build only.
Archive uses the installed compiler for Swift files in Xcode source phases. As in Xcode,
it compiles them first and writes their Objective-C interface to `<Module>-Swift.h`,
which the target's Objective-C files can import. With stock Swift that header holds only
`@_cdecl` functions; Swift classes and their `@objc` members appear in it only with the
interop compiler below. Swift files can import the project's framework targets
(`import GlyphsCore`): the build's `Headers/module.modulemap` has a module for each,
made of its umbrella header `<Module>.h`, or else of the headers its Headers phase makes
public. A framework's own `MODULEMAP_FILE` isn't used.
An existing GNUmakefile can use `$SWIFTC` from the toolchain's `GNUstep.sh`.

### Swift with Objective-C interop for GNUstep

Stock Swift has no Objective-C interop off Apple platforms: no `@objc`, no
`class MyButton: NSButton`, and no Swift classes in `<Module>-Swift.h`. The
[experimental GNUstep Swift branch](https://github.com/danjboyd/swift/tree/gnustep-swift)
adds it for libobjc2. Building it takes hours, so
[holzgestalt/gnustep-swift-toolchain](https://github.com/holzgestalt/gnustep-swift-toolchain)
builds it once per platform and publishes the archives as a release. It is the Swift
that `--swift` installs, unless `--no-swift-objc-interop`. Then:

- The Swift step uses the latest release, and downloads its archives once into
  `~/gnustep-toolchains/swift`: the compiler for this computer (`macos-arm64`, or
  `linux-<arch>` on Linux) and the Linux runtime for the target's processor. Each
  archive is checked against the release's `.sha256` file. A new release is picked
  up by the next run, which then rebuilds Swift and, if the release's libobjc2
  changed, GNUstep. `GNUstepSwiftCompiler` and `GNUstepSwiftResources` replace
  either archive.
- `GNUSTEP_SWIFT_TOOLCHAIN_RELEASE=gnustep-swift-<id>` pins a release instead.
  Offline, with `--no-fetch`, or while the latest release doesn't yet have an
  archive this run needs (`release.sh` adds them one build at a time), it uses the
  newest complete release already downloaded, with a warning. Older releases stay
  in `~/gnustep-toolchains/swift` until you delete them.
- GNUstep is built on the libobjc2 the runtime was built with (danjboyd's fork,
  from the `sources.conf` inside the runtime's archive), not on the `libobjc2` in
  `GNUstepSources`. Turning interop on or off therefore rebuilds all of GNUstep.
- libs-swift's bridge isn't used. The setup checks that the compiler can compile and
  link an AppKit subclass against the sysroot.
- The runtime links with the gnustep-base version it was built with
  (`usr/share/gnustep-swift/BUILD.txt` in its archive); the toolchain's libs-base
  has to have the same.

#### Foundation in Swift

After the Swift step, the **swift-foundation** step makes `import Foundation` and
`import AppKit` in Swift look as they do on macOS: `Bundle(for:)`, `Bundle.main`,
`FileManager.default`, `String` and `[String]` where Objective-C has `NSString *` and
`NSArray *`, `URL`, `Data`, `Date` and the JSON coders. It needs the interop compiler.
It installs, into `sysroot/opt/gnustep/lib/swift/linux` (where the `swiftc` wrapper
looks) and `lib`:

- `ObjectiveC` (`libswiftObjectiveC.so`): `ObjCBool` and `Selector`, which `BOOL` and
  `SEL` import as. Without it, `BOOL` is `UInt8`.
- `FoundationEssentials` (`libFoundationEssentials.so`): swift-foundation's value types,
  built with swift-collections at the commits pinned in `make-toolchain.sh`
  (`SWIFT_FOUNDATION_COMMIT`), those of the compiler's Swift.
- `Foundation` (`libswiftFoundation.so`): libs-base's overlay, from `libs-base/Swift` in
  `GNUstepSources`. It bridges the classes to `String`, `Array`, `Dictionary`, `Set`,
  `URL`, `Data`, `Date`, `UUID` and the number types, adds the properties Apple has where
  GNUstep has methods, and exports FoundationEssentials' value types by name.

libs-base installs `Foundation/module.modulemap` and `Foundation/Foundation.apinotes`,
which give GNUstep's classes, methods, constants and functions Apple's Swift names, types
and nullability. `libs-base/Swift/generate-foundation-overlay.py` makes the API notes and
the overlay's properties from Apple's SDK (needs Xcode) and an existing toolchain:

```bash
python3 ~/Code/gnuStep/libs-base/Swift/generate-foundation-overlay.py \
  --toolchain ~/gnustep-toolchains/debian-trixie-arm64
```

What it can't map (a type GNUstep or FoundationEssentials doesn't have, such as
`CharacterSet` or `URLRequest`) is listed with the reason in
`Swift/Foundation/excluded-properties.txt`. AppKit has no API notes yet: `NSView(frame:)`
is optional, and AppKit's options and enums aren't Swift ones.

`GNUSTEP_SWIFT_TOOLCHAIN_URL` replaces the release's address, for example with a
`file://` folder of archives built by `build.sh` and not yet published. It needs
`GNUSTEP_SWIFT_TOOLCHAIN_RELEASE`, the release they are of.

A release needs the compiler for this computer and the Linux runtime for the
target. `gnustep-swift-ab816b0393` has the `linux-aarch64` archive so far; on the Mac,
interop works once its `macos-arm64` compiler is added (`build.sh --release latest` and
`release.sh` on a Mac). Until then the Swift step stops with an error naming the
missing archive, and names `--no-swift-objc-interop`.

To add Swift to an existing toolchain and regenerate its runtime package:

```bash
Framework/Resources/make-toolchain.sh --from swift --swift --sources ~/Code/gnuStep
```

The command also accepts `--swift-compiler`, `--swift-resources` and
`--no-swift-objc-interop`. Use
`--only swift` to install Swift without regenerating the runtime package.

## Source updates

Each run starts from up-to-date sources. The folders in `--sources` that are git
checkouts are updated first, as `build-gnustep.sh` updates them: each one fetches all its
remotes and fast-forwards its branch to the branch it tracks (libs-gui's
`focused-history` to `holzgestalt/focused-history`, say). A checkout with local changes
(not counting untracked files), on a branch that tracks none, or with commits its tracked
branch hasn't is only fetched and is built as it is. The build log says so with a
`warning:` line. `--no-fetch` builds them as they are. Sources missing from `--sources`
are cloned new on every run from their default branch: libdispatch from swiftlang, and
GTK4Native from `github.com/holzgestalt/GTK4Native` unless a `gtk4native*` folder is in
`--sources`. So what is built of those is what is pushed. The `== sources` part of the
build log lists every source with where it comes from and its commit. The sysroot step
gets the distribution's current packages, downloading only the ones that changed.

## What it does

1. **sysroot**: downloads the development packages that GNUstep, Opal and GTK4Native build
   against, and everything they depend on.
   - Debian (`debian-sysroot.py`): the `-dev` packages, from deb.debian.org. Each
     package is checked against the SHA-256 sums in the release's `Packages` index.
     That index is checked against `InRelease`, fetched over HTTPS; its GPG signature
     is not checked.
   - Fedora (`fedora-sysroot.py`): the `-devel` packages, and `gcc` for its start files
     and libgcc, from dl.fedoraproject.org: the release's repository and its updates,
     the newer version of a package in both. Each package is checked against the
     SHA-256 sums in the repositories' primary index, which is checked against
     `repomd.xml`, fetched over HTTPS; its signature is not checked. The script reads
     RPM files itself (their zstd cpio payload, with Python 3.14's `compression.zstd`
     or the `zstd` tool), so it needs no `rpm2cpio`. It connects to IPv4 addresses
     first: an IPv6 address without a route would hold every download up.
   - The packages are unpacked into `sysroot/`, leaving out programs and
     documentation, and absolute links are made relative.
   - `packages.txt` lists the versions, and `files.tsv` which package each file came
     from.
2. **wrappers**: `bin/clang` and `bin/clang++` are LLVM's clang for the target with
   `--sysroot` and lld. They also map `/opt/gnustep` paths into the sysroot, because
   gnustep-make and `gnustep-config` name GNUstep where it will be on the target.
   - `bin/pkg-config` looks only in the sysroot.
   - `bin/gnustep-config` is the target's own.
   - `ar` and the other binutils are LLVM's, and `make` is GNU make 4.
   - `bin/plmerge` and `bin/pl2link` (`plmerge.py`) stand in for libs-base's tools,
     which gnustep-make runs for bundles and applications and which can't run here.
3. **libdispatch**: swift-corelibs-libdispatch, which Debian doesn't package and
   GTK4Native's Xcode SDK needs. Its `libBlocksRuntime` is the only blocks runtime:
   libobjc2 is built with `EMBEDDED_BLOCKS_RUNTIME=OFF`.
4. **libobjc2, tools-make, libs-base, libs-corebase, libs-gui, libs-opal, libs-back, gspdficons, libs-quartzcore, theme**:
   built with clang, library combo `ng-gnu-gnu`, and the fhs layout in
   `/opt/gnustep`, then installed into the sysroot with `DESTDIR`.
   - libs-gui is configured with `--disable-poppler`: poppler is GPL, and the
     sysroot has it. Without it, libs-gui loads `libGSPDFIcons` from its own folder
     at run time, and its image rep draws PDF icons (shapes, gradients,
     transparency, small images; no text). The gspdficons step builds
     [GSPDFIcons](https://github.com/holzgestalt/GSPDFIcons) from `--sources`, or a
     clone, and installs it next to `libgnustep-gui`, so the runtime package and an
     application's bundled GNUstep carry it. GSPDFIcons links libs-gui, so libs-gui
     can't link it.
   - Opal installs its Core Graphics headers and `libopal` alongside GNUstep's
     Cairo backend. Linux targets that use Core Graphics can include
     `<CoreGraphics/CoreGraphics.h>` and link with `-lopal`. ProjectCenter
     maps an Xcode target's `CoreGraphics.framework` link entry to `-lopal`.
     Pass contexts created by Opal to its `CGContext` functions.
   - Without a `libs-opal` checkout in `--sources`, the toolchain clones the
     default branch of `holzgestalt/libs-opal`, which includes
     `CGContextDrawConicGradient`.
   - To add Opal to an existing cross toolchain, run `--only sysroot`,
     `--only libs-corebase`, `--only libs-opal`, and `--only package` in order
     with the same destination, distribution and architecture options.
   - QuartzCore is built from the latest holzgestalt/libs-quartzcore, or the
     local checkout like the other libraries. The toolchain applies its bundled
     Linux patch to its copy of the sources and installs the headers and
     `libQuartzCore`. ProjectCenter maps `QuartzCore.framework` and
     `OpenGL.framework` to `-lQuartzCore` and `-lGL`. On GNUstep,
     `CAOffscreenContext` owns a resizable Mesa EGL surface for offscreen use
     with `CARenderer`.
     Delegate-drawn layers use Opal's native Cairo bitmap layout for texture
     uploads, avoiding a full RGBA conversion on redraw.
   - To add QuartzCore to a cross toolchain that already has CoreBase, GUI and Opal,
     run `--only sysroot`, `--only libs-quartzcore`, then `--only package`
     with the same destination, distribution and architecture options.
   - The theme step builds GTK4Native (`--no-theme` leaves it out), then each
     `--theme SOURCE`: a folder, built as it is, or a git URL, cloned. ProjectCenter
     passes the `GNUstepThemes` user default. Before it builds a theme, the step
     adds the packages its GNUmakefile lists for the distribution
     (`GNUSTEP_THEME_DEBIAN_PACKAGES`, `GNUSTEP_THEME_FEDORA_PACKAGES`; GTK4Adwaita
     needs libadwaita) to the sysroot, and builds the libs-back backends it
     lists as `GNUSTEP_THEME_BACKENDS` (GTK4Adwaita and GTK4Wayland: `wayland`,
     `libgnustep-wayland-<version>.bundle`) from libs-back's sources. Their `gnustep-theme-<Name>.pc` end
     up in `sysroot/opt/gnustep/lib/pkgconfig`, where the Deployment's Theme menu
     and `pc-xcode-build.py` find them. `--only theme` adds themes to a toolchain
     that is there; **Install in Toolchain** in ProjectCenter's Themes window
     runs it with the toolchain's options.
   - libs-base can't run its configure tests on the target. `libs-base-cross.config`
     gives the answers a native configure gets on Debian with libobjc2.
5. **package**: `packages/projectcenter-gnustep_<version>_<arch>.deb` (or
   `projectcenter-gnustep-<version>-1.<arch>.rpm`), the runtime package for
   applications archived with **Include GNUstep** off. Its
   `Depends` come from the sysroot, via `debian-depends.py`. The RPM lists its
   `Requires` (as rpm's soname capabilities, `libgtk-4.so.1()(64bit)`) and the
   `Provides` of GNUstep's libraries itself: Homebrew's rpmbuild has no ELF reader, so
   it finds none.

`GNUstep.sh` in the folder sets up a cross build: compilers, `pkg-config`, the target's
gnustep-make. Archive sources it, then builds with `pc-xcode-build.py`. On a Mac,
`ldd` and `dpkg -S` can't answer, and rpmbuild finds no ELF dependencies, so Archive
takes the application package's `Depends` from `bin/debian-depends` and an RPM's
`Requires` from `bin/rpm-requires`. It makes RPMs with `rpmbuild --target <arch>-linux`,
so they are for Linux, not for the Mac, and in the v4 format (`_rpmformat 4`): Homebrew's
rpm 6 writes v6 packages by default, which Fedora's Software can't open. rpmbuild's tree
is a temporary folder, as its own `rm` of it fails when Finder writes into it. With **Include GNUstep** (the default), the
sysroot's GNUstep goes inside the application's bundle; otherwise Archive puts
`projectcenter-gnustep` next to the package, as it does for container builds.

Tried on a Mac (Apple silicon, Homebrew LLVM 23): EditGlyphData with GTK4Native
archived to a 10 MB `editglyphdata_1.0_arm64.deb` with GNUstep inside, 40 MB
installed. Every library the application and GNUstep need is either in the package
or in a Debian package of its `Depends`. Not yet installed on a Debian machine.

Fedora 45 aarch64, on the same Mac: the sysroot is 272 packages (154 MB downloaded,
370 MB unpacked). EditGlyphData archived to an 11 MB `editglyphdata-1.0-1.aarch64.rpm`
with GNUstep inside, whose `Requires` are Fedora's libraries (`libgtk-4.so.1()(64bit)`
and so on) and `/bin/sh`. With Include GNUstep off it is 1 MB and requires
`projectcenter-gnustep`, which goes next to it. Not yet installed on a Fedora machine.
libs-gui gets `ICU_LIBS` named, as Fedora's `icu-i18n.pc` names `icu-uc` only privately
and libs-gui uses both.

The wrapper keeps `-Wincompatible-pointer-types` a warning. Newer clang makes it an
error, while Debian's clang 19 warns. EditGlyphData needs that: it assigns
`-makeViewWithIdentifier:owner:`'s `NSView *` to an `NSTableCellView *`.

## Limits

- The packages are built, not run: smoke-testing the application still needs a Debian
  computer of that architecture.
- libdispatch is built from its main branch, and the other sources are taken as they
  are in `--sources`. Pin them there for a reproducible toolchain.
- The optional libs-base and libs-gui features that the container has and the sysroot
  leaves out are Avahi (NSNetServices), Aspell (spell checking) and CUPS (printing).
- Archive was tried with `pc-xcode-build.py` builds (EditGlyphData). GNUmakefile builds
  work with the toolchain's `GNUstep.sh` too: ProjectCenter itself (framework, application
  and modules) cross-builds with `make`.
