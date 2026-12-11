#!/bin/sh
# Compiles the pure parser/decoder with their tests and runs them against
# captured logs. No Xcode test target needed.
set -e
cd "$(dirname "$0")/.."
tmp="${TMPDIR:-/tmp}"

echo "== KLineParser"
swiftc -swift-version 5 -O Dash92/KLineParser.swift Tests/KLineParserTests/main.swift -o "$tmp/dash92-parser-tests"
"$tmp/dash92-parser-tests" Tests/fixtures

echo "\n== ECUDecoder"
swiftc -swift-version 5 -O Dash92/KLineParser.swift Dash92/ECUDecoder.swift Tests/ECUDecoderTests/main.swift -o "$tmp/dash92-decoder-tests"
"$tmp/dash92-decoder-tests" Tests/fixtures
