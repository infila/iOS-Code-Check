#!/bin/zsh
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
check_dir="$(mktemp -d "${TMPDIR:-/tmp}/healthscan-core.XXXXXX")"
trap 'rm -rf "$check_dir"' EXIT
cp -R "$project_dir"/Sources/HealthScanApp/Resources/*.lproj "$check_dir/"
core_files=()
for source_file in "$project_dir"/Sources/HealthScanApp/**/*.swift; do
    case "$(basename "$source_file")" in
        *View.swift|HealthScanApp.swift) ;;
        *) core_files+=("$source_file") ;;
    esac
done
xcrun swiftc -module-cache-path "$check_dir/module-cache" "${core_files[@]}" \
    "$project_dir"/Tests/*.swift -o "$check_dir/scanner-checks"
"$check_dir/scanner-checks"
"$check_dir/scanner-checks" --localization-only -AppleLanguages '(zh-Hans)'
"$check_dir/scanner-checks" --state-language-only -AppleLanguages '(en)'
