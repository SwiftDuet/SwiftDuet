#!/bin/zsh
#
# Formats the Swift code of the package with swiftformat, using the project's .swiftformat.

set -euo pipefail

cd "${0:A:h}/.."

if ! command -v swiftformat > /dev/null; then
    echo "error: swiftformat is not installed (brew install swiftformat)." >&2
    exit 1
fi

swiftformat Package.swift Sources Tests Plugins
