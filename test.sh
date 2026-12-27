#!/bin/sh
# Tests reading, copying, editing and testing MCP servers, listing command-line tools,
# and reading Git repositories.
# Everything happens in a temporary folder; your own settings are not touched.
set -e
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/home"
swiftc -parse-as-library Sources/MCPCore.swift Sources/CLICore.swift Sources/GitCore.swift Tests/CoreTests.swift -o "$work/tests"
"$work/tests" "$work/home" | tee "$work/log"
grep -q '^ALL PASSED' "$work/log"
