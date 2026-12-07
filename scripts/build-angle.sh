#!/bin/bash
# UTM's ANGLE (utmapp/WebKit, Source/ThirdParty/ANGLE) into ./prefix-angle/{lib,include}; run with BACKEND=angle-utm
# (scripts/vtest-env.sh).  Recipe from UTM's build notes; on Xcode 26.6 newer clang diagnostics
# (-Wunnecessary-virtual-specifier, -Wnontrivial-memcall) stop the -Werror build, so warnings are not errors here.
#   WEBKIT_REV  WebKit commit (default 6a7f464047e2: "Use dylib path for standalone QEMU build")
set -e
cd "$(dirname "$0")/.."; VMQ=$PWD
REV=${WEBKIT_REV:-6a7f464047e2f6f2b65fe315aaad5d1ff3229cb7}
cd src
if [ ! -d WebKit ]; then
  git clone -q --filter=tree:0 --no-checkout https://github.com/utmapp/WebKit.git WebKit
  git -C WebKit sparse-checkout init
  git -C WebKit sparse-checkout set Source/ThirdParty/ANGLE Configurations Tools/ccache
fi
git -C WebKit checkout -q "$REV"
git -C WebKit log -1 --format='WebKit %h %cd %s'
cd WebKit/Source/ThirdParty/ANGLE
xcodebuild archive -archivePath "$VMQ/prefix-angle/ANGLE" -scheme ANGLE -sdk macosx -arch arm64 \
  -configuration Release -derivedDataPath "$VMQ/src/build-angle-dd" \
  WEBCORE_LIBRARY_DIR=/usr/local/lib NORMAL_UMBRELLA_FRAMEWORKS_DIR="" CODE_SIGNING_ALLOWED=NO \
  MACOSX_DEPLOYMENT_TARGET=11.0 GCC_TREAT_WARNINGS_AS_ERRORS=NO 'WARNING_CFLAGS=$(inherited) -Wno-error'
mkdir -p "$VMQ/prefix-angle/lib" "$VMQ/prefix-angle/include"
cp "$VMQ/prefix-angle/ANGLE.xcarchive/Products/usr/local/lib/"*.dylib "$VMQ/prefix-angle/lib/"
cp -R include/* "$VMQ/prefix-angle/include/"
md5 -q "$VMQ/prefix-angle/lib/"*.dylib
# the products are copied: derived data (~600 MB), the archive and the sparse checkout (~950 MB) are regenerable
# (KEEP_SRC=1 keeps the checkout for a rebuild)
cd "$VMQ/src"
rm -rf build-angle-dd "$VMQ/prefix-angle/ANGLE.xcarchive"
[ -n "$KEEP_SRC" ] || rm -rf WebKit
