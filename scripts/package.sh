#!/bin/bash
set -euo pipefail
APP=$(find build -name "AdBlock.app" -type d | head -1)
echo "App: $APP"
brew list ldid >/dev/null 2>&1 || brew install ldid
ldid -SExtension/DNSProxyExtension.entitlements "$APP/PlugIns/DNSProxyExtension.appex/DNSProxyExtension"
ldid -SApp/AdBlock.entitlements "$APP/AdBlock"
echo "--- app entitlements ---"
ldid -e "$APP/AdBlock"
echo "--- extension entitlements ---"
ldid -e "$APP/PlugIns/DNSProxyExtension.appex/DNSProxyExtension"
rm -rf Payload AdBlock.ipa
mkdir Payload
cp -R "$APP" Payload/
zip -qry AdBlock.ipa Payload
ls -la AdBlock.ipa
