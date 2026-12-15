#!/bin/sh
# ibtool for Xcode's own build system, with a GNUstep cross toolchain:
# make-toolchain.sh installs it as <toolchain>/xcode/bin/ibtool (Xcode reads its
# version under the name ibtool), and the toolchain's Xcode settings
# (GNUstep.xcconfig) make it Xcode's IBC_EXEC for a Linux platform.
#
# GNUstep loads .xib files, not the NIBArchive format of Apple's compiled nibs,
# which ibtool writes for current macOS and for any XIB that uses newer
# features whatever the deployment target. So a XIB is not compiled: it is
# copied as X.xib where Xcode expects X.nib, as ProjectCenter's builds copy
# them, and its partial Info.plist is empty. Everything else (the version
# Xcode asks for, storyboards) goes to Apple's ibtool.
input=''
output=''
partial=''
previous=''
for argument; do
  case "$previous" in
    --compile) output=$argument ;;
    --output-partial-info-plist) partial=$argument ;;
  esac
  previous=$argument
  input=$argument
done
case "$input:$output" in
  *.xib:?*)
    mkdir -p "$(dirname "$output")" || exit 1
    rm -rf "$output"
    cp "$input" "${output%.nib}.xib" || exit 1
    if [ -n "$partial" ]; then
      mkdir -p "$(dirname "$partial")"
      printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
        '<plist version="1.0">' '<dict/>' '</plist>' > "$partial"
    fi
    exit 0
    ;;
esac
exec /usr/bin/xcrun ibtool "$@"
