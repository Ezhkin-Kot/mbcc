#!/bin/sh
set -eu

cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

# The standalone Command Line Tools used here do not include Swift Testing.
swiftc -swift-version 6 Sources/mbcc/Battery.swift Tests/BatteryChecks.swift -o "$work/battery-checks"
"$work/battery-checks"
