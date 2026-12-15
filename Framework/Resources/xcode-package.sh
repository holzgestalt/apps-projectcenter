#!/bin/sh
# Packages an application Xcode built for Linux with a GNUstep cross toolchain:
# make-toolchain.sh installs it as <toolchain>/xcode/bin/package, and a Run
# Script phase of the target runs it (CrossToolchain.md, "From Xcode"). It does
# nothing for the Mac (no GNUSTEP_TOOLCHAIN) or for a plain Build; for Archive
# (and xcodebuild install) it makes a Debian package of the application in
# DSTROOT, which Xcode puts into the archive's Products folder.
#
# Xcode's application bundle (Contents/MacOS, Contents/Resources) becomes a
# GNUstep one (<App>.app/<App>, Resources, Resources/Info-gnustep.plist), in
# /usr/lib/GNUstep/Applications, with GNUstep inside it unless
# GNUSTEP_INCLUDE_GNUSTEP is NO, as ProjectCenter's Archive packages it.
#
# Build settings it reads, besides Xcode's own:
#   GNUSTEP_TOOLCHAIN        the toolchain (GNUstep.xcconfig sets it)
#   GNUSTEP_PACKAGE_NAME     default: the product name in lower case
#   GNUSTEP_INCLUDE_GNUSTEP  YES (default) or NO: then it depends on projectcenter-gnustep
#   GNUSTEP_MAINTAINER       default: your name
set -eu

[ -n "${GNUSTEP_TOOLCHAIN:-}" ] || exit 0
case "${ACTION:-build}" in
  install) ;;
  *) exit 0 ;;
esac
if [ "${WRAPPER_EXTENSION:-}" != app ]; then
  echo "note: GNUstep packaging is for applications; $PRODUCT_NAME is not packaged"
  exit 0
fi
if [ ! -f "$GNUSTEP_TOOLCHAIN/GNUstep.sh" ]; then
  echo "error: there is no GNUstep cross toolchain in $GNUSTEP_TOOLCHAIN: make one with make-toolchain.sh" >&2
  exit 1
fi
TOOLCHAIN=$GNUSTEP_TOOLCHAIN
# GNUstep.sh sets CC and the like for the target; Xcode's are not needed here.
# It reads variables that may not be set.
set +u
. "$TOOLCHAIN/GNUstep.sh" >/dev/null
set -u
if [ "${GNUSTEP_TOOLCHAIN_DISTRIBUTION:-debian}" != debian ]; then
  echo "error: GNUstep packaging from Xcode makes Debian packages only so far, not for $GNUSTEP_TOOLCHAIN_DISTRIBUTION" >&2
  exit 1
fi
command -v dpkg-deb >/dev/null 2>&1 || { echo "error: dpkg-deb is missing: brew install dpkg" >&2; exit 1; }

APP="$TARGET_BUILD_DIR/$WRAPPER_NAME"
EXE=$EXECUTABLE_NAME
APPNAME=$WRAPPER_NAME
if [ ! -f "$APP/Contents/MacOS/$EXE" ]; then
  echo "error: $APP/Contents/MacOS/$EXE is missing" >&2
  exit 1
fi
PLIST="$APP/Contents/Info.plist"
info() {
  /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true
}

PKG=${GNUSTEP_PACKAGE_NAME:-$(printf '%s' "$PRODUCT_NAME" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9.+-' '-' | sed 's/^-*//; s/-*$//')}
VERSION=$(info CFBundleShortVersionString)
[ -n "$VERSION" ] || VERSION=1.0
ARCH=$(basename "$TOOLCHAIN" | sed 's/.*-//')
NAME=$(info CFBundleDisplayName)
[ -n "$NAME" ] || NAME=$(info CFBundleName)
[ -n "$NAME" ] || NAME=$PRODUCT_NAME
MAINTAINER=${GNUSTEP_MAINTAINER:-$(id -F 2>/dev/null || echo "$USER")}
APPID=$(info CFBundleIdentifier)
[ -n "$APPID" ] || APPID="org.gnustep.$PKG"
APPID=$(printf '%s' "$APPID" | tr -c 'A-Za-z0-9._-' '_')

WORK="$TARGET_TEMP_DIR/GNUstepPackage"
STAGE="$WORK/stage"
DEST=/usr/lib/GNUstep/Applications
rm -rf "$WORK"
mkdir -p "$STAGE$DEST"
BUNDLE="$STAGE$DEST/$APPNAME"

# The GNUstep bundle.
mkdir -p "$BUNDLE/Resources"
cp "$APP/Contents/MacOS/$EXE" "$BUNDLE/$EXE"
"$TOOLCHAIN/bin/strip" "$BUNDLE/$EXE"
if [ -d "$APP/Contents/Resources" ]; then
  (cd "$APP/Contents/Resources" && tar -cf - .) | (cd "$BUNDLE/Resources" && tar -xf -)
fi
# The frameworks and plug-ins built for Linux; Mac ones (Mach-O, such as a
# subproject's that is built for the Mac) stay out.
for folder in Frameworks PlugIns; do
  [ -d "$APP/Contents/$folder" ] || continue
  for item in "$APP/Contents/$folder"/*; do
    [ -e "$item" ] || continue
    base=$(basename "$item")
    if [ -f "$item" ]; then
      binary=$item
    else
      binary="$item/${base%.*}"
      [ -f "$binary" ] || binary=$(find "$item" -type f -perm -u+x 2>/dev/null | head -n 1)
    fi
    if [ -n "$binary" ] && [ "$(head -c 4 "$binary" | od -An -c | tr -d ' ')" = '177ELF' ]; then
      mkdir -p "$BUNDLE/$folder"
      cp -R "$item" "$BUNDLE/$folder/"
    else
      echo "warning: $folder/$base is not built for Linux; it is left out of the package"
    fi
  done
done
# Info-gnustep.plist, with what GNUstep reads differently, as ProjectCenter's
# compiler writes it: NSExecutable, NSIcon, and document types by name.
python3 -I - "$PLIST" "$BUNDLE/Resources/Info-gnustep.plist" "$EXE" <<'PY'
import plistlib
import sys

source, target, executable = sys.argv[1:]
with open(source, "rb") as file:
    info = plistlib.load(file)
info.update(CFBundleExecutable=executable, NSExecutable=executable,
            NSPrincipalClass=info.get("NSPrincipalClass", "NSApplication"))
if info.get("CFBundleIconFile") and not info.get("NSIcon"):
    info["NSIcon"] = info["CFBundleIconFile"]
exported = {entry["UTTypeIdentifier"]: entry for entry in info.get("UTExportedTypeDeclarations", [])
            if entry.get("UTTypeIdentifier")}
for document in info.get("CFBundleDocumentTypes", []):
    # GNUstep finds a document's class by CFBundleTypeName; Cocoa by the UTI
    # in LSItemContentTypes.
    types = document.get("LSItemContentTypes", [])
    if types:
        document["CFBundleTypeName"] = types[0]
        tags = exported.get(types[0], {}).get("UTTypeTagSpecification", {})
        extensions = tags.get("public.filename-extension")
        if extensions and not document.get("CFBundleTypeExtensions"):
            document["CFBundleTypeExtensions"] = extensions if isinstance(extensions, list) else [extensions]
    if not document.get("NSDocumentClass"):
        document.pop("NSDocumentClass", None)
with open(target, "wb") as file:
    plistlib.dump(info, file)
PY
ICONFILE=$(info CFBundleIconFile)

if [ "${GNUSTEP_INCLUDE_GNUSTEP:-YES}" != NO ]; then
  RUNTIME="$BUNDLE/GNUstep"
  mkdir -p "$RUNTIME/lib/GNUstep" "$RUNTIME/bin" "$RUNTIME/etc/GNUstep"
  copied=' '
  for domain in SYSTEM NETWORK LOCAL; do
    for kind in LIBRARIES LIBRARY TOOLS; do
      folder=$(gnustep-config --variable="GNUSTEP_${domain}_$kind" 2>/dev/null)
      [ -n "$folder" ] || continue
      folder="${GNUSTEP_SYSROOT:-}$folder"
      case "$copied" in *" $kind:$folder "*) continue ;; esac
      copied="$copied$kind:$folder "
      [ -d "$folder" ] || continue
      case $kind in
        LIBRARIES)
          find "$folder/" -maxdepth 1 -name 'lib*.so*' \( -type f -o -type l \) -exec cp -P {} "$RUNTIME/lib/" \;
          if [ -d "$folder/libexec/swift" ]; then
            mkdir -p "$RUNTIME/lib/libexec" && cp -R "$folder/libexec/swift" "$RUNTIME/lib/libexec/"
          fi ;;
        LIBRARY)
          (cd "$folder" && tar -cf - --exclude ThemeSDK --exclude Headers --exclude Makefiles \
            --exclude Documentation --exclude Applications --exclude WebApplications --exclude '*.a' \
            --exclude .DS_Store .) | (cd "$RUNTIME/lib/GNUstep" && tar -xf -) ;;
        TOOLS)
          for tool in gpbs gdnc gdomap make_services; do
            if [ -f "$folder/$tool" ]; then cp "$folder/$tool" "$RUNTIME/bin/"; fi
          done ;;
      esac
    done
  done
  {
    echo '# The GNUstep inside the application bundle: its folders, relative to this one.'
    echo 'GNUSTEP_USER_CONFIG_FILE=.GNUstep.conf'
    echo 'GNUSTEP_USER_DEFAULTS_DIR=GNUstep/Defaults'
    for domain in SYSTEM NETWORK LOCAL; do
      echo "GNUSTEP_${domain}_USERS_DIR=/home"
      echo "GNUSTEP_${domain}_APPS=../../lib/GNUstep/Applications"
      echo "GNUSTEP_${domain}_ADMIN_APPS=../../lib/GNUstep/Applications"
      echo "GNUSTEP_${domain}_WEB_APPS=../../lib/GNUstep/WebApplications"
      echo "GNUSTEP_${domain}_TOOLS=../../bin"
      echo "GNUSTEP_${domain}_ADMIN_TOOLS=../../bin"
      echo "GNUSTEP_${domain}_LIBRARY=../../lib/GNUstep"
      echo "GNUSTEP_${domain}_HEADERS=../../include"
      echo "GNUSTEP_${domain}_LIBRARIES=../../lib"
      echo "GNUSTEP_${domain}_RESOURCES=../../share"
      echo "GNUSTEP_${domain}_DOC=../../share/doc"
      echo "GNUSTEP_${domain}_DOC_MAN=../../share/man"
      echo "GNUSTEP_${domain}_DOC_INFO=../../share/info"
    done
    for dir in APPS:Applications ADMIN_APPS:Applications/Admin WEB_APPS:WebApplications TOOLS:Tools \
        ADMIN_TOOLS:Tools/Admin LIBRARY:Library HEADERS:Library/Headers LIBRARIES:Library/Libraries \
        RESOURCES:Library/Resources DOC:Library/Documentation DOC_MAN:Library/Documentation/man \
        DOC_INFO:Library/Documentation/info; do
      echo "GNUSTEP_USER_DIR_${dir%%:*}=GNUstep/${dir#*:}"
    done
  } > "$RUNTIME/etc/GNUstep/GNUstep.conf"
  {
    echo '#!/bin/sh'
    echo '# Starts the application with the GNUstep inside its bundle.'
    echo 'here=$(dirname "$(readlink -f "$0")")'
    echo 'GNUSTEP_CONFIG_FILE="$here/etc/GNUstep/GNUstep.conf"'
    echo 'LD_LIBRARY_PATH="$here/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"'
    echo 'export GNUSTEP_CONFIG_FILE LD_LIBRARY_PATH'
    echo "exec \"\$here/../$EXE\" \"\$@\""
  } > "$RUNTIME/run"
  chmod 755 "$RUNTIME/run"
  LAUNCH="$DEST/$APPNAME/GNUstep/run"
  DEPENDS=''
else
  # GNUstep from make-toolchain.sh's package of it.
  {
    echo '#!/bin/sh'
    echo 'GNUSTEP_CONFIG_FILE=/opt/gnustep/etc/GNUstep/GNUstep.conf'
    echo 'LD_LIBRARY_PATH="/opt/gnustep/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"'
    echo 'export GNUSTEP_CONFIG_FILE LD_LIBRARY_PATH'
    echo "exec \"$DEST/$APPNAME/$EXE\" \"\$@\""
  } > "$BUNDLE/run"
  chmod 755 "$BUNDLE/run"
  LAUNCH="$DEST/$APPNAME/run"
  DEPENDS='projectcenter-gnustep'
fi

# The command, desktop entry and icon.
mkdir -p "$STAGE/usr/bin" "$STAGE/usr/share/applications"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$LAUNCH" > "$STAGE/usr/bin/$PKG"
chmod 755 "$STAGE/usr/bin/$PKG"
ICON=''
for candidate in "$ICONFILE" "$ICONFILE.png"; do
  case "$candidate" in
    *.png|*.svg) if [ -f "$BUNDLE/Resources/$candidate" ]; then ICON="$BUNDLE/Resources/$candidate"; break; fi ;;
  esac
done
if [ -n "$ICON" ]; then
  mkdir -p "$STAGE/usr/share/pixmaps"
  cp "$ICON" "$STAGE/usr/share/pixmaps/$APPID.${ICON##*.}"
fi
{
  echo '[Desktop Entry]'
  echo 'Type=Application'
  echo "Name=$NAME"
  echo "Exec=$PKG %F"
  echo 'Categories=Utility;'
  echo 'Terminal=false'
  if [ -n "$ICON" ]; then echo "Icon=$APPID"; fi
} > "$STAGE/usr/share/applications/$APPID.desktop"

# The libraries it needs from the distribution.
FOUND=$("$TOOLCHAIN/bin/debian-depends" "$BUNDLE" 2>/dev/null || true)
if [ -n "$FOUND" ]; then DEPENDS="${DEPENDS:+$DEPENDS, }$FOUND"; fi

mkdir -p "$STAGE/DEBIAN"
{
  echo "Package: $PKG"
  echo "Version: $VERSION"
  echo "Architecture: $ARCH"
  echo "Maintainer: $MAINTAINER"
  echo 'Section: gnustep'
  echo 'Priority: optional'
  echo "Installed-Size: $(du -sk "$STAGE" | cut -f1)"
  if [ -n "$DEPENDS" ]; then echo "Depends: $DEPENDS"; fi
  echo "Description: $NAME"
} > "$STAGE/DEBIAN/control"

OUT="${DSTROOT:-$TARGET_BUILD_DIR}"
FILE="${PKG}_${VERSION}_$ARCH.deb"
mkdir -p "$OUT"
dpkg-deb --root-owner-group --build "$STAGE" "$OUT/$FILE" >/dev/null
echo "Made $OUT/$FILE"
