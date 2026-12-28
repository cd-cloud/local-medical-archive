#!/usr/bin/env bash
# Runs production Foundation/CryptoKit logic on macOS, without Simulator or macro plugins.
# Complements, and does not replace, the native SwiftData and UI suites.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TASK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/lma-core.XXXXXX")"
trap 'rm -rf "$TASK_TMP"' EXIT
APP="$ROOT/ios/MedArchive"
bash "$ROOT/scripts/sync_shared_resources.sh" --check
xcrun swiftc \
  "$APP/Models/MedicalTypes.swift" "$APP/Models/CandidateModels.swift" "$APP/Models/ExamItemPair.swift" \
  "$APP/Services/ExpenseAmountValidator.swift" \
  "$APP/Services/AppConfig.swift" "$APP/Services/IndicatorCatalogFallback.swift" "$APP/Services/IndicatorCatalog.swift" \
  "$APP/Services/MedicalTextParser.swift" "$APP/Services/ObservationValueParser.swift" \
  "$APP/Services/TextRedactor.swift" "$APP/Services/AIEndpointPolicy.swift" \
  "$APP/Services/BackupModels.swift" "$APP/Services/BackupArchiveCodec.swift" \
  "$APP/Services/ZipArchive.swift" "$ROOT/ios/MedArchiveCoreChecks/main.swift" \
  -o "$TASK_TMP/checks"
cp "$APP/Resources/rules.json" "$APP/Resources/indicators.json" "$TASK_TMP/"
"$TASK_TMP/checks"
