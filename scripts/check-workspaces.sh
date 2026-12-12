#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
dir="$PWD/.build/workspace-tests"
mkdir -p "$dir/WebUI" "$dir/module-cache"
cp Shared/WebUI/* Resources/ServerUI/* Resources/ShellUI/* "$dir/WebUI/"
sources=(Sources/MixWebDeploy/*.swift)
sources=("${sources[@]:#*/MixWebDeployApp.swift}")
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
    -module-cache-path "$dir/module-cache" "${sources[@]}" scripts/workspaces-check.swift -o "$dir/check"
"$dir/check" "$@"
