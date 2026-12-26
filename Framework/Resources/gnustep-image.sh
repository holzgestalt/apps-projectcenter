#!/bin/sh
#
# gnustep-image.sh: the steps of GNUstep-image.Dockerfile, which makes the
# container image that ProjectCenter's Archive builds GNUstep applications
# in. It runs as root inside the image while it is built:
#
#   gnustep-image.sh packages   the system's compiler and -dev packages
#   gnustep-image.sh gnustep    builds libdispatch, libobjc2, tools-make,
#                               libs-base, libs-gui (without poppler),
#                               libs-back, GSPDFIcons and the GTK4Native
#                               theme with clang into $PREFIX
#   gnustep-image.sh runtime    packages $PREFIX as projectcenter-gnustep
#                               (.deb or .rpm, in /opt/projectcenter/packages)
#                               and installs it from that package
#
# The sources are those in /sources (copied into the image's build context
# by archive.sh, from GNUSTEP_SOURCES); missing ones are cloned from the
# *_URL variables (the theme from THEME_URL; THEME_URL= leaves it out).
# Other themes (ProjectCenter's GNUstepThemes) are the folders in /themes,
# and the git URLs in THEME_URLS, cloned there.
# The library combo is ng-gnu-gnu, as build-gnustep.sh
# builds it, so applications can use blocks, literals and ARC. libdispatch
# (Grand Central Dispatch, which GTK4Native's Xcode SDK and libs-base use)
# brings the blocks runtime, libBlocksRuntime, which libobjc2 then uses
# instead of its own, so there is only one.
#
# This file is part of GNUstep ProjectCenter.
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.

set -eu

PREFIX="${PREFIX:-/opt/gnustep}"
SOURCES=/sources
PACKAGES=/opt/projectcenter/packages
JOBS="$(nproc 2>/dev/null || echo 4)"

if command -v apt-get >/dev/null 2>&1; then
  SYSTEM=debian
elif command -v dnf >/dev/null 2>&1; then
  SYSTEM=rpm
else
  echo "error: the image needs apt-get (Debian, Ubuntu) or dnf (Fedora)" >&2
  exit 1
fi

install_packages() {
  if [ "$SYSTEM" = debian ]; then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "$@"
  else
    dnf install -y -q --setopt=install_weak_deps=False "$@"
  fi
}

step_packages() {
  if [ "$SYSTEM" = debian ]; then
    install_packages ca-certificates git make cmake pkg-config clang lld g++ python3 file \
      dpkg-dev xvfb xauth robin-map-dev \
      libffi-dev libicu-dev libgnutls28-dev libssl-dev libxml2-dev libxslt1-dev \
      zlib1g-dev libgmp-dev libavahi-client-dev libcurl4-gnutls-dev \
      libjpeg-dev libtiff-dev libpng-dev libgif-dev libaspell-dev libcups2-dev \
      libfreetype-dev libfontconfig-dev libcairo2-dev libx11-dev libxext-dev \
      libxt-dev libxft-dev libxrender-dev libxrandr-dev libxmu-dev libgtk-4-dev libwebkitgtk-6.0-dev libpoppler-glib-dev
    rm -rf /var/lib/apt/lists/*
  else
    install_packages ca-certificates git make cmake pkgconf-pkg-config clang lld gcc-c++ python3 file \
      rpm-build findutils xorg-x11-server-Xvfb xorg-x11-xauth robin-map-devel \
      libffi-devel libicu-devel gnutls-devel openssl-devel libxml2-devel libxslt-devel \
      zlib-devel gmp-devel avahi-devel libcurl-devel \
      libjpeg-turbo-devel libtiff-devel libpng-devel giflib-devel aspell-devel cups-devel \
      freetype-devel fontconfig-devel cairo-devel libX11-devel libXext-devel \
      libXt-devel libXft-devel libXrender-devel libXrandr-devel libXmu-devel gtk4-devel webkitgtk6.0-devel poppler-glib-devel
    dnf clean all >/dev/null
  fi

  # libobjc2's runtime ABI needs lld rather than ld.bfd: clang and clang++
  # in /usr/local/bin (first on the PATH) link with it.
  for compiler in clang clang++; do
    real="$(command -v "$compiler")"
    cat > "/usr/local/bin/$compiler" <<EOF
#!/bin/sh
for argument; do
  case "\$argument" in -c|-E|-S|-M|-MM) exec $real "\$@" ;; esac
done
exec $real -fuse-ld=lld "\$@"
EOF
    chmod 755 "/usr/local/bin/$compiler"
  done
}

# A source folder: from /sources, else cloned.
source_of() {
  name="$1" url="$2" ref="$3"
  if [ ! -d "$SOURCES/$name" ]; then
    echo "== Cloning $name from $url${ref:+ ($ref)}"
    git clone --quiet --depth 1 ${ref:+--branch "$ref"} "$url" "$SOURCES/$name"
  else
    echo "== $name from the build context"
  fi
}

# The theme: a gtk4native* folder in /sources, else cloned from THEME_URL.
theme_source() {
  theme="$(find "$SOURCES" -mindepth 1 -maxdepth 1 -type d -iname 'gtk4native*' | head -n 1)"
  if [ -n "$theme" ]; then
    echo "== $(basename "$theme") from the build context"
    return 0
  fi
  [ -n "${THEME_URL:-}" ] || return 0
  theme="$SOURCES/GTK4Native"
  source_of GTK4Native "$THEME_URL" "${THEME_REF:-}"
}

# The distribution packages a theme needs besides GNUstep's, which its
# GNUmakefile lists as GNUSTEP_THEME_DEBIAN_PACKAGES or
# GNUSTEP_THEME_FEDORA_PACKAGES (GTK4Adwaita: libadwaita).
theme_packages() {
  if [ "$SYSTEM" = debian ]; then word=DEBIAN; else word=FEDORA; fi
  [ -f "$1/GNUmakefile" ] || return 0
  sed -n "s/^[[:space:]]*GNUSTEP_THEME_${word}_PACKAGES[[:space:]]*[+:?]*=//p" "$1/GNUmakefile" | tr '\n' ' '
}

# The backends a theme draws with besides libs-back's X11 one, which its
# GNUmakefile lists as GNUSTEP_THEME_BACKENDS (GTK4Adwaita: wayland): each a
# server of libs-back's configure --enable-server.
theme_backends() {
  [ -f "$1/GNUmakefile" ] || return 0
  sed -n "s/^[[:space:]]*GNUSTEP_THEME_BACKENDS[[:space:]]*[+:?]*=//p" "$1/GNUmakefile" | tr '\n' ' '
}

# Builds libs-back's backend for a server, with cairo, named after the server
# as GSBackend names it, and after the installed libs-gui.
build_backend() {
  version="$(awk '$2 == "GNUSTEP_GUI_MAJOR_VERSION" { major = $3 }
    $2 == "GNUSTEP_GUI_MINOR_VERSION" { minor = $3 }
    END { if (minor == "") exit 1; printf "%03d", major * 100 + minor }' \
    "$PREFIX/include/GNUstepGUI/GSVersion.h")"
  [ -e "$PREFIX/lib/GNUstep/Bundles/libgnustep-$1-$version.bundle" ] && return 0
  echo "== Building the $1 backend"
  rm -rf /tmp/backend-source
  cp -R "$SOURCES/libs-back" /tmp/backend-source
  (
    cd /tmp/backend-source
    ./configure --enable-server="$1" --enable-graphics=cairo --with-name="$1"
    make -C Source clean
    make -C Source -j "$JOBS" INTERFACE_VERSION_NUMBER="$version"
    make -C Source INTERFACE_VERSION_NUMBER="$version" install
  ) || exit 1
  rm -rf /tmp/backend-source
}

# Builds and installs a theme provider's folder, with the packages and the
# backends it needs.
build_theme() {
  echo "== Building the theme in $1"
  packages="$(theme_packages "$1")"
  if [ -n "$(printf '%s' "$packages" | tr -d ' ')" ]; then
    echo "== $(basename "$1") needs:$packages"
    # shellcheck disable=SC2086 # the packages are words
    install_packages $packages
    if [ "$SYSTEM" = debian ]; then rm -rf /var/lib/apt/lists/*; else dnf clean all >/dev/null; fi
  fi
  for backend in $(theme_backends "$1"); do
    build_backend "$backend"
  done
  cd "$1"
  if [ -f GNUmakefile ]; then
    make -j "$JOBS"
    make install
  elif [ -x configure ]; then
    ./configure
    make -j "$JOBS"
    make install
  else
    echo "error: $1 has neither a GNUmakefile nor a configure script" >&2
    exit 1
  fi
}

step_gnustep() {
  mkdir -p "$SOURCES"
  source_of libdispatch "$DISPATCH_URL" "${DISPATCH_REF:-}"
  source_of libobjc2 "$LIBOBJC2_URL" "${LIBOBJC2_REF:-}"
  source_of tools-make "$MAKE_URL" "${MAKE_REF:-}"
  source_of libs-base "$BASE_URL" "${BASE_REF:-}"
  source_of libs-gui "$GUI_URL" "${GUI_REF:-}"
  source_of libs-back "$BACK_URL" "${BACK_REF:-}"
  source_of GSPDFIcons "${GSPDFICONS_URL:-https://github.com/holzgestalt/GSPDFIcons.git}" "${GSPDFICONS_REF:-}"
  theme=""
  theme_source

  export CC=clang CXX=clang++ OBJC=clang
  export PATH="/usr/local/bin:$PREFIX/bin:$PATH"
  export CPPFLAGS="-I$PREFIX/include"
  export LDFLAGS="-L$PREFIX/lib -fuse-ld=lld"
  export LD_LIBRARY_PATH="$PREFIX/lib"

  echo "== Building libdispatch"
  cd "$SOURCES/libdispatch"
  rm -rf build
  cmake -S . -B build -DCMAKE_BUILD_TYPE=RelWithDebInfo -DBUILD_TESTING=OFF \
    -DINSTALL_PRIVATE_HEADERS=YES -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
    -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld -DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld
  cmake --build build -j "$JOBS"
  cmake --install build

  echo "== Building libobjc2"
  cd "$SOURCES/libobjc2"
  rm -rf build
  cmake -S . -B build -DCMAKE_BUILD_TYPE=RelWithDebInfo -DTESTS=OFF \
    -DGNUSTEP_INSTALL_TYPE=NONE -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
    -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld -DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld \
    -DEMBEDDED_BLOCKS_RUNTIME=OFF -DBlocksRuntime_INCLUDE_DIR="$PREFIX/include" \
    -DBlocksRuntime_LIBRARIES="$PREFIX/lib/libBlocksRuntime.so"
  cmake --build build -j "$JOBS"
  cmake --install build

  echo "== Building tools-make"
  cd "$SOURCES/tools-make"
  # tools-make's configure (autoconf 2.73, since tools-make cffce46) adds
  # -std=gnu23 to CC, then runs "${CC}" -v as one word to see if it is clang,
  # so clang counts as an old GCC and is refused: it is clang.
  ./configure --prefix="$PREFIX" --with-layout=fhs --with-library-combo=ng-gnu-gnu --enable-objc-arc \
    _gs_cv_cc_is_clang=yes
  make install

  # GNUstep.sh reads unset variables.
  set +u
  . "$PREFIX/share/GNUstep/Makefiles/GNUstep.sh"
  set -u
  for name in libs-base libs-gui libs-back; do
    echo "== Building $name"
    cd "$SOURCES/$name"
    if [ "$name" = libs-gui ]; then
      # Not with poppler, which is GPL (step_packages installs its -dev
      # package, and configure would find it): libs-gui then loads
      # GSPDFIcons, installed next to it below, for PDF images.
      ./configure --disable-poppler
    else
      ./configure
    fi
    if [ "$name" = libs-back ]; then
      # libs-gui only loads the backend bundle named after its own version,
      # and libs-back's sources can be of another release: name it after the
      # installed libs-gui.
      version="$(awk '$2 == "GNUSTEP_GUI_MAJOR_VERSION" { major = $3 }
        $2 == "GNUSTEP_GUI_MINOR_VERSION" { minor = $3 }
        END { if (minor == "") exit 1; printf "%03d", major * 100 + minor }' \
        "$PREFIX/include/GNUstepGUI/GSVersion.h")"
      set -- INTERFACE_VERSION_NUMBER="$version"
    else
      set --
    fi
    make -j "$JOBS" "$@"
    make "$@" install
  done

  # GSPDFIcons (MIT) draws PDF icons. It links libs-gui, so libs-gui loads it
  # at run time from its own folder, $PREFIX/lib, where this installs it.
  echo "== Building GSPDFIcons"
  cd "$SOURCES/GSPDFIcons"
  make -j "$JOBS"
  make install

  # The theme, built as build-gnustep.sh builds it.
  if [ -n "$theme" ]; then
    build_theme "$theme"
    if [ -z "$(find "$PREFIX" -name 'gnustep-theme-*.pc' ! -name 'gnustep-theme-Classic.pc' ! -name 'gnustep-theme-Default.pc')" ]; then
      echo "error: building $theme installed no gnustep-theme-*.pc into $PREFIX" >&2
      exit 1
    fi
  fi
  # The other themes.
  mkdir -p /themes
  for url in ${THEME_URLS:-}; do
    name="$(basename "$url")"
    name="${name%.git}"
    [ -d "/themes/$name" ] || git clone --quiet --depth 1 "$url" "/themes/$name"
  done
  for extra in /themes/*; do
    [ -d "$extra" ] || continue
    build_theme "$extra"
  done
  rm -rf /themes
  # A theme provider installs gnustep-theme-<Name>.pc, which
  # pc-xcode-build.py finds on PKG_CONFIG_PATH ($PREFIX/lib/pkgconfig).
  mkdir -p "$PREFIX/lib/pkgconfig"
  for pc in $(find "$PREFIX" -name 'gnustep-theme-*.pc' ! -path "$PREFIX/lib/pkgconfig/*"); do
    [ -e "$PREFIX/lib/pkgconfig/$(basename "$pc")" ] || ln -s "$pc" "$PREFIX/lib/pkgconfig/"
  done
  cd /
  rm -rf "$SOURCES"
}

# The packages of the libraries that binaries in a folder link, for Depends.
debian_depends() {
  find "$1" -type f \( -name '*.so*' -o -perm -u+x \) | while read -r binary; do
    file -b "$binary" | grep -q ELF || continue
    LD_LIBRARY_PATH="$1/lib" ldd "$binary" 2>/dev/null | awk '$3 ~ /^\// { print $3 }'
  done | sort -u | while read -r library; do
    case "$library" in ""|"$1"/*) continue ;; esac
    dpkg -S "$library" 2>/dev/null || dpkg -S "$(readlink -f "$library")" 2>/dev/null || true
  done | cut -d: -f1 | sort -u | paste -sd, - | sed 's/,/, /g'
}

step_runtime() {
  name=projectcenter-gnustep
  version="1.0+$(date +%Y%m%d)"
  stage=/tmp/runtime
  rm -rf "$stage"
  mkdir -p "$stage$PREFIX" "$stage/etc/ld.so.conf.d" "$PACKAGES"
  cp -a "$PREFIX/." "$stage$PREFIX/"
  for folder in "$PREFIX/lib" "$PREFIX/lib64"; do
    if [ -d "$folder" ]; then echo "$folder"; fi
  done > "$stage/etc/ld.so.conf.d/$name.conf"

  if [ "$SYSTEM" = debian ]; then
    arch="$(dpkg --print-architecture)"
    depends="$(debian_depends "$PREFIX")"
    mkdir -p "$stage/DEBIAN"
    {
      echo "Package: $name"
      echo "Version: $version"
      echo "Architecture: $arch"
      echo "Maintainer: ProjectCenter <projectcenter@localhost>"
      echo "Section: libs"
      echo "Priority: optional"
      echo "Installed-Size: $(du -sk "$stage" | cut -f1)"
      if [ -n "$depends" ]; then echo "Depends: $depends"; fi
      echo "Description: GNUstep (libobjc2, libdispatch, base, gui, back, GSPDFIcons, GTK4Native) for applications archived by ProjectCenter"
    } > "$stage/DEBIAN/control"
    printf '#!/bin/sh\nldconfig\n' > "$stage/DEBIAN/postinst"
    printf '#!/bin/sh\nldconfig\n' > "$stage/DEBIAN/postrm"
    chmod 755 "$stage/DEBIAN/postinst" "$stage/DEBIAN/postrm"
    file="$PACKAGES/${name}_${version}_${arch}.deb"
    dpkg-deb --root-owner-group --build "$stage" "$file"
    rm -rf "$PREFIX"
    dpkg -i "$file"
  else
    arch="$(uname -m)"
    top=/tmp/rpm
    rm -rf "$top"
    mkdir -p "$top/SPECS" "$top/RPMS" "$top/BUILD"
    {
      echo "Name: $name"
      echo "Version: $(echo "$version" | tr '+' '.')"
      echo "Release: 1"
      echo "Summary: GNUstep (libobjc2, libdispatch, base, gui, back, GSPDFIcons, GTK4Native) for applications archived by ProjectCenter"
      echo "License: LGPL-2.1-or-later"
      echo; echo '%description'
      echo 'GNUstep built with clang and libobjc2, for applications archived by ProjectCenter.'
      echo; echo '%install'
      echo 'mkdir -p %{buildroot}'
      echo "cp -a '$stage'/. %{buildroot}/"
      echo; echo '%post -p /sbin/ldconfig'
      echo '%postun -p /sbin/ldconfig'
      echo; echo '%files'
      echo "$PREFIX"
      echo "/etc/ld.so.conf.d/$name.conf"
    } > "$top/SPECS/$name.spec"
    rpmbuild -bb --define "_topdir $top" --define '__os_install_post %{nil}' \
      --define '_build_id_links none' --define 'debug_package %{nil}' "$top/SPECS/$name.spec"
    file="$(find "$top/RPMS" -type f -name '*.rpm' | head -n 1)"
    cp "$file" "$PACKAGES/"
    rm -rf "$PREFIX"
    rpm -i "$PACKAGES/$(basename "$file")"
  fi
  rm -rf "$stage" /tmp/rpm
  ldconfig
  echo "== GNUstep is installed from $(ls "$PACKAGES")"
}

case "${1:-}" in
  packages) step_packages ;;
  gnustep) step_gnustep ;;
  runtime) step_runtime ;;
  *) echo "usage: $0 packages|gnustep|runtime" >&2; exit 2 ;;
esac
