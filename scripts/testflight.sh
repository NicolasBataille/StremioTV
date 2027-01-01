#!/usr/bin/env bash
# Archive StremioTV et l'envoie sur TestFlight, testeurs internes uniquement.
#
#   APPLE_TEAM_ID=… ASC_KEY_PATH=…/AuthKey_X.p8 ASC_KEY_ID=… ASC_ISSUER_ID=… \
#     scripts/testflight.sh ios|tvos
#
# iPhone, iPad et Apple TV partagent la même fiche App Store Connect, donc le même
# identifiant d'app. Variables facultatives :
#   BUILD_NUMBER    numéro de build, toujours croissant (par défaut : l'heure)
#   ARCHIVE_ONLY=1  archive sans rien envoyer
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
  ios)  scheme=StremioTV-iOS; destination='generic/platform=iOS' ;;
  tvos) scheme=StremioTV;     destination='generic/platform=tvOS' ;;
  *) echo "Usage : $0 ios|tvos" >&2; exit 2 ;;
esac
TEAM="${APPLE_TEAM_ID:?APPLE_TEAM_ID manquant}"
OUT="${OUTPUT_DIR:-build/testflight}"
ARCHIVE="$OUT/$1.xcarchive"
auth=(-allowProvisioningUpdates -authenticationKeyPath "${ASC_KEY_PATH:?}"
      -authenticationKeyID "${ASC_KEY_ID:?}" -authenticationKeyIssuerID "${ASC_ISSUER_ID:?}")
[[ -d Vendor/TVVLCKit.xcframework && -d Vendor/MobileVLCKit.xcframework ]] || bash scripts/fetch_vlckit.sh

mkdir -p "$OUT"; rm -rf "$ARCHIVE"
xcodegen generate >/dev/null
xcodebuild archive -quiet -project StremioTV.xcodeproj -scheme "$scheme" -configuration Release \
  -destination "$destination" -archivePath "$ARCHIVE" -derivedDataPath "$OUT/derived" "${auth[@]}" \
  DEVELOPMENT_TEAM="$TEAM" CURRENT_PROJECT_VERSION="${BUILD_NUMBER:-$(date +%s)}"
echo "Archivé : $ARCHIVE"
[[ -n "${ARCHIVE_ONLY:-}" ]] && exit 0

cat > "$OUT/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>testFlightInternalTestingOnly</key><true/>
  <key>uploadSymbols</key><true/>
</dict></plist>
PLIST
# PATH réduit : l'export échoue (« Copy failed ») si le rsync de Homebrew passe avant celui du système.
PATH=/usr/bin:/bin:/usr/sbin:/sbin xcodebuild -exportArchive -archivePath "$ARCHIVE" \
  -exportPath "$OUT/$1" -exportOptionsPlist "$OUT/export.plist" "${auth[@]}"
