#!/bin/sh
# Tests reading, copying, editing and testing MCP servers, and listing command-line tools.
# Everything happens in a temporary folder; your own settings are not touched.
set -e
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/home"
swiftc -parse-as-library Sources/MCPCore.swift Sources/CLICore.swift Tests/CoreTests.swift -o "$work/tests"
"$work/tests" "$work/home" | tee "$work/log"
grep -q '^ALL PASSED' "$work/log"
