#!/bin/sh
# Builds, signs and notarizes Devyard and makes build/Devyard.zip for download.
# Needs, once, on this Mac:
#   - a "Developer ID Application" certificate in your keychain
#   - a saved notarization sign-in: xcrun notarytool store-credentials appnotary ...
set -e
cd "$(dirname "$0")"
PROFILE="${NOTARY_PROFILE:-appnotary}"
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -1)}"
if [ -z "$IDENTITY" ]; then
  echo "Not signed: there is no Developer ID Application certificate on this Mac." >&2
  exit 1
fi

if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
  echo "Not signed: the notarization sign-in '$PROFILE' is not saved on this Mac, or Apple refused it." >&2
  echo "Save it with: xcrun notarytool store-credentials $PROFILE" >&2
  exit 1
fi

sh build.sh zip
APP="build/Devyard.app"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
ditto -c -k --keepParent "$APP" build/Devyard.zip
# waits for Apple's answer; a rejection stops here
xcrun notarytool submit build/Devyard.zip --keychain-profile "$PROFILE" --wait | tee build/notary.log
grep -q 'status: Accepted' build/notary.log || { echo "Apple did not accept the app. See build/notary.log." >&2; exit 1; }
xcrun stapler staple "$APP"
ditto -c -k --keepParent "$APP" build/Devyard.zip
spctl --assess --type execute --verbose "$APP"
echo "Signed and notarized: build/Devyard.zip"
