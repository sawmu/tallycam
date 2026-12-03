#!/bin/bash
# Build a guided installer from a signed release app. Set INSTALLER_IDENTITY to sign the package.
set -euo pipefail
app=${1:?Pass the path to TallyCam Director.app}
repo=$(cd "$(dirname "$0")/.." && pwd)
resources="$repo/packaging/mac-installer"
plist="$app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")
build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$plist")
minimum=$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$plist")
bundle=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$plist")
[[ "$bundle" == org.tallycam.director && "$version" =~ ^[0-9.]+$ && "$build" =~ ^[0-9.]+$ && "$minimum" =~ ^[0-9.]+$ ]]
codesign --verify --deep --strict --all-architectures "$app"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/root" "$work/image" "$repo/dist"
ditto "$app" "$work/root/TallyCam Director.app"
pkgbuild --analyze --root "$work/root" "$work/components.plist"
/usr/libexec/PlistBuddy -c 'Add :0:BundleIsRelocatable bool false' "$work/components.plist"
pkgbuild --root "$work/root" --component-plist "$work/components.plist" --install-location /Applications \
  --identifier "$bundle.installer" --version "$version.$build" "$work/Director.pkg"
cat > "$work/Distribution.xml" <<XML
<installer-gui-script minSpecVersion="2">
  <title>TallyCam Director</title>
  <welcome file="welcome.html"/>
  <conclusion file="conclusion.html"/>
  <options customize="never" hostArchitectures="arm64,x86_64"/>
  <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
  <volume-check><allowed-os-versions><os-version min="$minimum"/></allowed-os-versions></volume-check>
  <choices-outline><line choice="director"/></choices-outline>
  <choice id="director" visible="false"><pkg-ref id="$bundle.installer"/></choice>
  <pkg-ref id="$bundle.installer" version="$version.$build">Director.pkg</pkg-ref>
</installer-gui-script>
XML
sign_options=()
if [[ -n "${INSTALLER_IDENTITY:-}" ]]; then
  sign_options=(--sign "$INSTALLER_IDENTITY" --timestamp)
else
  echo 'Building a test package without a Developer ID Installer signature.' >&2
fi
pkg="$work/image/Install TallyCam Director.pkg"
productbuild --distribution "$work/Distribution.xml" --resources "$resources" \
  --package-path "$work" ${sign_options[@]+"${sign_options[@]}"} "$pkg"
image="$work/TallyCam-Director-$version-Setup.dmg"
hdiutil create -quiet -format UDZO -volname 'Install TallyCam Director' -srcfolder "$work/image" "$image"
codesign --timestamp --sign "${APPLICATION_IDENTITY:-Developer ID Application: UNLOCK&CO LIMITED (R64QT82QLZ)}" "$image"
codesign --verify --strict "$image"
mv "$image" "$repo/dist/"
