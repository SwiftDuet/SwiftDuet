#!/bin/zsh
#
# Sets the version of SwiftDuet, which its tools, sdgen, sdcassette and sdbundler, print with --version, everywhere it's
# written. Usage: Scripts/SetVersion.sh X.Y.Z[-prerelease]
# Without an argument, prints the current version.

set -euo pipefail

cd "${0:A:h}/.."

versionFile=Sources/SwiftDuetVersion/SwiftDuetVersion.swift
current=$(sed -n -E 's/^public let swiftDuetVersion = "(.*)"$/\1/p' $versionFile)

if [[ $# -eq 0 ]]; then
    echo $current
    exit 0
fi

if [[ $# -ne 1 ]]; then
    echo "usage: Scripts/SetVersion.sh [X.Y.Z[-prerelease]]" >&2
    exit 1
fi

version=$1
if [[ ! $version =~ '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$' ]]; then
    echo "error: $version isn't a version X.Y.Z, with an optional -prerelease, such as 1.2.0 or 1.2.0-beta.1." >&2
    exit 1
fi

sed -i '' -E "s/^public let swiftDuetVersion = \".*\"$/public let swiftDuetVersion = \"$version\"/" $versionFile

echo "SwiftDuet's version was $current, and is now $version."
echo "Commit, then tag the commit: git tag $version"
