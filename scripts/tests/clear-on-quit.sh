#!/bin/bash
# Run on macOS. The tests use a disposable preference domain and disposable WebKit stores.
set -euo pipefail
cd "$(dirname "$0")/../.."
temp=$(mktemp -d)
cleanup_domain="nook-quit-cleanup-$(uuidgen)"
trap 'defaults delete "$cleanup_domain" 2>/dev/null || true; p="$HOME/Library/Preferences/$cleanup_domain.plist"; if test -f "$p"; then unlink "$p" || true; fi; rm -rf "$temp"' EXIT
web=Packages/NookWeb/Sources/NookWeb
xcrun swiftc "$web/QuitSite.swift" scripts/tests/QuitSiteCheck.swift -o "$temp/sites"
"$temp/sites"
xcrun swiftc "$web/QuitSite.swift" "$web/QuitWebsiteData.swift" scripts/tests/QuitCookiesCheck.swift -o "$temp/cookies"
"$temp/cookies"
xcrun swiftc "$web/QuitSite.swift" "$web/QuitWebsiteData.swift" scripts/tests/QuitStoreCheck.swift -o "$temp/stores"
"$temp/stores"
xcrun swiftc "$web/QuitSite.swift" "$web/QuitWebsiteData.swift" scripts/tests/QuitWebKitCheck.swift -o "$temp/webkit"
perl -e 'alarm shift; exec @ARGV or die "exec: $!\n"' 40 "$temp/webkit"
xcrun swiftc Nook/Managers/DownloadManager/DownloadHistoryStore.swift scripts/tests/DownloadHistoryCheck.swift -o "$temp/downloads"
"$temp/downloads"
xcrun swiftc -emit-module -emit-library -module-name NookSettings \
    Packages/NookSettings/Sources/NookSettings/*.swift -o "$temp/libNookSettings.dylib"
xcrun swiftc -I "$temp" -L "$temp" -lNookSettings App/PendingQuitCleanup.swift \
    scripts/tests/QuitCleanupCheck.swift -o "$temp/$cleanup_domain"
"$temp/$cleanup_domain"
bash scripts/tests/history-regression.sh
