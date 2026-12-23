#!/bin/sh
set -eu
mkdir -p build/vendor
dir=$(mktemp -d "$PWD/build/vendor/sparkle.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
archive=build/vendor/Sparkle-2.11.1.tar.xz
if [ ! -f "$archive" ]; then
  curl -fLsS --max-time 180 --retry 2 https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-2.11.1.tar.xz -o "$archive.part"
  mv "$archive.part" "$archive"
fi
echo "d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98  $archive" | shasum -a 256 -c -
tar -xf "$archive" -C "$dir" ./Sparkle.framework ./LICENSE
codesign --verify --strict --deep "$dir/Sparkle.framework"
dest="$1/Contents/Helpers/Standalone.app"
mkdir -p "$dest/Contents/MacOS" "$dest/Contents/Frameworks" "$dest/Contents/Resources"
ditto "$dir/Sparkle.framework" "$dest/Contents/Frameworks/Sparkle.framework"
cp "$dir/LICENSE" "$dest/Contents/Resources/Sparkle-LICENSE.txt"
sed -e 's/$(EXECUTABLE_NAME)/standalone/g' -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/org.mcclean.standalone/g' \
  -e 's/$(PRODUCT_NAME)/Standalone/g' -e 's/$(MARKETING_VERSION)/2.11.1/g' \
  -e 's/${CURRENT_PROJECT_VERSION}/1/g' -e 's/$(MACOSX_DEPLOYMENT_TARGET)/14.0/g' vendor/sparkle-cli/Info.plist > "$dest/Contents/Info.plist"
plutil -remove NSAppTransportSecurity "$dest/Contents/Info.plist"
clang -O2 -fobjc-arc -DSPU_OBJC_DIRECT= -DSPU_OBJC_DIRECT_MEMBERS= -F "$dir" -framework AppKit -framework Sparkle \
  -Wl,-rpath,@executable_path/../Frameworks vendor/sparkle-cli/*.m -o "$dest/Contents/MacOS/standalone"
