# ProjectCenter

This is the schriftgestalt fork of GNUstep's ProjectCenter IDE. It turns ProjectCenter into an
Xcode-like IDE for Cocoa projects on GNUstep, and makes ProjectCenter itself buildable with Xcode on macOS.

## Goals

1. **Xcode projects on GNUstep.** Open `.xcodeproj` bundles directly and work on them as in Xcode:
   navigator with Xcode's groups, jump bar, toolbar, bottom area, inspector, integrated gdb debugger,
   and a visual XIB editor. Xcode metadata stays read-only, except for the values of the project
   editor's General pane, which `PCXcodeProject` changes one line at a time. Builds go through an
   existing GNUmakefile or `GNUstep/ProjectCenter.plist`. See `XcodeProjects.md` for the user-facing
   behaviour. The main test project is EditGlyphData, with the GTK4Native theme.
2. **ProjectCenter on macOS.** Build and run ProjectCenter itself from `ProjectCenter.xcodeproj`
   against Cocoa, from the same sources as the GNUstep build.
   - Status: builds and runs. Preferences load from the module bundles, and `.xcodeproj` projects open
     in the Xcode-style window with the navigator. On macOS, Build uses `xcodebuild` and Run starts
     the product from DerivedData (`PCXcodeProject`); there is no debugger, as the debugger module
     needs gdb. The toolbar's scheme, destination and configuration popups (`PCProjectWindow`)
     choose the `xcodebuild` arguments; `PCXcodeProject` reads the schemes and keeps the choice
     in the user defaults. Where GNUstep is installed, the destination **My Mac (GNUstep)**
     builds with `make` in the environment of `GNUstep.sh` and runs the GNUstep build, with the
     theme. The installation is the one chosen in Preferences → Miscellaneous (the user default
     `GNUstepInstallation`, `+[PCXcodeProject GNUstepMakefiles]`), else the one found. No GNUstep
     is installed on the development Mac (the sources are in `~/Code/gnuStep`, unbuilt), so it was
     only tried with a stand-in.
   - Interfaces: XIBs only, in both builds. They were converted once from `.gorm` files (kept in
     `Tests/Gorm` as test data); embedded unnamed images and GNUstep theme images (`common_ret`)
     were not converted. Loading them in the GNUstep build has not been tried yet.
   - Not yet checked on macOS: the editor beyond opening files and most panels. The XIB editor
     was tried on a copy of `Info.xib` (adding, connecting, editing, undo, saving).
3. **Stay a GNUstep application.** The GNUmakefile build and the GNUstep CI must keep working.
   Changes for macOS must not break or degrade the GNUstep version.

## Building

- **macOS:** open `ProjectCenter.xcodeproj`. There are two schemes:
  - `ProjectCenter` builds the framework, the 14 module bundles and the app.
  - `XcodeProjectTests` builds a Foundation-only test tool.
  - The app scheme compiles `GSTabBar.m` directly from the GNUstep `libs-gui`
    checkout against Cocoa. Set the Xcode project build setting
    `GNUSTEP_GUI_SOURCE_ROOT` to that checkout if it is somewhere other than
    `../../gnuStep/libs-gui` relative to the ProjectCenter repository.
  - The app icon is `Images/ProjectCenter.icns`, made once with `sips` and `iconutil` from
    `Images/ProjectCenterx4.tiff`, a 192 px upscale of the GNUstep icon `Images/ProjectCenter.tiff`.
    It holds sizes up to 128 px; macOS scales up for larger ones. `Resources/Info-macOS.plist` holds the Info.plist keys that Xcode
    doesn't generate, including the project document types that Open Recent needs. On Cocoa,
    `PCDocumentController` (`PCProjectDocument.m`) sends recent projects to `-application:openFile:`.
- **GNUstep:** run `make && make install` with the GNUstep environment loaded.
  - The workspace scripts in `XcodeProjects.md` (`scripts/build-projectcenter.sh`,
    `scripts/test-projectcenter-xcode.sh [--integration]`, `scripts/test-projectcenter-interface.sh`)
    run from the workspace root, outside this repository.
  - CI is `.github/workflows/main.yml` (GNUstep on Ubuntu).

## Layout

- `*.m`, `Headers/*.h`: the application (menus, preferences, app controller).
- `Framework/`, `Headers/ProjectCenter/`, `Headers/Protocols/`: ProjectCenter.framework, which holds
  the project model, project window, navigator, builder, launcher and Xcode project reader
  (`PCXcodeProject`, `PCXcodeProjectEditor`, `PCNavigators`, `PCInterfaceEditor`).
  `PCDeployment` (Foundation only) holds the Deployment, kept as build settings of the targets
  (a Mac target's `ARCHS`; a GNUstep target, `SDKROOT = gnustep`, or a Mac application has
  `GNUSTEP_DISTRIBUTIONS` and `GNUSTEP_<KIND>_<SETTING>`, and a Mac application its Linux
  architectures in `GNUSTEP_ARCHS`, see `PCDeployment.h`). A Mac application is cross built for
  Linux as it is: it needs no second target. A deployment is a `PCDeployment` object: a
  `PCPackageKind` (the registry of package kinds, their forms and build settings) and its
  settings. A target is a `PCXcodeTarget`, whose SDK (how it is built) is not where its packages
  run. Their words are typed constants in `PCDeploymentTypes.h` (`PCTargetSDK`,
  `PCOperatingSystem`, `PCPackageFormat`, `PCBuildMethod`, `PCDeploymentSetting`): use them, not
  string literals. `PCDeployment` also writes the shell scripts that
  Archive (`PCProjectBuilder`) runs:
  `build/Deployment/archive.sh`, which builds and packages each platform natively, with a cross
  toolchain's `GNUstep.sh` or in a Docker/Podman container, with ProjectCenter's compiler
  (`Framework/Resources/pc-xcode-build.py`) or the target's build script. Container builds use
  ProjectCenter's image, made on demand from `Framework/Resources/GNUstep-image.Dockerfile` and
  `gnustep-image.sh` (GNUstep with clang and libobjc2 in `/opt/gnustep`, as its own package).
  `XcodeProjectTests` runs the scripts with a stand-in toolchain and a stand-in `docker`. The real
  container run is not done yet: this Mac is a virtual machine on an M1 without nested
  virtualization, so Colima can't start; `Tests/ArchiveDemo` and its `check-packages.sh` are for
  that run. Without Docker, **Toolchains…** in the app menu
  (`PCToolchainWindowController`) makes a Cross Toolchain with
  `Framework/Resources/make-toolchain.sh` for Debian or Fedora on the Mac (`CrossToolchain.md`): a sysroot from
  the distribution's packages (`debian-sysroot.py`, `fedora-sysroot.py`), and GNUstep, libdispatch and
  GTK4Native cross built into it, in `~/gnustep-toolchains/`. `PCToolchain`
  discovers installations and the toolbar can use one for Build and Clean.
  **Themes…** (`PCThemesWindowController`) edits the `GNUstepThemes` user default and
  runs the theme step (`--only theme`) on a toolchain; both windows run the script with
  `PCScriptRunner`.
  EditGlyphData archives to a
  `.deb` or an RPM with it; running the packages needs a Debian or Fedora machine. Linux packages carry the
  GNUstep they were built with inside the bundle (**Include GNUstep**, `<App>.app/GNUstep`,
  started by `GNUstep/run`), unless that is turned off. The XIB editor's
  model is `PCInterfaceDocument` (Foundation only): every edit changes only its own XML, and an
  unchanged XIB is written back byte for byte (`XcodeProjectTests` checks every `.xib`).
  `PCInterfaceInspector` is the editor's Xcode-style inspector, and `PCInterfaceRendering` draws
  the canvas with the cells of the active theme.
- `Modules/`: bundles loaded at runtime, which are project types (`.project`), the editor
  (`.editor`), the parser (`.parser`), the debugger (`.debugger`) and preference panes
  (`.preferences`).
- `Tests/`: `XcodeProjectTests.m` (Foundation only). The other tests are GNUstep and Xvfb
  integration tests.

## Conventions

- **Interfaces:** ProjectCenter uses only `.xib` files, which both builds install; edit them in
  Xcode or in ProjectCenter's XIB editor. Don't add `.gorm` files. The only `.gorm` left is
  `Modules/Projects/Application/Resources/Main.gorm`, the template copied into new GNUstep
  application projects. `Tests/Gorm` holds ProjectCenter's former `.gorm` interfaces as test data
  for `PCGormArchive`, which converts (**Edit → Convert → To XIB...**) and edits the `.gorm` files
  of other projects: it must keep writing unchanged archives back byte for byte
  (`XcodeProjectTests` checks every `.gorm`). See `Tools/gorm2xib/README.md`.
  New interfaces (the ones made after the move) use
  Auto Layout constraints; views inside scroll views (tables, forms, the canvas) and the split
  view's panes keep autoresizing masks. They were only tried on macOS:
  - `Framework/English.lproj/ProjectEditor.xib`, the Xcode project editor
    (`PCXcodeProjectEditor`). Its General pane has fixed forms for the project and a target,
    which the code fills from `-generalRows`. The target list's starting width is set in code
    (`-_placeDivider:`): a width constraint on a split view pane pulls the divider back after a drag.
    Its Deployment tab (`PCDeploymentEditor`) shows the selected target's: macOS's
    Architectures, then the Linux distributions of an application or a GNUstep target; the selected one's form is built in code
    from the sections of its `PCPackageKind`.
  - `Framework/English.lproj/InterfaceEditor.xib`, the XIB editor (`PCInterfaceEditor`): the
    object outline, canvas, inspector panes, Connections controls and object library. The
    inspector's Identity, Attributes and Size forms are built for the selection from the
    property tables in `PCInterfaceInspector.m`, and the outline's row view in code.
- **Keep both build systems in sync.** The GNUmakefiles define what each target contains. When adding
  or removing a source or resource, update the GNUmakefile and `ProjectCenter.xcodeproj` together.
- **Portability:**
  - Prefer APIs that exist on both platforms.
  - Put GNUstep-only code behind `#ifdef GNUSTEP`.
  - Cocoa stand-ins for GNUstep conveniences live in `Headers/ProjectCenter/PCCompat.h` and
    `Framework/PCCompat.m`, inside `#ifndef GNUSTEP`. Examples are the `RETAIN`/`RELEASE`/`ASSIGN`
    macros, `_()`, `NSDebugLog` and `-[NSFont widthOfString:]`.
  - `PCCompat.h` is the Xcode prefix header and is imported by `PCDefines.h`.
- **Memory:** manual retain/release, no ARC.
- **Formatting:** two spaces, no tabs, laid out as Xcode's Re-Indent does: braces on their own line
  at the level of their statement, and message keywords aligned on their colons. Match the
  surrounding code.
- **New files** carry the GPL header used by the existing sources.
- **Don't commit** `build.log`, `.DS_Store` or `xcuserdata`.
