#!/bin/sh
#
# make-toolchain.sh: makes a GNUstep cross toolchain for Debian or Fedora on
# this computer (a Mac or a Linux machine), without Docker, a virtual machine
# or root. ProjectCenter's Toolchains window runs it. Build can use the
# installation as a cross-build destination. Archive
# then builds a Linux target with it when its Build is Cross Toolchain and
# its Toolchain is the folder this makes (see CrossToolchain.md).
#
#   make-toolchain.sh [options] [FOLDER]
#     FOLDER            default: ~/gnustep-toolchains/<distribution>-<release>-<arch>
#     --distribution D  debian (default) or fedora
#     --arch ARCH       arm64 (default) or amd64; Fedora's names, aarch64 and
#                       x86_64, are the same
#     --release NAME    the release, default trixie for Debian, 45 for Fedora
#     --sources DIR     GNUstep sources to build (libdispatch, libobjc2,
#                       tools-make, libs-base, libs-corebase, libs-gui,
#                       libs-back, libs-opal, libs-quartzcore, GSPDFIcons
#                       and a gtk4native* theme),
#                       default $GNUSTEP_SOURCES; the
#                       missing ones (all, without a folder) are cloned,
#                       from holzgestalt where it has a fork; with Swift,
#                       libs-swift is cloned into DIR, to be kept
#     --no-fetch        build the sources in --sources as they are: without
#                       it, each one that is a git checkout first fetches
#                       its remotes and fast-forwards its branch (not one
#                       with local changes, which is built as it is); the
#                       others are cloned new each time
#     --no-theme        leave GTK4Native out
#     --theme SOURCE    another theme to build into the toolchain, besides
#                       GTK4Native: a folder (built as it is) or a git URL
#                       (cloned); repeat it for more. ProjectCenter passes
#                       the GNUstepThemes user default
#     --swift           install Swift with Objective-C interop for GNUstep
#                       (import AppKit, class MyView: NSView, @objc): the
#                       compiler and Linux runtime of the GNUstep Swift
#                       toolchain (holzgestalt/gnustep-swift-toolchain), its
#                       latest release (or GNUSTEP_SWIFT_TOOLCHAIN_RELEASE),
#                       downloaded once into the toolchains' folder, and
#                       GNUstep built on the libobjc2 its runtime was built
#                       with
#     --swift-compiler PATH  install Swift using this host swiftc
#     --swift-resources DIR  matching target Linux usr/lib/swift directory
#                       (instead of the download)
#     --no-swift-objc-interop  install stock Swift instead, without
#                       Objective-C interop: this computer's swiftc (Xcode's
#                       on a Mac) with swift.org's Linux runtime of its
#                       version, downloaded once (about 1.1 GB) into the
#                       toolchains' folder, swift/<version>-<platform>, and
#                       checked with swift.org's PGP key (needs gpg: brew
#                       install gnupg), and libs-swift's bridge
#     --swift-objc-interop  same as --swift (the default kind of Swift)
#     --from STEP       do a step and all after it: sysroot, wrappers, libdispatch,
#                       libobjc2, tools-make, libs-base, libs-corebase,
#                       libs-gui, libs-opal, libs-back, gspdficons,
#                       libs-quartzcore, theme,
#                       swift, swift-foundation, xcode, package (the earlier
#                       ones must have been done);
#                       --from sysroot makes everything again
#     --only STEP       do only that step
#     --jobs N          parallel jobs of each step (libs-opal is built at
#                       the same time as libs-gui, GSPDFIcons as libs-back)
#
# Without --from or --only, only the steps are done whose sources (or recipe
# here) changed since the last run, and those that build on them if their
# headers changed.
#
# FOLDER then holds:
#   sysroot/          the distribution's libraries and headers
#                     (debian-sysroot.py, fedora-sysroot.py) and GNUstep
#                     built for it in sysroot/opt/gnustep
#   bin/              clang, clang++, pkg-config, gnustep-config, ar, ...
#                     for the target, and GNU make as make
#   GNUstep.sh        the toolchain's environment: what ProjectCenter's
#                     Toolchain setting names (its folder)
#   packages/         projectcenter-gnustep_<version>_<arch>.deb (or
#                     projectcenter-gnustep-<version>-1.<arch>.rpm), GNUstep
#                     for the target's computers, which an application's
#                     package without Include GNUstep depends on
#   logs/             a log for each step
#
# The host needs clang and lld (LLVM's, not Apple's: brew install llvm lld),
# GNU make 4 (brew install make), CMake, pkgconf, Python 3, and dpkg-deb
# for Debian (brew install dpkg) or rpmbuild for Fedora (brew install rpm).
# GNUstep is built as gnustep-image.sh builds it for the container: clang,
# libobjc2, library combo ng-gnu-gnu, fhs layout in /opt/gnustep, so the
# runtime package uses the same layout.
#
# This file is part of GNUstep ProjectCenter.
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.

set -eu

# ProjectCenter runs this with an application's PATH, which has no Homebrew.
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin"
export PATH

HERE="$(cd "$(dirname "$0")" && pwd)"
DISTRIBUTION=debian
ARCH=arm64
RELEASE=""
SOURCES="${GNUSTEP_SOURCES:-}"
THEME=1
THEME_SOURCES=""
SWIFT=${GNUSTEP_SWIFT:-no}
SWIFT_COMPILER="${GNUSTEP_SWIFTC:-}"
SWIFT_RESOURCES="${GNUSTEP_SWIFT_RESOURCES:-}"
# yes, no, or auto: yes whenever Swift is installed.
SWIFT_OBJC_INTEROP=${GNUSTEP_SWIFT_OBJC_INTEROP:-auto}
FETCH=1
FROM=sysroot
ONLY=""
# --from and --only do their steps also when nothing changed.
FORCE=0
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)"
DEST=""
PREFIX=/opt/gnustep

while [ $# -gt 0 ]; do
  case "$1" in
    --distribution) DISTRIBUTION="$2"; shift 2 ;;
    --arch) ARCH="$2"; shift 2 ;;
    --release) RELEASE="$2"; shift 2 ;;
    --sources) SOURCES="$2"; shift 2 ;;
    --no-theme) THEME=0; shift ;;
    --theme) THEME_SOURCES="$THEME_SOURCES
$2"; shift 2 ;;
    --swift) SWIFT=yes; shift ;;
    --swift-compiler) SWIFT_COMPILER="$2"; shift 2 ;;
    --swift-resources) SWIFT_RESOURCES="$2"; shift 2 ;;
    --swift-objc-interop) SWIFT=yes; SWIFT_OBJC_INTEROP=yes; shift ;;
    --no-swift-objc-interop) SWIFT_OBJC_INTEROP=no; shift ;;
    --no-fetch) FETCH=0; shift ;;
    --from) FROM="$2"; FORCE=1; shift 2 ;;
    --only) FROM="$2"; ONLY="$2"; FORCE=1; shift 2 ;;
    --jobs) JOBS="$2"; shift 2 ;;
    -h|--help) sed -n '2,/^# The host needs/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    -*) echo "Unknown option $1 (see --help)" >&2; exit 2 ;;
    *) DEST="$1"; shift ;;
  esac
done

case "$ARCH" in
  arm64|aarch64) PROCESSOR=aarch64 ;;
  amd64|x86_64) PROCESSOR=x86_64 ;;
  *) echo "error: --arch is arm64 or amd64, not $ARCH" >&2; exit 2 ;;
esac
# The distribution's names: its release, architecture, target triple (the
# folder of GCC's files) and library folder.
case "$DISTRIBUTION" in
  debian)
    TITLE=Debian
    RELEASE="${RELEASE:-trixie}"
    case "$PROCESSOR" in aarch64) ARCH=arm64 ;; *) ARCH=amd64 ;; esac
    TRIPLE="$PROCESSOR-linux-gnu"
    LIBDIR="/usr/lib/$TRIPLE"
    ;;
  fedora)
    TITLE=Fedora
    RELEASE="${RELEASE:-45}"
    ARCH="$PROCESSOR"
    TRIPLE="$PROCESSOR-redhat-linux"
    LIBDIR=/usr/lib64
    ;;
  *) echo "error: --distribution is debian or fedora, not $DISTRIBUTION" >&2; exit 2 ;;
esac
DEST="${DEST:-$HOME/gnustep-toolchains/$DISTRIBUTION-$RELEASE-$ARCH}"
mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd)"
SYSROOT="$DEST/sysroot"
WORK="$DEST/build"
# Swift's Linux runtimes, shared by the toolchains in the same folder.
SWIFT_CACHE="${GNUSTEP_SWIFT_CACHE:-$(dirname "$DEST")/swift}"
LOGS="$DEST/logs"
# What each step was last done with (see fingerprint). In the sysroot, so
# that it goes when the sysroot is deleted.
STATE="$SYSROOT/.steps"
mkdir -p "$WORK" "$LOGS" "$DEST/bin" "$STATE"

# --- Host tools -------------------------------------------------------------

tool() {
  for candidate in "$@"; do
    if [ -x "$candidate" ]; then echo "$candidate"; return 0; fi
    if command -v "$candidate" >/dev/null 2>&1; then command -v "$candidate"; return 0; fi
  done
  return 1
}
find_host_tools() {
  BREW="$(brew --prefix 2>/dev/null || echo /opt/homebrew)"
  CLANG="$(tool "$BREW/opt/llvm/bin/clang" clang-21 clang-20 clang-19 clang)" || { echo "error: no clang (brew install llvm)" >&2; exit 1; }
  LLVM_BIN="$(dirname "$CLANG")"
  LLD="$(tool "$BREW/opt/lld/bin/ld.lld" "$LLVM_BIN/ld.lld" ld.lld)" || { echo "error: no ld.lld (brew install lld)" >&2; exit 1; }
  GMAKE="$(tool "$BREW/opt/make/bin/gmake" gmake)" || GMAKE="$(command -v make)"
  "$GMAKE" --version | head -n 1 | grep -q 'GNU Make [4-9]' || { echo "error: GNU make 4 is needed (brew install make)" >&2; exit 1; }
  PKGCONF="$(tool "$BREW/bin/pkgconf" pkgconf pkg-config)" || { echo "error: no pkgconf (brew install pkgconf)" >&2; exit 1; }
  [ -x "$LLVM_BIN/llvm-ar" ] || { echo "error: no llvm-ar next to $CLANG (brew install llvm)" >&2; exit 1; }
  case "$("$CLANG" --version | head -n 1)" in
    Apple*) echo "error: $CLANG is Apple's clang; use LLVM's (brew install llvm)" >&2; exit 1 ;;
  esac
}
case "$FROM" in swift|package) ;; *) find_host_tools ;; esac
if [ "$ONLY" != swift ]; then
  if [ "$DISTRIBUTION" = debian ]; then
    command -v dpkg-deb >/dev/null 2>&1 || { echo "error: no dpkg-deb (brew install dpkg)" >&2; exit 1; }
  else
    command -v rpmbuild >/dev/null 2>&1 || { echo "error: no rpmbuild (brew install rpm)" >&2; exit 1; }
  fi
fi

# --- Steps ------------------------------------------------------------------

STEPS="sysroot wrappers libdispatch libobjc2 tools-make libs-base libs-corebase libs-gui libs-opal libs-back gspdficons libs-quartzcore theme swift swift-foundation xcode package"
case " $STEPS " in *" $FROM "*) ;; *) echo "error: no step $FROM ($STEPS)" >&2; exit 2 ;; esac

# A process and everything it started.
kill_tree() {
  for grandchild in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$grandchild"; done
  kill "$1" 2>/dev/null || true
}

# Moves the files a step installed the last time, if that is known, from one
# folder to another. A file in a folder that has become a link since (one a
# later step installed, as QuartzCore's include/QuartzCore) is no longer the
# step's: it is left where it is.
move_installed() {
  [ -f "$STATE/$1.files" ] || return 0
  python3 -I - "$STATE/$1.files" "$2" "$3" <<'PYTHON'
import os
import sys

listing, source, target = sys.argv[1:]


def through_link(root, name):
    path = root
    for part in os.path.normpath(name).split(os.sep)[:-1]:
        path = os.path.join(path, part)
        if os.path.islink(path):
            return True
    return False


with open(listing) as lines:
    for name in lines.read().splitlines():
        if through_link(source, name) or through_link(target, name):
            continue
        if os.path.lexists(os.path.join(source, name)):
            os.renames(os.path.join(source, name), os.path.join(target, name))
PYTHON
}

# Whether a step is looked at: not before --from, and only --only's.
started=0
step_wanted() {
  if [ "$started" = 0 ] && [ "$1" != "$FROM" ]; then echo "== $1: done before"; return 1; fi
  if [ -n "$ONLY" ] && [ "$1" != "$ONLY" ]; then return 1; fi
  started=1
}

# Runs a step with its output in its log, unless it comes before --from or
# nothing it is made from changed since it was last done.
step() {
  step_wanted "$1" || return 0
  run_step "$@"
}

# Runs steps that don't build on each other at the same time, each given as
# NAME:FUNCTION: much of a step is configure and linking, which use one core.
# It returns when all of them have ended, and fails if one of them failed.
steps() {
  pids=""
  for pair; do
    step_wanted "${pair%%:*}" || continue
    ( PARALLEL_STEP=yes; run_step "${pair%%:*}" "${pair#*:}" ) &
    pids="$pids $!"
  done
  # A stopped step puts back what it replaced (run_step's trap).
  trap 'for pid in $pids; do kill "$pid" 2>/dev/null || true; done; wait; exit 143' TERM INT
  failed=0
  for pid in $pids; do
    wait "$pid" || failed=1
  done
  trap - TERM INT
  [ "$failed" = 0 ] || exit 1
}

# SECONDS as minutes and seconds.
duration() {
  if [ "$1" -ge 60 ]; then echo "$(($1 / 60)) min $(($1 % 60)) s"; else echo "$1 s"; fi
}

run_step() {
  name="$1"; shift
  current="$(fingerprint "$name")"
  UNCHANGED=no
  if [ "$FORCE" = 0 ] && [ "$(head -n 1 "$STATE/$name" 2>/dev/null)" = "$current" ]; then UNCHANGED=yes; fi
  if [ "$name" = package ] && [ -z "$(ls "$DEST/packages" 2>/dev/null)" ]; then UNCHANGED=no; fi
  case "$name:$UNCHANGED" in
    # Always done, as they are quick: the sysroot step looks for newer packages.
    sysroot:*|wrappers:*) ;;
    *:yes) echo "== $name: unchanged"; return 0 ;;
  esac
  rm -f "${STATE:?}/${name:?}"
  echo "== $name"
  # Without what it installed before: a library would be compiled with its
  # old headers, which come first in the include path. It is put back if the
  # step fails or is stopped.
  replaced="$WORK/replaced-$name"
  rm -rf "${WORK:?}/replaced-${name:?}"
  move_installed "$name" "$SYSROOT$PREFIX" "$replaced"
  rm -f "$WORK/installed-$name"
  touch "$WORK/step-start-$name"
  # Not in an if: set -e is off in a condition, also in its subshells. The
  # step runs in the background so that a TERM (Stop in ProjectCenter)
  # can end it and everything it started.
  set +e
  ( set -e; "$@" ) > "$LOGS/$name.log" 2>&1 &
  child=$!
  trap 'kill_tree "$child"; move_installed "$name" "$replaced" "$SYSROOT$PREFIX"; echo "== $name: stopped" >&2; exit 143' TERM INT
  # A line a minute while it runs, as the log shows nothing else until it
  # ends. The trap runs as soon as a wait is interrupted, not after a sleep.
  began="$(date +%s)"
  reported="$began"
  while kill -0 "$child" 2>/dev/null; do
    sleep 1 &
    wait "$!"
    now="$(date +%s)"
    if [ $((now - reported)) -ge 60 ] && kill -0 "$child" 2>/dev/null; then
      echo "   $name: $(duration $((now - began)))"
      reported="$now"
    fi
  done
  wait "$child"
  status=$?
  trap - TERM INT
  set -e
  if [ "$status" != 0 ]; then
    move_installed "$name" "$replaced" "$SYSROOT$PREFIX"
    echo "error: $name failed; the end of $LOGS/$name.log:" >&2
    tail -n 40 "$LOGS/$name.log" >&2
    exit 1
  fi
  echo "== $name: done in $(duration $(($(date +%s) - began)))"
  rm -rf "${WORK:?}/replaced-${name:?}"
  case "$name" in
    sysroot|wrappers|swift|package) ;;
    *)
      # Steps done at the same time can't tell their files apart by their
      # times: they have the list install_into_sysroot made.
      if [ "${PARALLEL_STEP:-}" = yes ]; then
        sort -u "$WORK/installed-$name" > "$STATE/$name.files" 2>/dev/null || : > "$STATE/$name.files"
      else
        (cd "$SYSROOT$PREFIX" && find . \( -type f -o -type l \) -cnewer "$WORK/step-start-$name") > "$STATE/$name.files"
      fi
      ;;
  esac
  rm -f "$WORK/step-start-$name" "$WORK/installed-$name"
  # With the time, so that the steps made from this one's result see it was
  # done again.
  { echo "$current"; date; } > "$STATE/$name"
}

# A hash of a source folder's files, as source_folder copies them. With
# "interface", only of what the libraries built on it see of it: its headers
# (those in Headers, if it has that folder), makefiles and version.
tree_hash() {
  python3 -I - "$1" "${2:-}" <<'PYTHON'
import hashlib
import os
import sys

root, interface = sys.argv[1:]
public_headers = os.path.isdir(os.path.join(root, 'Headers'))
total = hashlib.sha256()
for folder, folders, files in os.walk(root):
    inside = os.path.relpath(folder, root)
    folders[:] = sorted(f for f in folders if f not in ('.git', 'obj') and not (inside == '.' and f == 'build'))
    for name in sorted(files + [f for f in folders if os.path.islink(os.path.join(folder, f))]):
        path = os.path.join(folder, name)
        relative = os.path.normpath(os.path.join(inside, name))
        if name in ('.DS_Store', '.git'):
            continue
        if interface:
            header = name.endswith(('.h', '.h.in', '.modulemap'))
            if header and public_headers and not relative.startswith('Headers' + os.sep):
                continue
            if not header and not name.endswith(('.make', '.make.in')) and relative not in ('Version', 'configure'):
                continue
        if os.path.islink(path):
            content = os.readlink(path).encode()
        elif os.path.isfile(path):
            with open(path, 'rb') as stream:
                content = stream.read()
        else:
            continue
        total.update(f'{relative}\0{len(content)}\0'.encode('utf-8', 'surrogateescape') + content)
print(total.hexdigest())
PYTHON
}

# What a source is now: the hash of its folder, or the commit a clone gets.
# Without a network, a clone counts as unchanged. A folder that can't be read
# counts as changed.
source_state() {
  if [ -d "$1" ]; then tree_hash "$1" || date; return 0; fi
  commit="$(git ls-remote "$2" HEAD 2>/dev/null | cut -f1)"
  if [ -n "$commit" ]; then echo "$commit"; else cat "$STATE/$(basename "$1").commit" 2>/dev/null || true; fi
}

# The text of functions of this script: a step is done again when how it is
# done changes.
recipe() {
  for part; do
    awk -v start="$part() {" '$0 == start { on = 1 } on { print } on && $0 == "}" { exit }' "$HERE/$(basename "$0")"
  done
}

# A hash of everything a step's result depends on: its source, its recipe,
# the compiler wrappers, and the interface of the libraries before it (not
# their implementation, which it only links).
fingerprint() {
  {
    recipe "step_$(echo "$1" | tr - _)"
    case "$1" in
      sysroot) cat "$HERE/$DISTRIBUTION-sysroot.py" ;;
      wrappers) ;;
      xcode)
        cat "$HERE/xcode-clang.py" "$HERE/xcode-ibtool.sh" "$HERE/xcode-actool.py" "$HERE/xcode-package.sh" \
          "$HERE/GNUstep.xcconfig" "$HERE/pc-xcode-build.py"
        ;;
      package)
        recipe "package_$DISTRIBUTION"
        cat "$HERE/debian-depends.py" "$SYSROOT/packages.txt" 2>/dev/null || true
        for made in $STEPS; do
          case "$made" in
            sysroot|wrappers|xcode|package) ;;
            *) cat "$STATE/$made" 2>/dev/null || true ;;
          esac
        done
        ;;
      *)
        recipe source_folder cross_configure install_into_sysroot gnustep_library
        cat "$HERE/$DISTRIBUTION-sysroot.py" "$DEST/bin/clang" "$DEST/bin/clang++" "$DEST/bin/pkg-config" \
          "$DEST/toolchain.cmake" 2>/dev/null || true
        for before in libdispatch libobjc2 tools-make libs-base libs-corebase libs-gui; do
          [ "$before" != "$1" ] || break
          # libs-opal doesn't build on libs-gui; they are built at the same
          # time.
          [ "$1:$before" != libs-opal:libs-gui ] || continue
          recipe "step_$(echo "$before" | tr - _)"
          cat "$STATE/$before.interface" 2>/dev/null || true
        done
        ;;
    esac
    case "$1" in
      libdispatch) source_state "$SOURCES/$1" "$LIBDISPATCH_URL" ;;
      libobjc2)
        if [ -n "$LIBOBJC2_COMMIT" ]; then echo "$LIBOBJC2_URL $LIBOBJC2_COMMIT"
        else source_state "$SOURCES/$1" "$LIBOBJC2_URL"; fi
        ;;
      tools-make) source_state "$SOURCES/$1" "$TOOLS_MAKE_URL" ;;
      libs-base)
        cat "$HERE/libs-base-cross.config"
        source_state "$SOURCES/$1" "$LIBS_BASE_URL"
        ;;
      libs-corebase) source_state "$SOURCES/$1" "$LIBS_COREBASE_URL" ;;
      libs-gui) source_state "$SOURCES/$1" "$LIBS_GUI_URL" ;;
      libs-back) source_state "$SOURCES/$1" "$LIBS_BACK_URL" ;;
      libs-opal) source_state "$SOURCES/$1" "$LIBS_OPAL_URL" ;;
      gspdficons) source_state "$SOURCES/GSPDFIcons" "$GSPDFICONS_URL" ;;
      libs-quartzcore)
        source_state "$SOURCES/$1" "$LIBS_QUARTZCORE_URL"
        cat "$HERE/quartzcore-linux.patch"
        cat "$STATE/libs-opal.interface" 2>/dev/null || true
        ;;
      theme)
        recipe build_theme theme_backends build_backend
        # The backends the themes need are built from libs-back's sources.
        source_state "$SOURCES/libs-back" "$LIBS_BACK_URL"
        if [ "$THEME" = 1 ]; then
          theme="$(theme_folder)"
          source_state "${theme:-$SOURCES/GTK4Native}" "$THEME_URL"
        fi
        printf '%s\n' "$THEME_SOURCES" | while read -r source; do
          [ -n "$source" ] || continue
          echo "$source"
          source_state "$source" "$source"
        done
        ;;
      swift-foundation)
        recipe pinned_source swift_overlay_source swift_files foundation_essentials_key build_foundation_essentials
        cat "$STATE/swift" 2>/dev/null || true
        echo "$SWIFT_FOUNDATION_COMMIT $SWIFT_COLLECTIONS_COMMIT"
        source_state "$SOURCES/libs-base/Swift" "$LIBS_BASE_URL"
        ;;
      swift)
        # tools-make writes GNUstep.sh, which this adds to.
        cat "$STATE/tools-make" 2>/dev/null || true
        if swift_configured; then
          compiler="$(swift_host_compiler)" || compiler=""
          echo "$compiler $SWIFT_RESOURCES $SWIFT_OBJC_INTEROP"
          [ -z "$compiler" ] || "$compiler" --version 2>/dev/null || true
          if swift_bridge_wanted; then source_state "$SOURCES/$(swift_source_name)" "$LIBS_SWIFT_URL"; fi
        fi
        ;;
    esac
  } | python3 -I -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())'
}

# The theme's folder in --sources, if there is one.
theme_folder() {
  if [ -n "$SOURCES" ]; then
    find "$SOURCES" -mindepth 1 -maxdepth 1 -type d -iname 'gtk4native*' 2>/dev/null | head -n 1
  fi
}

# Where the sources that aren't in --sources are cloned from.
LIBDISPATCH_URL=https://github.com/swiftlang/swift-corelibs-libdispatch.git
LIBOBJC2_URL=https://github.com/gnustep/libobjc2.git
# The commit of LIBOBJC2_URL to build instead of --sources' libobjc2: with
# --swift-objc-interop, the one the GNUstep Swift toolchain's runtime needs.
LIBOBJC2_COMMIT=""
TOOLS_MAKE_URL=https://github.com/gnustep/tools-make.git
LIBS_BASE_URL=https://github.com/holzgestalt/libs-base.git
LIBS_COREBASE_URL=https://github.com/holzgestalt/libs-corebase.git
LIBS_GUI_URL=https://github.com/holzgestalt/libs-gui.git
LIBS_BACK_URL=https://github.com/holzgestalt/libs-back.git
LIBS_OPAL_URL=https://github.com/holzgestalt/libs-opal.git
LIBS_QUARTZCORE_URL=https://github.com/holzgestalt/libs-quartzcore.git
GSPDFICONS_URL=https://github.com/holzgestalt/GSPDFIcons.git
LIBS_SWIFT_URL=https://github.com/holzgestalt/libs-swift.git
THEME_URL=https://github.com/holzgestalt/GTK4Native.git
# swift-foundation and swift-collections for Swift's Foundation (the
# swift-foundation step): the commits of Swift's main of 3 April 2026, the
# base of the GNUstep Swift toolchain's compiler (see its sources.conf).
SWIFT_FOUNDATION_URL=https://github.com/swiftlang/swift-foundation.git
SWIFT_FOUNDATION_COMMIT=93334eceda6a24b88fb66c692b6bb3434b4aacfc
SWIFT_COLLECTIONS_URL=https://github.com/apple/swift-collections.git
SWIFT_COLLECTIONS_COMMIT=c11818f3cae0780656baa430b49e7f163f08dffd

# Whether the Swift step installs Swift: with --swift, a host compiler or
# resources given, or --from swift; else only on Linux for its own
# processor.
swift_configured() {
  [ "$SWIFT" = yes ] || [ -n "$SWIFT_COMPILER$SWIFT_RESOURCES" ] || [ "$SWIFT_OBJC_INTEROP" = yes ] \
    || [ "$FROM" = swift ] || [ "$(uname -s):$(uname -m)" = "Linux:$PROCESSOR" ]
}

# The host's Swift compiler: --swift-compiler, else Xcode's on a Mac, else
# the one on the PATH.
swift_host_compiler() {
  if [ -n "$SWIFT_COMPILER" ]; then tool "$SWIFT_COMPILER"; return; fi
  if [ "$(uname -s)" = Darwin ] && xcrun --find swiftc 2>/dev/null; then return 0; fi
  tool swiftc
}

# A compiler's Swift version, 6.4.2 of "Apple Swift version 6.4.2 (...)";
# nothing for a development snapshot, which has no release.
swift_version() {
  "$1" --version 2>/dev/null | sed -nE 's/.*Swift version ([0-9]+(\.[0-9]+)+)( .*)?$/\1/p' | head -n 1
}

# The Linux runtime of swift.org's release of a Swift version for the
# target processor, downloaded once into the toolchains' folder and checked
# with swift.org's PGP key: sets SWIFT_RESOURCES to its usr/lib/swift. Only
# the runtime is kept (usr/lib/swift, usr/lib/clang, usr/share/swift), not
# the release's compiler. Debian 12's release, whose glibc is older than
# Debian trixie's and Fedora's, serves both distributions.
# What a runtime keeps of the release: not Embedded Swift, the Linux
# compiler's own plugins, SwiftPM's and the migrator's files, nor clang's
# sanitizer libraries; Swift's and clang's headers and the Linux libraries
# and modules stay (about 250 MB of 1.2 GB).
trim_swift_runtime() {
  for unused in embedded host pm migrator FrameworkABIBaseline _InternalSwiftScan; do
    rm -rf "$1/usr/lib/swift/$unused"
  done
  for clang in "$1"/usr/lib/clang/*; do
    rm -rf "$clang/lib" "$clang/bin"
  done
}

swift_runtime() {
  version="$1"
  case "$PROCESSOR" in aarch64) platform=debian12-aarch64 ;; *) platform=debian12 ;; esac
  name="swift-$version-RELEASE-$platform"
  folder="$SWIFT_CACHE/$version-$platform"
  SWIFT_RESOURCES="$folder/usr/lib/swift"
  if [ -f "$SWIFT_RESOURCES/linux/libswiftCore.so" ]; then
    trim_swift_runtime "$folder"
    echo "Swift $version runtime: $folder"
    return 0
  fi
  command -v gpg >/dev/null 2>&1 || {
    echo "error: gpg is needed to check swift.org's Swift release (brew install gnupg)" >&2
    return 1
  }
  url="https://download.swift.org/swift-$version-release/$platform/swift-$version-RELEASE/$name.tar.gz"
  archive="$SWIFT_CACHE/$name.tar.gz"
  part="$folder.part"
  mkdir -p "$SWIFT_CACHE"
  rm -rf "$part"
  mkdir -p "$part/gnupg"
  chmod 700 "$part/gnupg"
  # Continued where an earlier run stopped; removed once unpacked.
  echo "Downloading $url (about 1.1 GB, once)..."
  curl -fL --retry 3 -C - --progress-bar -o "$archive" "$url" || [ -s "$archive" ] || return 1
  curl -fsSL --retry 3 -o "$part/$name.tar.gz.sig" "$url.sig"
  # swift.org sends it gzipped, also when not asked to.
  curl -fsSL --retry 3 --compressed -o "$part/all-keys.asc" https://swift.org/keys/all-keys.asc
  GNUPGHOME="$part/gnupg" gpg --batch --quiet --import "$part/all-keys.asc"
  GNUPGHOME="$part/gnupg" gpg --batch --verify "$part/$name.tar.gz.sig" "$archive" || {
    echo "error: $archive doesn't match its signature from swift.org; removed" >&2
    rm -f "$archive"
    return 1
  }
  echo "Unpacking its runtime..."
  tar -xzf "$archive" -C "$part" "$name/usr/lib/swift" "$name/usr/lib/clang" "$name/usr/share/swift"
  mkdir -p "$part/runtime"
  mv "$part/$name/usr" "$part/runtime/usr"
  trim_swift_runtime "$part/runtime"
  rm -rf "$folder"
  mv "$part/runtime" "$folder"
  rm -rf "$part" "$archive"
  echo "Swift $version runtime: $folder"
}

# The GNUstep Swift toolchain, for --swift-objc-interop: Swift built with
# Objective-C interop for libobjc2 from danjboyd's gnustep-swift branches.
# Building it takes hours, so it comes from the releases of
# holzgestalt/gnustep-swift-toolchain, which build.sh and release.sh there
# make: one archive per platform, a compiler for this computer and the Linux
# runtime for the target processor (a Linux archive holds both), each with a
# .sha256 file.  It uses the latest release (drafts aren't), or
# GNUSTEP_SWIFT_TOOLCHAIN_RELEASE (gnustep-swift-<id>).  Offline, with
# --no-fetch, or when the latest release lacks an archive this run needs, it
# uses the newest one already downloaded that has them.
# GNUSTEP_SWIFT_TOOLCHAIN_URL replaces where the archives are downloaded from,
# for example a file:// URL of a folder with archives built for testing; it
# needs GNUSTEP_SWIFT_TOOLCHAIN_RELEASE.
INTEROP_REPOSITORY=https://github.com/holzgestalt/gnustep-swift-toolchain
INTEROP_RELEASE="${GNUSTEP_SWIFT_TOOLCHAIN_RELEASE:-}"
INTEROP_URL=""

# The latest release's name, from the address GitHub's releases/latest
# redirects to (.../releases/tag/<name>), which needs no API access.
latest_interop_release() {
  location="$(curl -fsSI --retry 2 --max-time 30 -o /dev/null -w '%{redirect_url}' "$INTEROP_REPOSITORY/releases/latest" 2>/dev/null)" || return 1
  name="${location##*/tag/}"
  case "$name" in
    gnustep-swift-*) ;;
    *) return 1 ;;
  esac
  case "$name" in
    *[!A-Za-z0-9._-]*) return 1 ;;
  esac
  echo "$name"
}

# The newest release already downloaded with archives for all the platforms
# given, other than $1 (empty for none).
cached_interop_release() {
  skip="$1"; shift
  [ -d "$SWIFT_CACHE" ] || return 1
  ls -dt "$SWIFT_CACHE"/gnustep-swift-*-"$1" 2>/dev/null | while read -r folder; do
    release="$(basename "$folder")"
    release="${release%-"$1"}"
    [ "$release" != "$skip" ] || continue
    complete=yes
    for platform; do
      [ -x "$SWIFT_CACHE/$release-$platform/usr/bin/swift-frontend" ] || complete=no
    done
    if [ "$complete" = yes ]; then echo "$release"; break; fi
  done | grep .
}

# The GNUstep Swift toolchain's archive for a platform (macos-arm64,
# linux-aarch64, linux-x86_64) from INTEROP_RELEASE, downloaded once into the
# toolchains' folder: prints its folder, which holds usr/.
interop_archive() {
  platform="$1"
  name="$INTEROP_RELEASE-$platform"
  folder="$SWIFT_CACHE/$name"
  if [ -x "$folder/usr/bin/swift-frontend" ]; then echo "$folder"; return 0; fi
  if [ "$FETCH" != 1 ] && [ -z "${GNUSTEP_SWIFT_TOOLCHAIN_URL:-}" ]; then
    echo "error: $name isn't downloaded, and --no-fetch downloads nothing" >&2
    return 1
  fi
  archive="$SWIFT_CACHE/$name.tar.xz"
  part="$folder.part"
  mkdir -p "$SWIFT_CACHE"
  rm -rf "$part"
  mkdir -p "$part"
  echo "Downloading $INTEROP_URL/$name.tar.xz (once)..." >&2
  if ! curl -fL --retry 3 -C - --progress-bar -o "$archive" "$INTEROP_URL/$name.tar.xz" && [ ! -s "$archive" ]; then
    rm -rf "$archive" "$part"
    echo "error: $INTEROP_RELEASE has no $platform archive, or it couldn't be downloaded." >&2
    echo "  A release holds the archives of the platforms it was built on: build this one with" >&2
    echo "  build.sh of holzgestalt/gnustep-swift-toolchain on $platform and add it with release.sh." >&2
    return 1
  fi
  if ! curl -fsSL --retry 3 -o "$part/$name.tar.xz.sha256" "$INTEROP_URL/$name.tar.xz.sha256"; then
    echo "error: $INTEROP_RELEASE has no $name.tar.xz.sha256" >&2
    rm -rf "$archive" "$part"
    return 1
  fi
  expected="$(cut -d' ' -f1 "$part/$name.tar.xz.sha256")"
  actual="$({ sha256sum "$archive" 2>/dev/null || shasum -a 256 "$archive"; } | cut -d' ' -f1)"
  if [ "$actual" != "$expected" ]; then
    echo "error: $archive doesn't match its checksum; removed" >&2
    rm -rf "$archive" "$part"
    return 1
  fi
  echo "Unpacking $name..." >&2
  tar -xJf "$archive" -C "$part"
  [ -x "$part/$name/usr/bin/swift-frontend" ] || { echo "error: $archive holds no $name/usr/bin/swift-frontend" >&2; return 1; }
  rm -rf "$folder"
  mv "$part/$name" "$folder"
  rm -rf "$part" "$archive"
  echo "$folder"
}

# The compiler for this computer (unless --swift-compiler) and the runtime
# for the target (unless --swift-resources) from INTEROP_RELEASE.
interop_folders() {
  if [ -z "$SWIFT_COMPILER" ]; then
    folder="$(interop_archive "$host")" || return 1
    INTEROP_COMPILER="$folder/usr/bin/swiftc"
  fi
  INTEROP_RUNTIME="$(interop_archive "linux-$PROCESSOR")" || return 1
}

# For --swift-objc-interop: chooses the release (INTEROP_RELEASE), and sets
# SWIFT_COMPILER and SWIFT_RESOURCES from it, and LIBOBJC2_URL and
# LIBOBJC2_COMMIT, the libobjc2 its runtime was built with, from the
# sources.conf in the runtime's archive.
use_interop_toolchain() {
  case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) host=macos-arm64 ;;
    Linux-aarch64|Linux-arm64) host=linux-aarch64 ;;
    Linux-x86_64) host=linux-x86_64 ;;
    *) echo "error: the GNUstep Swift toolchain has no compiler for $(uname -s) $(uname -m); use --swift-compiler" >&2; return 1 ;;
  esac
  # The platforms this run needs archives of.
  needed="linux-$PROCESSOR"
  [ -n "$SWIFT_COMPILER" ] || [ "$host" = "linux-$PROCESSOR" ] || needed="$host $needed"
  if [ -n "${GNUSTEP_SWIFT_TOOLCHAIN_URL:-}" ] && [ -z "$INTEROP_RELEASE" ]; then
    echo "error: GNUSTEP_SWIFT_TOOLCHAIN_URL needs GNUSTEP_SWIFT_TOOLCHAIN_RELEASE, the release its archives are of" >&2
    return 1
  fi
  pinned="$INTEROP_RELEASE"
  which="(GNUSTEP_SWIFT_TOOLCHAIN_RELEASE)"
  if [ -z "$INTEROP_RELEASE" ]; then
    which="(the latest)"
    if [ "$FETCH" = 1 ] && INTEROP_RELEASE="$(latest_interop_release)"; then
      :
    elif INTEROP_RELEASE="$(cached_interop_release "" $needed)"; then
      which="(downloaded before)"
      if [ "$FETCH" = 1 ]; then
        echo "warning: the latest release of $INTEROP_REPOSITORY couldn't be looked up; using $INTEROP_RELEASE, downloaded before"
      fi
    else
      echo "error: no release of $INTEROP_REPOSITORY is downloaded, and the latest couldn't be looked up" >&2
      return 1
    fi
  fi
  INTEROP_URL="${GNUSTEP_SWIFT_TOOLCHAIN_URL:-$INTEROP_REPOSITORY/releases/download/$INTEROP_RELEASE}"
  INTEROP_COMPILER="" INTEROP_RUNTIME=""
  if ! interop_folders; then
    # The latest release may not have every platform's archive yet: release.sh
    # adds them one build at a time.
    [ -z "$pinned" ] || return 1
    latest="$INTEROP_RELEASE"
    INTEROP_RELEASE="$(cached_interop_release "$latest" $needed)" || return 1
    echo "warning: using $INTEROP_RELEASE, downloaded before, until $latest has the archives this run needs"
    which="(downloaded before)"
    INTEROP_URL="$INTEROP_REPOSITORY/releases/download/$INTEROP_RELEASE"
    interop_folders || return 1
  fi
  echo "   release: $INTEROP_RELEASE $which"
  [ -n "$SWIFT_COMPILER" ] || SWIFT_COMPILER="$INTEROP_COMPILER"
  runtime="$INTEROP_RUNTIME"
  [ -n "$SWIFT_RESOURCES" ] || SWIFT_RESOURCES="$runtime/usr/lib/swift"
  sources="$runtime/usr/share/gnustep-swift/sources.conf"
  LIBOBJC2_URL="$(awk '$1 == "libobjc2" { print $2 }' "$sources" 2>/dev/null)"
  LIBOBJC2_COMMIT="$(awk '$1 == "libobjc2" { print $3 }' "$sources" 2>/dev/null)"
  [ -n "$LIBOBJC2_COMMIT" ] || { echo "error: $sources names no libobjc2" >&2; return 1; }
  echo "   compiler: $SWIFT_COMPILER"
  echo "   runtime: $SWIFT_RESOURCES"
  echo "   libobjc2: $LIBOBJC2_URL at $(echo "$LIBOBJC2_COMMIT" | cut -c1-10)"
}

# Whether it builds the GNUstepSwift bridge from libs-swift: stock Swift
# only; a compiler with GNUstep interop doesn't need it.
swift_bridge_wanted() {
  swift_configured && [ "$SWIFT_OBJC_INTEROP" != yes ]
}

# Clones libs-swift into --sources when the folder is there and has no
# checkout yet, so later runs update it as the other sources.
clone_swift_source() {
  [ -n "$SOURCES" ] && [ -d "$SOURCES" ] || return 0
  [ ! -d "$SOURCES/$(swift_source_name)" ] || return 0
  if git clone --quiet "$LIBS_SWIFT_URL" "$SOURCES/libs-swift"; then
    echo "   libs-swift: cloned into $SOURCES/libs-swift"
  else
    echo "warning: libs-swift: couldn't clone into $SOURCES; cloned for this build only" >&2
  fi
}

# The libs-swift checkout's name in --sources: libs-swift, as the
# repository is named, else Swift, as it was named before.
swift_source_name() {
  if [ -n "$SOURCES" ] && [ ! -d "$SOURCES/libs-swift" ] && [ -d "$SOURCES/Swift" ]; then
    echo Swift
  else
    echo libs-swift
  fi
}

# Brings the sources up to date and lists them, with the commit each is
# built from. A git checkout in --sources fetches all its remotes and
# fast-forwards its branch to the branch it tracks, as build-gnustep.sh
# does; one with local changes, without a tracked branch, or that has
# commits of its own is built as it is, with a warning. The others are
# cloned new by their step, from the default branch. With "swift", only
# libs-swift, for a run that builds nothing else (--from swift).
update_sources() {
  only="${1:-}"
  command -v git >/dev/null 2>&1 || { echo "warning: no git; the sources in --sources are built as they are" >&2; return 0; }
  theme="$(theme_folder)"
  while read -r name url; do
    if [ -n "$only" ] && [ "$name" != "$only" ]; then continue; fi
    if [ "$name" = libobjc2 ] && [ -n "$LIBOBJC2_COMMIT" ]; then
      echo "   libobjc2: $LIBOBJC2_URL at $(echo "$LIBOBJC2_COMMIT" | cut -c1-10), for the GNUstep Swift toolchain"
      continue
    fi
    if [ "$name" = swift ]; then
      if ! swift_configured; then
        echo "   libs-swift: not used, Swift isn't set up (--swift, or GNUstepSwift in ProjectCenter; see CrossToolchain.md)"
        continue
      elif [ "$SWIFT_OBJC_INTEROP" = yes ]; then
        # The interop compiler doesn't use libs-swift's bridge.
        continue
      fi
      clone_swift_source
      name="$(swift_source_name)"
    fi
    if [ "$name" = theme ]; then
      [ "$THEME" = 1 ] || continue
      if [ -n "$theme" ]; then name="$(basename "$theme")"; else name=GTK4Native; fi
    fi
    folder="$SOURCES/$name"
    if [ -z "$SOURCES" ] || [ ! -d "$folder" ]; then
      head="$(git ls-remote "$url" HEAD 2>/dev/null | cut -c1-9)"
      echo "   $name: cloned from $url${head:+ at $head}"
      continue
    fi
    if [ ! -d "$folder/.git" ]; then
      echo "   $name: $folder (not a git checkout), as it is"
      continue
    fi
    branch="$(git -C "$folder" branch --show-current)"
    if [ "$FETCH" = 0 ]; then
      :
    elif ! git -C "$folder" fetch --all --prune --quiet; then
      echo "warning: $name: couldn't fetch; built as it is" >&2
    elif [ -n "$(git -C "$folder" status --porcelain --untracked-files=no)" ]; then
      echo "warning: $name: local changes; fetched, built as it is" >&2
    elif ! tracked="$(git -C "$folder" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)"; then
      echo "warning: $name: ${branch:-a detached HEAD} tracks no branch; fetched, built as it is" >&2
    elif ! git -C "$folder" merge --ff-only --quiet '@{u}' 2>/dev/null; then
      echo "warning: $name: $branch has commits $tracked hasn't; fetched, built as it is" >&2
    fi
    echo "   $name: $folder, ${branch:-detached} at $(git -C "$folder" log -1 --format='%h %s')"
  done <<SOURCES
libdispatch $LIBDISPATCH_URL
libobjc2 $LIBOBJC2_URL
tools-make $TOOLS_MAKE_URL
libs-base $LIBS_BASE_URL
libs-corebase $LIBS_COREBASE_URL
libs-gui $LIBS_GUI_URL
libs-back $LIBS_BACK_URL
libs-opal $LIBS_OPAL_URL
libs-quartzcore $LIBS_QUARTZCORE_URL
GSPDFIcons $GSPDFICONS_URL
theme $THEME_URL
swift $LIBS_SWIFT_URL
SOURCES
  [ -z "$only" ] || return 0
  printf '%s\n' "$THEME_SOURCES" | while read -r source; do
    [ -n "$source" ] || continue
    echo "   theme-$(theme_source_name "$source"): $source"
  done
  return 0
}

# A source folder in $WORK: a copy of the one in --sources, else a clone.
source_folder() {
  name="$1" url="$2"
  rm -rf "${WORK:?}/${name:?}"
  if [ -n "$SOURCES" ] && [ -d "$SOURCES/$name" ]; then
    mkdir -p "$WORK/$name"
    (cd "$SOURCES/$name" && tar -cf - --exclude .git --exclude obj --exclude ./build \
      --exclude .DS_Store .) | (cd "$WORK/$name" && tar -xf -)
    echo "$name: from $SOURCES/$name"
  else
    git clone --quiet --depth 1 "$url" "$WORK/$name"
    echo "$name: cloned from $url at $(git -C "$WORK/$name" log -1 --format='%h %s')"
    git -C "$WORK/$name" rev-parse HEAD > "$STATE/$name.commit"
  fi
  # What the libraries built on this one see of it (see fingerprint); all of
  # tools-make is makefiles.
  if [ "$name" = tools-make ]; then
    tree_hash "$WORK/$name" > "$STATE/$name.interface"
  else
    tree_hash "$WORK/$name" interface > "$STATE/$name.interface"
  fi
}

step_sysroot() {
  set -- --arch "$ARCH" --release "$RELEASE" "$SYSROOT"
  if [ "$UNCHANGED" = yes ]; then set -- --changed "$@"; fi
  python3 -I "$HERE/$DISTRIBUTION-sysroot.py" "$@"
}

# The wrappers: the target's compilers, with the sysroot and lld, which
# also find GNUstep's /opt/gnustep in the sysroot (gnustep-make and
# gnustep-config name it as it is on the target).
wrapper_compiler() {
  cat > "$DEST/bin/$1" <<EOF
#!/bin/sh
# Written by make-toolchain.sh: $1 for $TRIPLE, in $SYSROOT.
link=yes
for argument; do
  case "\$argument" in -c|-E|-S|-M|-MM|-fsyntax-only) link=no ;; esac
done
count=\$#
for argument; do
  case "\$argument" in
    -I$PREFIX|-I$PREFIX/*) argument="-I$SYSROOT\${argument#-I}" ;;
    -L$PREFIX|-L$PREFIX/*) argument="-L$SYSROOT\${argument#-L}" ;;
    $PREFIX/*) argument="$SYSROOT\$argument" ;;
  esac
  set -- "\$@" "\$argument"
done
shift "\$count"
if [ "\$link" = yes ]; then
  set -- --ld-path='$LLD' "\$@" -Wl,-rpath-link,$SYSROOT$PREFIX/lib -Wl,-rpath-link,$SYSROOT$LIBDIR
fi
# Newer clang than Debian's makes this an error; Debian's (and the
# container's) warns, so builds behave the same here.
exec '$LLVM_BIN/$2' --target=$TRIPLE --sysroot='$SYSROOT' -Wno-error=incompatible-pointer-types "\$@"
EOF
  chmod 755 "$DEST/bin/$1"
}

step_wrappers() {
  wrapper_compiler clang clang
  wrapper_compiler clang++ clang++
  for name in ar ranlib nm strip objdump objcopy readelf; do
    ln -sf "$LLVM_BIN/llvm-$name" "$DEST/bin/$name"
    ln -sf "$LLVM_BIN/llvm-$name" "$DEST/bin/$TRIPLE-$name"
  done
  ln -sf "$GMAKE" "$DEST/bin/make"
  # gnustep-config can look for gmake even when Homebrew is off PATH.
  ln -sf make "$DEST/bin/gmake"
  # gnustep-make runs plmerge for bundles; the target's can't run here,
  cp "$HERE/plmerge.py" "$DEST/bin/plmerge.py"
  printf '#!/bin/sh\nexec python3 -I %s "$@"\n' "'$DEST/bin/plmerge.py'" > "$DEST/bin/plmerge"
  chmod 755 "$DEST/bin/plmerge"
  # and pl2link for applications' desktop entries (plmerge.py --pl2link).
  printf '#!/bin/sh\nexec python3 -I %s --pl2link "$@"\n' "'$DEST/bin/plmerge.py'" > "$DEST/bin/pl2link"
  chmod 755 "$DEST/bin/pl2link"
  cat > "$DEST/bin/pkg-config" <<EOF
#!/bin/sh
# Written by make-toolchain.sh: pkg-config for $TRIPLE, in $SYSROOT.
PKG_CONFIG_SYSROOT_DIR='$SYSROOT'
PKG_CONFIG_LIBDIR='$SYSROOT$PREFIX/lib/pkgconfig:$SYSROOT$LIBDIR/pkgconfig:$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig'
# The sysroot's own folders are system folders: no -I or -L for them, which
# would put C's headers before C++'s.
PKG_CONFIG_SYSTEM_INCLUDE_PATH='$SYSROOT/usr/include'
PKG_CONFIG_SYSTEM_LIBRARY_PATH='$SYSROOT/usr/lib:$SYSROOT$LIBDIR'
export PKG_CONFIG_SYSROOT_DIR PKG_CONFIG_LIBDIR PKG_CONFIG_SYSTEM_INCLUDE_PATH PKG_CONFIG_SYSTEM_LIBRARY_PATH
unset PKG_CONFIG_PATH
exec '$PKGCONF' "\$@"
EOF
  chmod 755 "$DEST/bin/pkg-config"
  ln -sf pkg-config "$DEST/bin/$TRIPLE-pkg-config"
  ln -sf clang "$DEST/bin/$TRIPLE-clang"
  ln -sf clang++ "$DEST/bin/$TRIPLE-clang++"
  # gnustep-config runs the target's, with the toolchain's configuration.
  cat > "$DEST/bin/gnustep-config" <<EOF
#!/bin/sh
# Written by make-toolchain.sh: the target's gnustep-config.
GNUSTEP_CONFIG_FILE='$DEST/GNUstep.conf'
GNUSTEP_MAKEFILES='$SYSROOT$PREFIX/share/GNUstep/Makefiles'
PATH='$DEST/bin':"\$PATH"
export GNUSTEP_CONFIG_FILE GNUSTEP_MAKEFILES PATH
exec /bin/sh '$SYSROOT$PREFIX/bin/gnustep-config' "\$@"
EOF
  chmod 755 "$DEST/bin/gnustep-config"
  cat > "$DEST/toolchain.cmake" <<EOF
# Written by make-toolchain.sh: CMake for $TRIPLE, in $SYSROOT.
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR $PROCESSOR)
set(CMAKE_SYSROOT "$SYSROOT")
set(CMAKE_C_COMPILER "$DEST/bin/clang")
set(CMAKE_CXX_COMPILER "$DEST/bin/clang++")
set(CMAKE_ASM_COMPILER "$DEST/bin/clang")
set(CMAKE_OBJC_COMPILER "$DEST/bin/clang")
set(CMAKE_AR "$DEST/bin/ar")
set(CMAKE_RANLIB "$DEST/bin/ranlib")
set(CMAKE_FIND_ROOT_PATH "$SYSROOT;$SYSROOT$PREFIX")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
EOF
  "$DEST/bin/clang" -x c - -o "$WORK/hello" <<EOF
#include <stdio.h>
int main(void) { puts("hello"); return 0; }
EOF
  file "$WORK/hello"
}

# Xcode's own build system with this toolchain (CrossToolchain.md, From
# Xcode): xcode-clang for its compiling and linking, its ibtool and actool for
# XIBs and asset catalogs GNUstep reads, the packaging of an archive,
# TargetConditionals.h, and the settings that use them, xcode/GNUstep.xcconfig,
# which projects copy.
step_xcode() {
  cp "$HERE/xcode-clang.py" "$DEST/bin/xcode-clang.py"
  printf '#!/bin/sh\nexec /usr/bin/python3 -I %s "$@"\n' "'$DEST/bin/xcode-clang.py'" > "$DEST/bin/xcode-clang"
  chmod 755 "$DEST/bin/xcode-clang"
  mkdir -p "$DEST/xcode/bin" "$DEST/xcode/include"
  cp "$HERE/xcode-ibtool.sh" "$DEST/xcode/bin/ibtool"
  cp "$HERE/xcode-package.sh" "$DEST/xcode/bin/package"
  cp "$HERE/xcode-actool.py" "$DEST/xcode/bin/actool.py"
  printf '#!/bin/sh\nexec /usr/bin/python3 -I %s "$@"\n' "'$DEST/xcode/bin/actool.py'" > "$DEST/xcode/bin/actool"
  chmod 755 "$DEST/xcode/bin/actool"
  chmod 755 "$DEST/xcode/bin/ibtool" "$DEST/xcode/bin/package"
  cp "$HERE/GNUstep.xcconfig" "$DEST/xcode/GNUstep.xcconfig"
  # Xcode projects include Apple's TargetConditionals.h, which GNUstep
  # doesn't have: ProjectCenter's compiler's.
  python3 -I - "$HERE/pc-xcode-build.py" "$DEST/xcode/include/TargetConditionals.h" <<'PY'
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("pc_xcode_build", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
with open(sys.argv[2], "w") as header:
    header.write(module.TARGET_CONDITIONALS)
PY
}

step_libobjc2() {
  if [ -n "$LIBOBJC2_COMMIT" ]; then
    # The libobjc2 the GNUstep Swift toolchain's runtime was built with.
    rm -rf "$WORK/libobjc2"
    git init -q "$WORK/libobjc2"
    git -C "$WORK/libobjc2" fetch -q --depth 1 "$LIBOBJC2_URL" "$LIBOBJC2_COMMIT"
    git -C "$WORK/libobjc2" checkout -q FETCH_HEAD
    echo "libobjc2: $LIBOBJC2_URL at $LIBOBJC2_COMMIT"
    tree_hash "$WORK/libobjc2" interface > "$STATE/libobjc2.interface"
  else
    source_folder libobjc2 "$LIBOBJC2_URL"
  fi
  cd "$WORK/libobjc2"
  cmake -S . -B build -DCMAKE_TOOLCHAIN_FILE="$DEST/toolchain.cmake" -DCMAKE_BUILD_TYPE=RelWithDebInfo \
    -DTESTS=OFF -DGNUSTEP_INSTALL_TYPE=NONE -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_INSTALL_LIBDIR=lib \
    -DEMBEDDED_BLOCKS_RUNTIME=OFF -DBlocksRuntime_INCLUDE_DIR="$SYSROOT$PREFIX/include" \
    -DBlocksRuntime_LIBRARIES="$SYSROOT$PREFIX/lib/libBlocksRuntime.so"
  cmake --build build -j "$JOBS"
  DESTDIR="$SYSROOT" cmake --install build
}

# Grand Central Dispatch, which Debian doesn't package: GTK4Native's SDK
# and libs-base use it. It brings the blocks runtime (libBlocksRuntime),
# which libobjc2 then uses instead of its own, so there is only one.
step_libdispatch() {
  # Everything is made again, or for the first time: without what earlier
  # runs installed.
  if [ -z "$ONLY" ] && { [ "$FORCE" = 1 ] || [ ! -f "$STATE/libs-base" ]; }; then
    rm -rf "${SYSROOT:?}${PREFIX:?}"
    find "${STATE:?}" -type f ! -name sysroot ! -name wrappers -delete
  fi
  source_folder libdispatch "$LIBDISPATCH_URL"
  cd "$WORK/libdispatch"
  cmake -S . -B build -DCMAKE_TOOLCHAIN_FILE="$DEST/toolchain.cmake" -DCMAKE_BUILD_TYPE=RelWithDebInfo \
    -DBUILD_TESTING=OFF -DINSTALL_PRIVATE_HEADERS=YES \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_INSTALL_LIBDIR=lib
  cmake --build build -j "$JOBS"
  DESTDIR="$SYSROOT" cmake --install build
}

# configure for the target.
cross_configure() {
  ./configure --build="$("$CLANG" -dumpmachine)" --host="$TRIPLE" \
    CC="$DEST/bin/clang" CXX="$DEST/bin/clang++" OBJC="$DEST/bin/clang" OBJCXX="$DEST/bin/clang++" \
    AR="$DEST/bin/ar" RANLIB="$DEST/bin/ranlib" PKG_CONFIG="$DEST/bin/pkg-config" "$@"
}

step_tools_make() {
  source_folder tools-make "$TOOLS_MAKE_URL"
  cd "$WORK/tools-make"
  # tools-make's configure (autoconf 2.73, since tools-make cffce46) adds
  # -std=gnu23 to CC, then runs "${CC}" -v as one word to see if it is clang,
  # so clang counts as an old GCC and is refused: it is clang.
  PATH="$DEST/bin:$PATH" cross_configure --prefix="$PREFIX" --with-layout=fhs \
    --with-library-combo=ng-gnu-gnu --enable-objc-arc \
    CPPFLAGS="-I$PREFIX/include" LDFLAGS="-L$PREFIX/lib" _gs_cv_cc_is_clang=yes
  PATH="$DEST/bin:$PATH" make
  PATH="$DEST/bin:$PATH" make install DESTDIR="$SYSROOT"
  # The toolchain's GNUstep.conf: the target's, with its makefiles here.
  { cat "$SYSROOT$PREFIX/etc/GNUstep/GNUstep.conf"
    echo
    echo "# make-toolchain.sh: the makefiles are in the sysroot on this computer."
    echo "GNUSTEP_MAKEFILES=$SYSROOT$PREFIX/share/GNUstep/Makefiles"
  } > "$DEST/GNUstep.conf"
  cat > "$DEST/GNUstep.sh" <<EOF
# GNUstep.sh of a cross toolchain, written by make-toolchain.sh: source it
# to build for $TITLE $RELEASE $ARCH ($TRIPLE). GNUstep is in
# $SYSROOT$PREFIX; installing with
# DESTDIR='$SYSROOT' adds to it.
GNUSTEP_TOOLCHAIN='$DEST'
GNUSTEP_TOOLCHAIN_DISTRIBUTION='$DISTRIBUTION'
GNUSTEP_SYSROOT='$SYSROOT'
GNUSTEP_CONFIG_FILE='$DEST/GNUstep.conf'
GNUSTEP_MAKEFILES='$SYSROOT$PREFIX/share/GNUstep/Makefiles'
export GNUSTEP_TOOLCHAIN GNUSTEP_TOOLCHAIN_DISTRIBUTION GNUSTEP_SYSROOT GNUSTEP_CONFIG_FILE GNUSTEP_MAKEFILES
. "\$GNUSTEP_MAKEFILES/GNUstep.sh"
PATH='$DEST/bin':"\$PATH"
CC='$DEST/bin/clang'
CXX='$DEST/bin/clang++'
OBJC='$DEST/bin/clang'
AR='$DEST/bin/ar'
RANLIB='$DEST/bin/ranlib'
PKG_CONFIG='$DEST/bin/pkg-config'
PKG_CONFIG_SYSROOT_DIR='$SYSROOT'
PKG_CONFIG_LIBDIR='$SYSROOT$PREFIX/lib/pkgconfig:$SYSROOT$LIBDIR/pkgconfig:$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig'
export PATH CC CXX OBJC AR RANLIB PKG_CONFIG PKG_CONFIG_SYSROOT_DIR PKG_CONFIG_LIBDIR
unset PKG_CONFIG_PATH
EOF
}

# make install for step NAME, through a folder of its own into the sysroot,
# adding what it installed to $WORK/installed-NAME (see run_step). What goes
# to GNUSTEP_MAKEFILES, which is in the sysroot here, lands in that folder
# under the sysroot's path; it is moved where it belongs.
install_into_sysroot() {
  stage="$WORK/install-$1"
  rm -rf "${stage:?}"
  make install DESTDIR="$stage"
  doubled="$stage$SYSROOT"
  if [ -d "$doubled" ]; then
    (cd "$doubled" && tar -cf - .) | (cd "$stage" && tar -xf -)
    rm -rf "$doubled"
    parent="$(dirname "$doubled")"
    while [ "$parent" != "$stage" ] && rmdir "$parent" 2>/dev/null; do
      parent="$(dirname "$parent")"
    done
  fi
  # A folder that another step installed as a link stays that link, and
  # what this step has there is left out: tar doesn't extract through links.
  # QuartzCore makes include/QuartzCore a link to its framework's headers,
  # in place of libs-gui's stand-in headers there.
  (cd "$stage" && find . -type d) | while IFS= read -r folder; do
    if [ -d "$stage/$folder" ] && [ -L "$SYSROOT/$folder" ]; then
      echo "note: ${folder#.} is a link from another step; not installing $1's files in it"
      rm -rf "${stage:?}/$folder"
    fi
  done
  if [ -d "$stage$PREFIX" ]; then
    (cd "$stage$PREFIX" && find . \( -type f -o -type l \)) >> "$WORK/installed-$1"
  fi
  (cd "$stage" && tar -cf - .) | (cd "$SYSROOT" && tar -xf -)
  rm -rf "$stage"
}

# Builds a GNUstep library in the toolchain's environment.
gnustep_library() {
  name="$1" url="$2"; shift 2
  source_folder "$name" "$url"
  cd "$WORK/$name"
  set +u
  . "$DEST/GNUstep.sh"
  set -u
  cross_configure "$@"
  make -j "$JOBS" messages=yes
  install_into_sysroot "$name"
}

# Where QuartzCore is built, include/QuartzCore is a link to its framework's
# headers (see step_libs_quartzcore). libs-gui is compiled with its own
# stand-in QuartzCore headers, which tools-make's CPPFLAGS would put after the
# sysroot's, so the link is put aside while libs-gui compiles.
QUARTZCORE_LINK_ASIDE="$WORK/QuartzCore-headers-link"
put_quartzcore_link_aside() {
  restore_quartzcore_link
  if [ -L "$SYSROOT$PREFIX/include/QuartzCore" ]; then
    mv "$SYSROOT$PREFIX/include/QuartzCore" "$QUARTZCORE_LINK_ASIDE"
  fi
}
restore_quartzcore_link() {
  if [ -L "$QUARTZCORE_LINK_ASIDE" ] && [ ! -e "$SYSROOT$PREFIX/include/QuartzCore" ] \
      && [ ! -L "$SYSROOT$PREFIX/include/QuartzCore" ]; then
    mv "$QUARTZCORE_LINK_ASIDE" "$SYSROOT$PREFIX/include/QuartzCore"
  fi
}

step_libs_base() {
  # Not with libs-gui's flags (-DGNUSTEP), when it is there from an earlier
  # run: its gui.make does nothing when it is loaded already.
  export GUI_MAKE_LOADED=yes
  gnustep_library libs-base "$LIBS_BASE_URL" \
    --with-config-file="$PREFIX/etc/GNUstep/GNUstep.conf" \
    --with-default-config="$SYSROOT$PREFIX/etc/GNUstep/GNUstep.conf" \
    --with-cross-compilation-info="$HERE/libs-base-cross.config"
}

step_libs_corebase() {
  gnustep_library libs-corebase "$LIBS_COREBASE_URL" \
    CPPFLAGS="-I$PREFIX/include" LDFLAGS="-L$PREFIX/lib"
}

step_libs_gui() {
  # As gnustep_library, with QuartzCore's link put aside while it compiles.
  source_folder libs-gui "$LIBS_GUI_URL"
  cd "$WORK/libs-gui"
  set +u
  . "$DEST/GNUstep.sh"
  set -u
  # libs-gui uses ICU's common library as well as i18n, but asks pkg-config
  # only for icu-i18n, which names icu-uc only privately on Fedora.
  # Not with poppler, which is GPL (the sysroot has it, and configure would
  # find it): libs-gui then loads GSPDFIcons for PDF images (step_gspdficons).
  cross_configure ICU_LIBS="-licui18n -licuuc -licudata" --disable-poppler
  put_quartzcore_link_aside
  trap restore_quartzcore_link EXIT
  make -j "$JOBS" messages=yes
  # Back before installing, so that libs-gui's stand-ins stay out of it.
  restore_quartzcore_link
  trap - EXIT
  install_into_sysroot libs-gui
}

step_libs_back() {
  # libs-gui only loads the backend bundle named after its own version, and
  # libs-back's sources can be of another release: name it after the libs-gui
  # in the sysroot.
  version="$(awk '$2 == "GNUSTEP_GUI_MAJOR_VERSION" { major = $3 }
    $2 == "GNUSTEP_GUI_MINOR_VERSION" { minor = $3 }
    END { if (minor != "") printf "%03d", major * 100 + minor }' \
    "$SYSROOT$PREFIX/include/GNUstepGUI/GSVersion.h")"
  [ -n "$version" ] || { echo "error: no libs-gui version in $SYSROOT$PREFIX" >&2; exit 1; }
  export MAKEFLAGS="INTERFACE_VERSION_NUMBER=$version"
  gnustep_library libs-back "$LIBS_BACK_URL"
  unset MAKEFLAGS
  # Backends of other versions, from earlier runs, would only be packaged.
  for bundle in "$SYSROOT$PREFIX"/lib/GNUstep/Bundles/libgnustep-back-*.bundle; do
    case "$bundle" in
      */libgnustep-back-"$version".bundle) ;;
      *) rm -rf "$bundle" ;;
    esac
  done
}

# GSPDFIcons (MIT) draws PDF icons without poppler. It links libs-gui, so
# libs-gui, built without poppler, loads it at run time from its own folder:
# it is installed next to libgnustep-gui, and packaged with it.
step_gspdficons() {
  source_folder GSPDFIcons "$GSPDFICONS_URL"
  cd "$WORK/GSPDFIcons"
  set +u
  . "$DEST/GNUstep.sh"
  set -u
  make -j "$JOBS" messages=yes
  install_into_sysroot gspdficons
}

step_libs_opal() {
  source_folder libs-opal "$LIBS_OPAL_URL"
  cd "$WORK/libs-opal/Source"
  set +u
  . "$DEST/GNUstep.sh"
  set -u
  # Build the library and install its headers without linking the demo tools.
  make -j "$JOBS" messages=yes
  install_into_sysroot libs-opal
}

step_libs_quartzcore() {
  local checkout="$WORK/libs-quartzcore"
  # The latest sources, as for the other libraries; only the copy is patched.
  source_folder libs-quartzcore "$LIBS_QUARTZCORE_URL"
  # A copied folder has no repository of its own: give it one, so git apply's
  # paths stay inside it.
  [ -e "$checkout/.git" ] || git -C "$checkout" init --quiet
  git -C "$checkout" apply "$HERE/quartzcore-linux.patch"
  # libs-gui installs a stand-in QuartzCore (a CALayer without QuartzCore's
  # instance variables) in include/QuartzCore, where tools-make's CPPFLAGS
  # find it before the framework's own headers.  The framework's install puts
  # its headers there in its place.
  rm -rf "${SYSROOT:?}$PREFIX/include/QuartzCore"
  cd "$checkout/Source"
  set +u
  . "$DEST/GNUstep.sh"
  set -u
  make -j "$JOBS" messages=yes
  install_into_sysroot libs-quartzcore
}

# The name of a theme source: a folder's name, or a git URL's last part
# without .git.
theme_source_name() {
  name="$(basename "$1")"
  echo "${name%.git}"
}

# The distribution packages a theme needs besides GNUstep's, which its
# GNUmakefile lists as GNUSTEP_THEME_DEBIAN_PACKAGES or
# GNUSTEP_THEME_FEDORA_PACKAGES (GTK4Adwaita: libadwaita), so that the
# toolchain has them only with that theme.
theme_packages() {
  word="$(printf '%s' "$DISTRIBUTION" | tr '[:lower:]' '[:upper:]')"
  [ -f "$1/GNUmakefile" ] || return 0
  sed -n "s/^[[:space:]]*GNUSTEP_THEME_${word}_PACKAGES[[:space:]]*[+:?]*=//p" "$1/GNUmakefile" | tr '\n' ' '
}

# The backends a theme draws with besides libs-back's X11 one, which its
# GNUmakefile lists as GNUSTEP_THEME_BACKENDS (GTK4Adwaita: wayland): each a
# server of libs-back's configure --enable-server, so that the toolchain has
# them only with that theme.
theme_backends() {
  [ -f "$1/GNUmakefile" ] || return 0
  sed -n "s/^[[:space:]]*GNUSTEP_THEME_BACKENDS[[:space:]]*[+:?]*=//p" "$1/GNUmakefile" | tr '\n' ' '
}

# Builds libs-back's backend for a server into the sysroot, with cairo, named
# after the server as GSBackend names it, and after the libs-gui in the
# sysroot (see step_libs_back). It is part of the theme step's files.
build_backend() {
  [ ! -e "$WORK/backend-$1" ] || return 0
  echo "== The $1 backend"
  version="$(awk '$2 == "GNUSTEP_GUI_MAJOR_VERSION" { major = $3 }
    $2 == "GNUSTEP_GUI_MINOR_VERSION" { minor = $3 }
    END { if (minor != "") printf "%03d", major * 100 + minor }' \
    "$SYSROOT$PREFIX/include/GNUstepGUI/GSVersion.h")"
  [ -n "$version" ] || { echo "error: no libs-gui version in $SYSROOT$PREFIX" >&2; exit 1; }
  # A copy of its own: libs-back's step keeps its folder and state.
  rm -rf "${WORK:?}/backend-source"
  if [ -n "$SOURCES" ] && [ -d "$SOURCES/libs-back" ]; then
    mkdir -p "$WORK/backend-source"
    (cd "$SOURCES/libs-back" && tar -cf - --exclude .git --exclude obj --exclude ./build \
      --exclude .DS_Store .) | (cd "$WORK/backend-source" && tar -xf -)
  else
    git clone --quiet --depth 1 "$LIBS_BACK_URL" "$WORK/backend-source"
  fi
  cd "$WORK/backend-source"
  set +u
  . "$DEST/GNUstep.sh"
  set -u
  cross_configure --enable-server="$1" --enable-graphics=cairo --with-name="$1"
  export MAKEFLAGS="INTERFACE_VERSION_NUMBER=$version"
  make -C Source -j "$JOBS" messages=yes
  (cd Source && install_into_sysroot theme)
  unset MAKEFLAGS
  rm -rf "${WORK:?}/backend-source"
  # The backend of other versions, from earlier runs, would only be packaged.
  for bundle in "$SYSROOT$PREFIX"/lib/GNUstep/Bundles/libgnustep-"$1"-*.bundle; do
    case "$bundle" in
      */libgnustep-"$1"-"$version".bundle) ;;
      *) rm -rf "$bundle" ;;
    esac
  done
  : > "$WORK/backend-$1"
}

# Builds a theme provider in $WORK/$name into the sysroot, after adding the
# packages it needs to the sysroot, and the backends it needs.
build_theme() {
  packages="$(theme_packages "$WORK/$1")"
  if [ -n "$(printf '%s' "$packages" | tr -d ' ')" ]; then
    echo "$1 needs:$packages"
    # shellcheck disable=SC2086 # the packages are words
    python3 -I "$HERE/$DISTRIBUTION-sysroot.py" --changed --arch "$ARCH" --release "$RELEASE" "$SYSROOT" $packages
  fi
  for backend in $(theme_backends "$WORK/$1"); do
    build_backend "$backend"
  done
  cd "$WORK/$1"
  set +u
  . "$DEST/GNUstep.sh"
  set -u
  make -j "$JOBS" messages=yes
  install_into_sysroot theme
}

step_theme() {
  rm -f "$WORK"/backend-*
  if [ "$THEME" = 0 ]; then
    echo "GTK4Native left out (--no-theme)"
  else
    theme="$(theme_folder)"
    if [ -n "$theme" ]; then
      source_folder "$(basename "$theme")" -
      name="$(basename "$theme")"
    else
      source_folder GTK4Native "$THEME_URL"
      name=GTK4Native
    fi
    build_theme "$name"
    find "$SYSROOT$PREFIX" -name 'gnustep-theme-*.pc' | grep -q . || {
      echo "error: the theme installed no gnustep-theme-*.pc" >&2; exit 1; }
  fi
  # The other themes (--theme): a folder as it is, a URL cloned.
  printf '%s\n' "$THEME_SOURCES" | while read -r source; do
    [ -n "$source" ] || continue
    name="theme-$(theme_source_name "$source")"
    rm -rf "${WORK:?}/${name:?}"
    if [ -d "$source" ]; then
      mkdir -p "$WORK/$name"
      (cd "$source" && tar -cf - --exclude .git --exclude ./obj --exclude ./build \
        --exclude .DS_Store .) | (cd "$WORK/$name" && tar -xf -)
      echo "$name: from $source"
    else
      git clone --quiet --depth 1 "$source" "$WORK/$name"
      echo "$name: cloned from $source at $(git -C "$WORK/$name" log -1 --format='%h %s')"
    fi
    touch "$WORK/theme-start"
    build_theme "$name"
    find "$SYSROOT$PREFIX" -name 'gnustep-theme-*.pc' -cnewer "$WORK/theme-start" | grep -q . \
      || echo "warning: $source installed no gnustep-theme-*.pc" >&2
  done
  # pc-xcode-build.py finds the themes in lib/pkgconfig.
  mkdir -p "$SYSROOT$PREFIX/lib/pkgconfig"
  find "$SYSROOT$PREFIX" -name 'gnustep-theme-*.pc' ! -path "$SYSROOT$PREFIX/lib/pkgconfig/*" | while read -r pc; do
    [ -e "$SYSROOT$PREFIX/lib/pkgconfig/$(basename "$pc")" ] || cp "$pc" "$SYSROOT$PREFIX/lib/pkgconfig/"
  done
}

# Installs the Swift compiler entry point and libraries for the target. A host
# compiler can provide its own Linux resources or use those of a matching
# toolchain for the target architecture.
step_swift() {
  if ! swift_configured; then
    echo "Swift skipped: turn it on with --swift (GNUstepSwift in ProjectCenter)."
    return 0
  fi
  compiler="$(swift_host_compiler)" || {
    if [ "$SWIFT" = yes ] || [ -n "$SWIFT_COMPILER$SWIFT_RESOURCES" ] || [ "$SWIFT_OBJC_INTEROP" = yes ] \
        || [ "$FROM" = swift ]; then
      echo "error: Swift compiler not found; install Xcode or set --swift-compiler to a host swiftc" >&2
      return 1
    fi
    echo "Swift skipped: no swiftc found."
    return 0
  }
  compiler="$(cd "$(dirname "$compiler")" && pwd)/$(basename "$compiler")"
  [ "$compiler" != "$DEST/bin/swiftc" ] || {
    echo "error: select a host swiftc, not this cross toolchain's wrapper" >&2
    return 1
  }
  target="$PROCESSOR-unknown-linux-gnu"
  if [ -z "$SWIFT_RESOURCES" ] && [ "$(uname -s):$(uname -m)" != "Linux:$PROCESSOR" ]; then
    # Another system's compiler: swift.org's Linux runtime of its version.
    version="$(swift_version "$compiler")"
    [ -n "$version" ] || {
      echo "error: $compiler is no Swift release; set --swift-resources to its Linux runtime" >&2
      return 1
    }
    swift_runtime "$version"
  fi
  if [ -z "$SWIFT_RESOURCES" ]; then
    SWIFT_RESOURCES="$("$compiler" -print-target-info -target "$target" | python3 -I -c \
      'import json, sys; print(json.load(sys.stdin)["paths"]["runtimeResourcePath"])')"
  fi
  SWIFT_RESOURCES="$(cd "$SWIFT_RESOURCES" && pwd)"
  runtime="$SWIFT_RESOURCES/linux"
  prefix="$SYSROOT$PREFIX"
  [ -f "$prefix/lib/libobjc.so" ] && [ -x "$DEST/bin/clang" ] || {
    echo "error: build the GNUstep sysroot and compiler wrappers before installing Swift" >&2
    return 1
  }
  if [ "$SWIFT_OBJC_INTEROP" = yes ] && [ ! -f "$prefix/include/AppKit/module.modulemap" ]; then
    echo "error: native Swift interop needs the AppKit module map from libs-gui" >&2
    return 1
  fi
  python3 -I - "$runtime/libswiftCore.so" "$PROCESSOR" <<'PYTHON'
import struct
import sys

try:
    with open(sys.argv[1], 'rb') as runtime:
        header = runtime.read(20)
    machine = {'aarch64': 183, 'x86_64': 62}[sys.argv[2]]
    if header[:6] != b'\x7fELF\x02\x01' or struct.unpack_from('<H', header, 18)[0] != machine:
        raise ValueError()
except (OSError, ValueError, struct.error):
    sys.exit(f"error: {sys.argv[1]} must be a Linux {sys.argv[2]} runtime; use --swift-resources")
PYTHON
  # With -sdk, the driver takes the runtime (swiftrt.o, the libraries) from
  # the sysroot's usr/lib/swift: the runtime's, unless the sysroot has one.
  if [ -L "$SYSROOT/usr/lib/swift" ] || [ ! -e "$SYSROOT/usr/lib/swift" ]; then
    ln -sfn "$SWIFT_RESOURCES" "$SYSROOT/usr/lib/swift"
  fi
  # For Linux objects the driver runs swift-autolink-extract, which Xcode
  # doesn't ship: it is swift-frontend under that name.
  if [ ! -x "$(dirname "$compiler")/swift-autolink-extract" ] && [ -x "$(dirname "$compiler")/swift-frontend" ]; then
    ln -sf "$(dirname "$compiler")/swift-frontend" "$DEST/bin/swift-autolink-extract"
  fi
  stage="$(mktemp -d "$WORK/swift.XXXXXX")"
  trap 'rm -rf "$stage"' EXIT
  mkdir -p "$stage/lib" "$stage/include"
  python3 -I - "$stage/swiftc" "$compiler" "$target" "$SYSROOT" "$prefix" "$DEST/bin" "$SWIFT_RESOURCES" "$SWIFT_OBJC_INTEROP" "$PREFIX" <<'PYTHON'
from pathlib import Path
from shlex import quote
import sys

output, compiler, target, sysroot, prefix, tools, resources, interop, install_prefix = sys.argv[1:]
# -sdk: where the Swift modules of the C libraries (Glibc) find their
# headers, as -Xcc --sysroot is for clang.
flags = [compiler, '-target', target, '-resource-dir', resources, '-sdk', sysroot,
         '-tools-directory', tools, '-Xcc', '--sysroot=' + sysroot, '-Xcc', '-I' + prefix + '/include']
if interop == 'yes':
    # lib/swift/linux: the Swift modules of the swift-foundation step.
    flags += ['-gnustep-objc-interop', '-Xfrontend', '-disable-objc-attr-requires-foundation-module',
              '-Xcc', '-fmodule-map-file=' + prefix + '/include/AppKit/module.modulemap',
              '-I', prefix + '/lib/swift/linux']
# The run path in one argument: the clang wrapper moves a lone /opt/gnustep
# argument into the sysroot.
link_flags = ['-L', prefix + '/lib', '-no-toolchain-stdlib-rpath',
              '-Xlinker', '-rpath=' + install_prefix + '/lib']
script = '''#!/bin/sh
# Written by ProjectCenter's make-toolchain.sh.
bridge_headers=${GNUSTEP_SWIFT_BRIDGE_HEADERS:-DEFAULT_BRIDGE_HEADERS}
if [ -d "$bridge_headers/CGNUstepObjC" ]; then
  set -- -I "$bridge_headers" -I "$bridge_headers/CGNUstepObjC" "$@"
fi
link=yes
for argument; do
  case "$argument" in
    -c|-emit-object|-emit-module|-emit-sil|-emit-ir|-emit-assembly|-typecheck|-print-target-info|-version|--version) link=no ;;
  esac
done
if [ "$link" = yes ]; then
  set -- "$@" LINK_FLAGS
  if [ -f BRIDGE ]; then set -- "$@" -lGNUstepSwift; fi
fi
exec COMPILER "$@"
'''
bridge = 'false' if interop == 'yes' else '[ -f ' + quote(prefix + '/lib/libGNUstepSwift.a') + ' ]'
Path(output).write_text(script.replace('DEFAULT_BRIDGE_HEADERS', quote(prefix + '/include/GNUstepSwift'))
                        .replace('LINK_FLAGS', ' '.join(map(quote, link_flags)))
                        .replace('[ -f BRIDGE ]', bridge)
                        .replace('COMPILER', ' '.join(map(quote, flags))))
PYTHON
  chmod 755 "$stage/swiftc"
  if [ "$SWIFT_OBJC_INTEROP" != yes ]; then
    command -v git >/dev/null 2>&1 && clone_swift_source
    name="$(swift_source_name)"
    source_folder "$name" "$LIBS_SWIFT_URL"
    swift_source="$WORK/$name/Sources"
    cp -R "$swift_source/CGNUstepObjC" "$stage/include/"
    GNUSTEP_SWIFT_BRIDGE_HEADERS="$stage/include" "$stage/swiftc" \
      -swift-version 6 -parse-as-library -module-cache-path "$stage/cache" -module-name GNUstepSwift \
      -emit-module -emit-module-path "$stage/include/GNUstepSwift.swiftmodule" \
      -emit-library -static "$swift_source"/GNUstepSwift/*.swift -o "$stage/lib/libGNUstepSwift.a"
  fi
  # GNUstep already supplies the shared libdispatch and Blocks runtime.
  for library in "$runtime"/libswift*.so "$runtime"/libFoundation*.so "$runtime"/lib_FoundationICU.so; do
    [ -f "$library" ] || continue
    cp -L "$library" "$stage/lib/"
  done
  # swift-backtrace, which prints the backtrace of a crashed Swift program.
  # The runtime looks for it next to libswiftCore.so: with that in lib, in
  # lib/libexec/swift/linux.  Its run path then names lib.
  backtracer="$SWIFT_RESOURCES/../../libexec/swift/linux/swift-backtrace"
  if [ -f "$backtracer" ]; then
    mkdir -p "$stage/lib/libexec/swift/linux"
    cp -L "$backtracer" "$stage/lib/libexec/swift/linux/"
    python3 -I - "$stage/lib/libexec/swift/linux/swift-backtrace" '$ORIGIN/../../..' <<'PYTHON'
# Replaces the DT_RUNPATH (or DT_RPATH) of a 64-bit little-endian ELF file
# in place, with a path no longer than the old one.
import struct
import sys

path, new = sys.argv[1], sys.argv[2].encode()
with open(path, 'r+b') as elf:
    data = bytearray(elf.read())
    if data[:6] != b'\x7fELF\x02\x01':
        sys.exit(f'error: {path} is no 64-bit little-endian ELF file')
    phoff, = struct.unpack_from('<Q', data, 32)
    phentsize, phnum = struct.unpack_from('<HH', data, 54)
    segments = [struct.unpack_from('<IIQQQQQQ', data, phoff + i * phentsize) for i in range(phnum)]
    def offset(address):
        for kind, _, start, vaddr, _, size, _, _ in segments:
            if kind == 1 and vaddr <= address < vaddr + size:
                return address - vaddr + start
        sys.exit(f'error: {path}: address {address:#x} is in no segment')
    dynamic = next((s for s in segments if s[0] == 2), None)
    if dynamic is None:
        sys.exit(f'error: {path} has no dynamic section')
    tags = {}
    for i in range(dynamic[5] // 16):
        tag, value = struct.unpack_from('<qQ', data, dynamic[2] + i * 16)
        if tag == 0:
            break
        tags.setdefault(tag, value)
    run_path = tags.get(29, tags.get(15))
    if run_path is None or 5 not in tags:
        sys.exit(f'error: {path} has no run path')
    start = offset(tags[5]) + run_path
    end = data.index(0, start)
    if len(new) > end - start:
        sys.exit(f'error: {path}: {new.decode()} is longer than its run path')
    data[start:end] = new.ljust(end - start, b'\0')
    elf.seek(0)
    elf.write(data)
PYTHON
  fi
  if [ "$SWIFT_OBJC_INTEROP" = yes ]; then
    cat > "$stage/hello.swift" <<'SWIFT'
import AppKit
@objc(ProjectCenterSwiftProbeView)
final class ProbeView: NSView {
    override func layout() {
        super.layout()
    }
}
print(ProbeView.self)
SWIFT
    "$stage/swiftc" -module-cache-path "$stage/cache" "$stage/hello.swift" \
      -lgnustep-gui -lgnustep-base -lobjc -o "$stage/hello"
  else
    printf 'print("Swift deployment toolchain")\n' > "$stage/hello.swift"
    "$stage/swiftc" -module-cache-path "$stage/cache" "$stage/hello.swift" -o "$stage/hello"
  fi
  mkdir -p "$prefix/include/GNUstepSwift" "$prefix/share/licenses/swift"
  for license in "$SWIFT_RESOURCES/../../share/swift/"*.txt; do
    [ -f "$license" ] || continue
    cp "$license" "$prefix/share/licenses/swift/"
  done
  if [ ! -f "$stage/lib/libGNUstepSwift.a" ]; then
    rm -f "$prefix/lib/libGNUstepSwift.a" "$prefix/include/GNUstepSwift/GNUstepSwift."swift*
    rm -rf "$prefix/include/GNUstepSwift/CGNUstepObjC"
  fi
  cp -R "$stage/include/." "$prefix/include/GNUstepSwift/"
  rm -rf "$prefix/lib/libexec/swift"
  cp -R "$stage/lib/." "$prefix/lib/"
  mv -f "$stage/swiftc" "$DEST/bin/swiftc"
  if [ -f "$DEST/GNUstep.sh" ] && ! grep -q '^# ProjectCenter Swift compiler$' "$DEST/GNUstep.sh"; then
    cat >> "$DEST/GNUstep.sh" <<'SWIFT_ENV'

# ProjectCenter Swift compiler
SWIFTC="$GNUSTEP_TOOLCHAIN/bin/swiftc"
export SWIFTC
SWIFT_ENV
  fi
  file "$stage/hello"
}

# A checkout of URL at COMMIT in $WORK/NAME.
pinned_source() {
  name="$1" url="$2" commit="$3"
  rm -rf "${WORK:?}/${name:?}"
  git init -q "$WORK/$name"
  git -C "$WORK/$name" fetch -q --depth 1 "$url" "$commit"
  git -C "$WORK/$name" checkout -q FETCH_HEAD
  echo "$name: $url at $commit"
}

# libs-base's Swift folder, with the Swift overlay of its Foundation: from
# --sources' libs-base, else cloned.
swift_overlay_source() {
  rm -rf "${WORK:?}/libs-base-swift"
  if [ -n "$SOURCES" ] && [ -d "$SOURCES/libs-base/Swift" ]; then
    mkdir -p "$WORK/libs-base-swift"
    cp -R "$SOURCES/libs-base/Swift/." "$WORK/libs-base-swift/"
    echo "Swift overlay: from $SOURCES/libs-base/Swift"
  else
    git clone --quiet --depth 1 "$LIBS_BASE_URL" "$WORK/libs-base-swift.clone"
    mv "$WORK/libs-base-swift.clone/Swift" "$WORK/libs-base-swift"
    rm -rf "$WORK/libs-base-swift.clone"
    echo "Swift overlay: cloned from $LIBS_BASE_URL"
  fi
}

# Writes the Swift files under the folders after the first argument to it, a
# response file for swiftc, one quoted path a line.
swift_files() {
  list="$1"; shift
  find "$@" -name '*.swift' | sort | sed 's/.*/"&"/' > "$list"
}

# What FoundationEssentials is built from: its recipe, the pinned
# commits, and the swiftc wrapper, which names the compiler.
foundation_essentials_key() {
  {
    recipe build_foundation_essentials
    echo "$SWIFT_FOUNDATION_COMMIT $SWIFT_COLLECTIONS_COMMIT"
    cat "$DEST/bin/swiftc"
  } | python3 -I -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest()[:16])'
}

# Builds swift-foundation's FoundationEssentials, with swift-collections
# and its C shims, into FOLDER: lib/libFoundationEssentials.so, and in
# modules/ the Swift modules and the shims' module map that the modules
# importing it need.
build_foundation_essentials() {
  out="$1"
  rm -rf "${out:?}"
  mkdir -p "$out/lib" "$out/modules"
  pinned_source swift-foundation "$SWIFT_FOUNDATION_URL" "$SWIFT_FOUNDATION_COMMIT"
  pinned_source swift-collections "$SWIFT_COLLECTIONS_URL" "$SWIFT_COLLECTIONS_COMMIT"
  shims="$WORK/swift-foundation/Sources/_FoundationCShims"
  objects="$WORK/foundation-essentials-build"
  rm -rf "${objects:?}"
  mkdir -p "$objects"

  # swift-foundation's C shims, linked into FoundationEssentials; its
  # module map, for the modules that import FoundationEssentials.
  for file in platform_shims string_shims uuid; do
    "$DEST/bin/clang" -fPIC -O2 -D_GNU_SOURCE -I "$shims/include" -c "$shims/$file.c" \
      -o "$objects/cshims-$file.o"
  done
  "$DEST/bin/ar" rcs "$objects/lib_FoundationCShims.a" "$objects"/cshims-*.o
  mkdir -p "$out/modules/_FoundationCShims"
  cp "$shims/include/"* "$out/modules/_FoundationCShims/"

  # swift-collections as the one module FoundationEssentials imports.
  collections="$WORK/swift-collections/Sources"
  swift_files "$objects/collections.files" "$collections/DequeModule" "$collections/OrderedCollections" \
    "$collections/RopeModule" "$collections/InternalCollectionsUtilities"
  "$DEST/bin/swiftc" -parse-as-library -O -module-cache-path "$objects/module-cache" \
    -module-name _FoundationCollections \
    -D COLLECTIONS_SINGLE_MODULE -Xfrontend -allowable-client -Xfrontend FoundationEssentials \
    -emit-module -emit-module-path "$out/modules/_FoundationCollections.swiftmodule" \
    -emit-library -static -Xcc -fPIC -o "$objects/lib_FoundationCollections.a" "@$objects/collections.files"

  # FoundationEssentials, with the settings of swift-foundation's CMake build.
  swift_files "$objects/essentials.files" "$WORK/swift-foundation/Sources/FoundationEssentials"
  {
    for version in 6.0.2 6.1 6.2 6.3 6.4; do
      echo "-Xfrontend -enable-experimental-feature -Xfrontend \"AvailabilityMacro=FoundationPreview $version:macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26\""
    done
    for feature in VariadicGenerics Lifetimes AddressableTypes BuiltinModule AccessLevelOnImport StrictConcurrency; do
      echo "-Xfrontend -enable-experimental-feature -Xfrontend $feature"
    done
    for feature in InferSendableFromCaptures MemberImportVisibility; do
      echo "-Xfrontend -enable-upcoming-feature -Xfrontend $feature"
    done
  } > "$objects/essentials.flags"
  # The wrapper links with GNUstep's libraries only when it isn't asked
  # for a module too, so -L says where they are.
  "$DEST/bin/swiftc" -parse-as-library -O -module-cache-path "$objects/module-cache" \
    -module-name FoundationEssentials -module-link-name FoundationEssentials \
    -package-name SwiftFoundation "@$objects/essentials.flags" -I "$out/modules" -Xcc -D_GNU_SOURCE \
    -emit-module -emit-module-path "$out/modules/FoundationEssentials.swiftmodule" \
    -emit-library -o "$out/lib/libFoundationEssentials.so" -Xlinker -soname=libFoundationEssentials.so \
    -L "$SYSROOT$PREFIX/lib" -no-toolchain-stdlib-rpath -L "$objects" \
    -l_FoundationCollections -l_FoundationCShims -lswiftSynchronization "@$objects/essentials.files"
  rm -rf "${objects:?}" "${WORK:?}/swift-foundation" "${WORK:?}/swift-collections"
}

# Foundation in Swift as on macOS, with the GNUstep Swift toolchain's
# compiler. Swift sees libs-base's Foundation through its module map and
# Foundation.apinotes (Swift/generate-foundation-overlay.py), which give its
# classes Apple's Swift names and bridge them to String, Array, URL and the
# others. This builds what that needs, into lib/swift/linux, where the swiftc
# wrapper looks, and lib:
#   ObjectiveC            ObjCBool and Selector, for BOOL and SEL
#   FoundationEssentials  swift-foundation's value types (URL, Data, Date,
#                         JSON coders...), at the commit of Swift's main the
#                         compiler was made from, with swift-collections
#   Foundation            libs-base's overlay: the bridging, Apple's
#                         properties, and the value types it exports
step_swift_foundation() {
  if [ "$SWIFT_OBJC_INTEROP" != yes ]; then
    echo "Swift's Foundation skipped: it needs the GNUstep Swift toolchain's compiler."
    return 0
  fi
  prefix="$SYSROOT$PREFIX"
  swiftc="$DEST/bin/swiftc"
  [ -x "$swiftc" ] && [ -f "$prefix/include/Foundation/Foundation.apinotes" ] || {
    echo "error: build libs-base (with Foundation.apinotes) and Swift first" >&2
    return 1
  }
  swift_overlay_source
  overlay="$WORK/libs-base-swift"
  build="$WORK/swift-foundation-build"
  stage="$WORK/swift-foundation-stage"
  modules="$stage$PREFIX/lib/swift/linux"
  rm -rf "${build:?}" "${stage:?}"
  mkdir -p "$build" "$modules"
  cache="$build/module-cache"
  # The wrapper links with GNUstep's libraries only when it isn't asked
  # for a module too, so these say where they are.
  link="-L $prefix/lib -L $stage$PREFIX/lib -no-toolchain-stdlib-rpath"

  # FoundationEssentials takes most of the step's time and changes only
  # with its pinned sources and the compiler, so it is built once for them
  # and kept in cache/, not with each change of the overlay.
  essentials="$DEST/cache/foundation-essentials-$(foundation_essentials_key)"
  if [ -f "$essentials/lib/libFoundationEssentials.so" ]; then
    echo "FoundationEssentials: built before, in $essentials"
  else
    rm -rf "${DEST:?}/cache/foundation-essentials-"*
    build_foundation_essentials "$essentials.new"
    mv "$essentials.new" "$essentials"
  fi
  cp "$essentials/lib/libFoundationEssentials.so" "$stage$PREFIX/lib/"
  cp -R "$essentials/modules/." "$modules/"

  # ObjectiveC: the Swift types of BOOL and SEL.
  # shellcheck disable=SC2086
  "$swiftc" -parse-as-library -O -module-cache-path "$cache" -module-name ObjectiveC \
    -module-link-name swiftObjectiveC -enable-experimental-feature CheckImplementationOnly \
    -I "$overlay/ObjectiveC" -emit-module -emit-module-path "$modules/ObjectiveC.swiftmodule" \
    -emit-library -o "$stage$PREFIX/lib/libswiftObjectiveC.so" -Xlinker -soname=libswiftObjectiveC.so \
    $link -lobjc "$overlay/ObjectiveC/ObjectiveC.swift"

  # The Foundation overlay.
  swift_files "$build/overlay.files" "$overlay/Foundation"
  # shellcheck disable=SC2086
  "$swiftc" -parse-as-library -O -module-cache-path "$cache" -module-name Foundation \
    -module-link-name swiftFoundation -I "$modules" \
    -emit-module -emit-module-path "$modules/Foundation.swiftmodule" \
    -emit-library -o "$stage$PREFIX/lib/libswiftFoundation.so" -Xlinker -soname=libswiftFoundation.so \
    $link -lFoundationEssentials -lswiftObjectiveC -lgnustep-base -lobjc -lBlocksRuntime \
    "@$build/overlay.files"

  # Swift written for macOS's Foundation.
  cat > "$build/hello.swift" <<'SWIFT'
import Foundation

final class Probe: NSObject {}

let bundle = Bundle(for: Probe.self)
let path: String = bundle.bundlePath
let url = URL(fileURLWithPath: path)
let names: [String] = ["a", "b"]
let joined = (names as NSArray).componentsJoined(by: ",")
print(path, url.lastPathComponent, joined, Bundle.main.bundleIdentifier ?? "-")
SWIFT
  "$swiftc" -module-cache-path "$cache" -I "$modules" -L "$stage$PREFIX/lib" \
    "$build/hello.swift" -o "$build/hello"
  file "$build/hello"
  (cd "$stage" && tar -cf - .) | (cd "$SYSROOT" && tar -xf -)
  rm -rf "${stage:?}"
}

# projectcenter-gnustep: $PREFIX as a package of the distribution, as
# gnustep-image.sh makes it in the container, with Depends (Requires) from
# the libraries it links.
step_package() {
  "package_$DISTRIBUTION"
}

package_debian() {
  name=projectcenter-gnustep
  version="1.0+$(date +%Y%m%d)"
  stage="$WORK/package"
  rm -rf "$stage" 2>/dev/null || true
  mkdir -p "$stage$PREFIX" "$stage/etc/ld.so.conf.d" "$stage/DEBIAN" "$DEST/packages"
  (cd "$SYSROOT$PREFIX" && tar -cf - --exclude .DS_Store .) | (cd "$stage$PREFIX" && tar -xf -)
  echo "$PREFIX/lib" > "$stage/etc/ld.so.conf.d/$name.conf"
  depends="$(python3 -I "$HERE/debian-depends.py" "$SYSROOT" "$stage$PREFIX")"
  # For Archive (PCDeployment): the Depends of an application built here.
  cp "$HERE/debian-depends.py" "$DEST/bin/debian-depends.py"
  cat > "$DEST/bin/debian-depends" <<EOF
#!/bin/sh
# Written by make-toolchain.sh: the Debian packages that the ELF files in a
# folder (an application bundle) need, from the sysroot's.
exec python3 -I '$DEST/bin/debian-depends.py' --gnustep '$PREFIX' '$name' '$SYSROOT' "\$1"
EOF
  chmod 755 "$DEST/bin/debian-depends"
  {
    echo "Package: $name"
    echo "Version: $version"
    echo "Architecture: $ARCH"
    echo "Maintainer: ProjectCenter <projectcenter@localhost>"
    echo "Section: libs"
    echo "Priority: optional"
    echo "Installed-Size: $(du -sk "$stage" | cut -f1)"
    if [ -n "$depends" ]; then echo "Depends: $depends"; fi
    echo "Description: GNUstep (libobjc2, base, corebase, gui, back, Opal, QuartzCore, GSPDFIcons, GTK4Native) for applications archived by ProjectCenter"
  } > "$stage/DEBIAN/control"
  printf '#!/bin/sh\nldconfig\n' > "$stage/DEBIAN/postinst"
  printf '#!/bin/sh\nldconfig\n' > "$stage/DEBIAN/postrm"
  chmod 755 "$stage/DEBIAN/postinst" "$stage/DEBIAN/postrm"
  # Finder writes .DS_Store into folders open in a window, even while this runs.
  find "$stage" -name .DS_Store -delete
  rm -f "$DEST/packages/${name}_"*.deb
  dpkg-deb --root-owner-group -Zxz --build "$stage" "$DEST/packages/${name}_${version}_${ARCH}.deb"
  cat "$stage/DEBIAN/control"
  # The package is made; a folder Finder is writing into can't fail the step.
  rm -rf "$stage" 2>/dev/null || echo "note: couldn't remove $stage"
}

# An RPM, made with rpmbuild for the target. rpmbuild finds no dependencies
# here (it has no ELF reader on a Mac), so the package lists them itself:
# Requires from the sysroot, and Provides of GNUstep's libraries.
package_fedora() {
  name=projectcenter-gnustep
  version="1.0.$(date +%Y%m%d)"
  stage="$WORK/package"
  # rpmbuild's tree is a temporary folder: rpmbuild removes its build folder
  # with an rm that fails when Finder, showing the folder, writes a .DS_Store
  # into it meanwhile.
  top="$(mktemp -d "${TMPDIR:-/tmp}/projectcenter-rpm.XXXXXX")"
  rm -rf "$stage" "$WORK/rpm" 2>/dev/null || true
  mkdir -p "$stage$PREFIX" "$stage/etc/ld.so.conf.d" "$top/SPECS" "$top/BUILD" "$DEST/packages"
  (cd "$SYSROOT$PREFIX" && tar -cf - --exclude .DS_Store .) | (cd "$stage$PREFIX" && tar -xf -)
  echo "$PREFIX/lib" > "$stage/etc/ld.so.conf.d/$name.conf"
  find "$stage" -name .DS_Store -delete
  requires="$(python3 -I "$HERE/debian-depends.py" --capabilities "$SYSROOT" "$stage$PREFIX")"
  # The sonames of GNUstep's libraries, as rpm would provide them.
  provides="$(python3 -I - "$stage$PREFIX/lib" <<'PYTHON'
import struct, sys
from pathlib import Path
names = set()
for path in Path(sys.argv[1]).glob('*.so*'):
    if path.is_symlink() or not path.is_file():
        continue
    data = path.read_bytes()
    if data[:4] != b'\x7fELF' or data[4] != 2 or data[5] != 1:
        continue
    shoff, = struct.unpack_from('<Q', data, 0x28)
    shentsize, shnum = struct.unpack_from('<HH', data, 0x3a)
    sections = [struct.unpack_from('<IIQQQQIIQQ', data, shoff + i * shentsize) for i in range(shnum)]
    for _, kind, _, _, offset, size, link, _, _, entsize in sections:
        if kind != 6:
            continue
        for i in range(0, size, entsize or 16):
            tag, value = struct.unpack_from('<qQ', data, offset + i)
            if tag == 0:
                break
            if tag == 14:  # DT_SONAME
                start = sections[link][4] + value
                names.add(data[start:data.index(b'\0', start)].decode() + '()(64bit)')
print(', '.join(sorted(names)))
PYTHON
)"
  # For Archive (PCDeployment): the Requires of an application built here.
  cp "$HERE/debian-depends.py" "$DEST/bin/debian-depends.py"
  cat > "$DEST/bin/rpm-requires" <<EOF
#!/bin/sh
# Written by make-toolchain.sh: the capabilities (libraries) that the ELF
# files in a folder (an application bundle) need, from the sysroot's.
exec python3 -I '$DEST/bin/debian-depends.py' --capabilities --gnustep '$PREFIX' '$name' '$SYSROOT' "\$1"
EOF
  chmod 755 "$DEST/bin/rpm-requires"
  {
    echo "Name: $name"
    echo "Version: $version"
    echo "Release: 1"
    echo "Summary: GNUstep (libobjc2, base, corebase, gui, back, Opal, QuartzCore, GSPDFIcons, GTK4Native) for applications archived by ProjectCenter"
    echo "License: LGPL-2.1-or-later AND GPL-3.0-or-later"
    echo "AutoReqProv: no"
    if [ -n "$requires" ]; then echo "Requires: $requires"; fi
    if [ -n "$provides" ]; then echo "Provides: $provides"; fi
    echo
    echo "%description"
    echo "GNUstep built by ProjectCenter's make-toolchain.sh, in $PREFIX."
    echo
    echo "%install"
    echo "mkdir -p %{buildroot}"
    echo "cp -R '$stage'/. %{buildroot}/"
    echo
    echo "%post -p /sbin/ldconfig"
    echo "%postun -p /sbin/ldconfig"
    echo
    echo "%files"
    echo "$PREFIX"
    echo "/etc/ld.so.conf.d/$name.conf"
  } > "$top/SPECS/$name.spec"
  rm -f "$DEST/packages/$name-"*.rpm
  # No post-install processing: these binaries are not for this computer's
  # strip. The target's system is Linux, whatever this computer's is. In the
  # C locale, as libmagic's patterns are invalid ranges in a macOS UTF-8 one.
  # In the v4 format Fedora ships, which rpm 6 doesn't write by default.
  LC_ALL=C rpmbuild -bb --target "$ARCH-linux" --define "_topdir $top" --define '__os_install_post %{nil}' \
    --define '__arch_install_post %{nil}' --define 'debug_package %{nil}' \
    --define '_build_id_links none' --define '_rpmformat 4' --define "_target_platform $ARCH-linux-gnu" \
    "$top/SPECS/$name.spec"
  made="$(find "$top/RPMS" -type f -name '*.rpm' | head -n 1)"
  [ -n "$made" ] || { echo "error: rpmbuild made no package" >&2; exit 1; }
  cp "$made" "$DEST/packages/"
  sed -n '1,8p' "$top/SPECS/$name.spec"
  rm -rf "$stage" "$top" 2>/dev/null || echo "note: couldn't remove $stage"
}

# Swift is installed with Objective-C interop unless it is turned off, so
# that Swift code can import AppKit.
if [ "$SWIFT_OBJC_INTEROP" != no ]; then
  if swift_configured; then SWIFT_OBJC_INTEROP=yes; else SWIFT_OBJC_INTEROP=no; fi
fi

# The GNUstep Swift toolchain, before the sources: it names the libobjc2 to
# build.
if [ "$SWIFT_OBJC_INTEROP" = yes ]; then
  case "$FROM:$ONLY" in
    package:*|xcode:*|*:sysroot|*:wrappers|*:xcode) ;;
    *)
      echo "== GNUstep Swift toolchain"
      use_interop_toolchain || {
        echo "error: Swift needs the GNUstep Swift toolchain's compiler and runtime; --no-swift-objc-interop installs stock Swift instead, which can't import AppKit" >&2
        exit 1
      }
      ;;
  esac
fi

# The sources, unless no step builds them.
case "$FROM:$ONLY" in
  package:*|xcode:*|*:sysroot|*:wrappers|*:xcode) ;;
  swift:*) if swift_bridge_wanted; then echo "== sources"; update_sources swift; fi ;;
  *) echo "== sources"; update_sources ;;
esac
step sysroot step_sysroot
step wrappers step_wrappers
step libdispatch step_libdispatch
step libobjc2 step_libobjc2
step tools-make step_tools_make
step libs-base step_libs_base
# Everything after libs-corebase builds on it: libs-base's Foundation.h
# includes CoreFoundation's headers when they are there. libs-gui and
# libs-opal don't build on each other, and libs-back (cairo) and GSPDFIcons
# on libs-gui only.
step libs-corebase step_libs_corebase
steps libs-gui:step_libs_gui libs-opal:step_libs_opal
steps libs-back:step_libs_back gspdficons:step_gspdficons
step libs-quartzcore step_libs_quartzcore
step theme step_theme
step swift step_swift
step swift-foundation step_swift_foundation
step xcode step_xcode
step package step_package

if [ -f "$SYSROOT$PREFIX/lib/libgnustep-gui.so" ] && [ -f "$DEST/GNUstep.sh" ]; then
  python3 - "$DEST" "$DISTRIBUTION" "$RELEASE" "$ARCH" <<'PY'
import plistlib
from pathlib import Path
import sys

folder, distribution, release, arch = sys.argv[1:]
manifest = Path(folder) / "Toolchain.plist"
temporary = manifest.with_suffix(".tmp")
temporary.write_bytes(plistlib.dumps(dict(Distribution=distribution, Release=release, Architecture=arch)))
temporary.replace(manifest)
PY
fi

if [ "$ONLY" = swift ]; then
  printf '\nSwift is installed in %s.\n' "$DEST"
  exit 0
fi

cat <<EOF

The toolchain for $TITLE $RELEASE $ARCH is in $DEST.
In ProjectCenter: Deployment, the Linux target's platform, Build: Cross
Toolchain, Toolchain: $DEST
In Xcode: a target based on $DEST/xcode/GNUstep.xcconfig, with
GNUSTEP_PLATFORM set (CrossToolchain.md, From Xcode).
On the target's computers, install first:
  $(ls "$DEST/packages/"*.deb "$DEST/packages/"*.rpm 2>/dev/null | head -n 1)
EOF
