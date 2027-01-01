#!/usr/bin/env bash
# Builds the full fareenn.com site: the marketing landing page at "/" and the
# Flutter app at "/app". Run from the repo root (or anywhere — it cd's itself).
#
# Output: build/web/  (index.html + landing assets at the root, the compiled
# Flutter app under build/web/app/). This is what vercel.json's
# outputDirectory points at.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> Cleaning previous build output…"
rm -rf build/web build/web-app-tmp

echo "==> flutter clean + pub get (fresh plugin registrations)…"
flutter clean
flutter pub get

echo "==> Building Flutter web app (base href /app/)…"
MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL="*" flutter build web --release --base-href=/app/

echo "==> Moving compiled app into build/web/app …"
mv build/web build/web-app-tmp
mkdir -p build/web
mv build/web-app-tmp build/web/app

echo "==> Copying landing page into build/web root …"
cp landing/index.html build/web/index.html
cp landing/fareenn.css build/web/fareenn.css
cp landing/fareenn.js build/web/fareenn.js
cp landing/favicon.png build/web/favicon.png
cp landing/favicon.ico build/web/favicon.ico
mkdir -p build/web/assets
cp landing/assets/fareenn-logo.png build/web/assets/fareenn-logo.png
cp landing/assets/mpesa.png build/web/assets/mpesa.png
cp landing/assets/fareenn-icon-180.png build/web/assets/fareenn-icon-180.png
cp landing/assets/fareenn-icon-192.png build/web/assets/fareenn-icon-192.png
cp landing/assets/fareenn-icon-512.png build/web/assets/fareenn-icon-512.png

echo "==> Copying iPhone app-link file (opens fareenn.com pay links in the app)…"
mkdir -p build/web/.well-known
cp landing/.well-known/apple-app-site-association build/web/.well-known/apple-app-site-association

if [ -f landing/downloads/fareenn.apk ]; then
  echo "==> Copying the Android APK into build/web (direct download link)…"
  cp landing/downloads/fareenn.apk build/web/fareenn.apk
fi

echo "==> Done. build/web/index.html is the landing page; build/web/app/ is the Flutter app."
