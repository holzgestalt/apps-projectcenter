#!/bin/sh
# ibtool for Xcode's own build system, with a GNUstep cross toolchain:
# make-toolchain.sh installs it as <toolchain>/xcode/bin/ibtool (Xcode reads its
# version under the name ibtool), and the
# toolchain's Xcode settings (GNUstep.xcconfig) make it Xcode's IBC_EXEC for a
# Linux platform. It runs Apple's ibtool for macOS 10.12, whose nibs are keyed
# archives (a nib folder with keyedobjects.nib) that GNUstep loads, not the
# NIBArchive format of later versions.
count=$#
skip=no
for argument; do
  if [ "$skip" = yes ]; then
    argument=10.12
    skip=no
  elif [ "$argument" = --minimum-deployment-target ]; then
    skip=yes
  fi
  set -- "$@" "$argument"
done
shift "$count"
exec /usr/bin/xcrun ibtool "$@"
