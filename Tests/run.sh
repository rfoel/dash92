#!/bin/sh
# Compiles the pure parser with its tests and runs them against captured logs.
set -e
cd "$(dirname "$0")/.."
out="${TMPDIR:-/tmp}/eg-parser-tests"
swiftc -swift-version 5 -O Dash92/KLineParser.swift Tests/KLineParserTests/main.swift -o "$out"
"$out" Tests/fixtures
