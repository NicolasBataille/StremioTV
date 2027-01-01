#!/usr/bin/env bash
# Compile StremioTV en Release, le signe et l'installe sur une Apple TV du réseau local.
#
#   APPLE_TEAM_ID=XXXXXXXXXX scripts/deploy_appletv.sh "Séjour"
#
# Variables facultatives :
#   BUNDLE_ID   identifiant de l'app. À garder identique à celui de la version déjà
#               installée : elle est alors mise à jour sur place, sans reconnexion.
#   ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID
#               clé App Store Connect, pour signer quand Xcode n'a pas de compte ouvert.
#   BUILD_ONLY=1  compile et signe sans installer.
set -euo pipefail
cd "$(dirname "$0")/.."

DEVICE="${1:-}"
TEAM="${APPLE_TEAM_ID:?APPLE_TEAM_ID manquant (identifiant de ton équipe Apple Developer)}"
DERIVED="${DERIVED_DATA:-build/appletv}"
[[ -n "$DEVICE" || -n "${BUILD_ONLY:-}" ]] || { echo "Usage : $0 \"Nom de l'Apple TV\"" >&2; exit 2; }
[[ -d Vendor/TVVLCKit.xcframework ]] || bash scripts/fetch_vlckit.sh

options=(DEVELOPMENT_TEAM="$TEAM")
[[ -n "${BUNDLE_ID:-}" ]] && options+=(PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID")
auth=()
if [[ -n "${ASC_KEY_PATH:-}" ]]; then
  auth=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "${ASC_KEY_ID:?}" -authenticationKeyIssuerID "${ASC_ISSUER_ID:?}")
fi

xcodegen generate >/dev/null
xcodebuild build -quiet -project StremioTV.xcodeproj -scheme StremioTV -configuration Release \
  -destination 'generic/platform=tvOS' -derivedDataPath "$DERIVED" \
  -allowProvisioningUpdates ${auth[@]+"${auth[@]}"} "${options[@]}"

APP="$DERIVED/Build/Products/Release-appletvos/StremioTV.app"
echo "Compilé : $APP"
[[ -n "${BUILD_ONLY:-}" ]] && exit 0

xcrun devicectl device install app --device "$DEVICE" "$APP"
xcrun devicectl device process launch --terminate-existing --device "$DEVICE" \
  "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"
