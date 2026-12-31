#!/bin/zsh
#
# Makes the website of the documentation in the code of SwiftDuet's public modules, with DocC, as
# .github/workflows/Documentation.yml does for GitHub Pages, but from this checkout as it is, serves it
# on localhost and opens it in the browser. Ctrl-C stops the server.
# Usage: Scripts/Documentation.sh [port]
# Without a port, it takes a free one.
#
# Keep the steps in step with the workflow's. The site goes to .build/documentation/site, and the build
# that extracts the symbols to .build/documentation, apart from the usual one, whose settings it would
# change.

set -euo pipefail

cd "${0:A:h}/.."

# The public modules, each after those that it depends on, whose symbols its documentation links to.
publicModules=(SwiftDuet SwiftDuetTesting Cassette CassettePacking LoopbackRedirect SwiftDuetBundler)

version=$(Scripts/SetVersion.sh)
work=.build/documentation
symbols=$work/symbols
archives=$work/archives
site=$work/site

# The whole directory, build included: SwiftPM does not emit the symbol graphs again for a
# target that is already built, so DocC would archive an empty module on the next run.
rm -rf $work
mkdir -p $symbols $archives

# The extension blocks are CassettePacking's whole API, which extends a type of Cassette's.
for module in $publicModules; do
    echo "Extracting the symbols of $module…"
    swift build --scratch-path $work/build --target $module \
        -Xswiftc -emit-symbol-graph -Xswiftc -emit-symbol-graph-dir -Xswiftc $PWD/$symbols \
        -Xswiftc -emit-extension-block-symbols
done

# An up-to-date build emits no graph; fail here rather than with empty archives in DocC.
for module in $publicModules; do
    if [[ ! -f $symbols/$module.symbols.json ]]; then
        echo "No symbol graph was emitted for $module." >&2
        exit 1
    fi
done

dependencies=()
for module in $publicModules; do
    echo "Documenting $module…"

    # The module's own symbols, and those that it adds to other modules' types, without its dependencies'.
    mkdir $symbols/$module
    find $symbols -maxdepth 1 \( -name "$module.symbols.json" -o -name "$module@*.symbols.json" \) \
        -exec mv {} $symbols/$module/ \;

    # The module's catalog, if it has one, which arranges its page.
    catalog=()
    if [[ -d Sources/$module/$module.docc ]]; then
        catalog=(Sources/$module/$module.docc)
    fi

    xcrun docc convert $catalog \
        --additional-symbol-graph-dir $symbols/$module \
        --fallback-display-name $module \
        --fallback-bundle-identifier org.swiftduet.$module \
        --enable-experimental-external-link-support \
        $dependencies \
        --output-path $archives/$module.doccarchive
    dependencies+=(--dependency $archives/$module.doccarchive)
done

# Merged in the order of $publicModules, so that the sidebar keeps SwiftDuet first.
xcrun docc merge $archives/${^publicModules}.doccarchive \
    --synthesized-landing-page-name "SwiftDuet $version" \
    --output-path $site

# DocC sorts the synthesized landing page's topics alphabetically; group them, and SwiftDuet first.
python3 - $site/data/documentation.json << 'EOF'
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
data = json.loads(path.read_text(encoding="utf-8"))
refs = data["references"]

def find_ref(module: str) -> str:
    suffix = f"/documentation/{module.lower()}"
    matches = [
        ident for ident, ref in refs.items()
        if ref.get("url", "").lower() == suffix or ref.get("title") == module
    ]
    if len(matches) != 1:
        raise SystemExit(f"Expected 1 reference for {module}, got {matches}")
    return matches[0]

swiftduet = find_ref("SwiftDuet")
swiftduet_testing = find_ref("SwiftDuetTesting")
cassette = find_ref("Cassette")
cassette_packing = find_ref("CassettePacking")
loopback_redirect = find_ref("LoopbackRedirect")
swiftduet_bundler = find_ref("SwiftDuetBundler")

data["abstract"] = [
    {
        "type": "text",
        "text": "Native, multi-platform desktop applications in Swift with a web frontend.",
    }
]
data.pop("primaryContentSections", None)
data["topicSections"] = [
    {
        "title": "SwiftDuet",
        "anchor": "swiftduet",
        "identifiers": [swiftduet],
    },
    {
        "title": "Cassette",
        "anchor": "cassette",
        "identifiers": [cassette, cassette_packing],
    },
    {
        "title": "Testing",
        "anchor": "testing",
        "identifiers": [swiftduet_testing],
    },
    {
        "title": "Goodies",
        "anchor": "goodies",
        "identifiers": [loopback_redirect],
    },
    {
        "title": "Tools",
        "anchor": "tools",
        "identifiers": [swiftduet_bundler],
    },
]

path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
EOF

# DocC has no page at the root of the site, so it leads to the list of modules.
echo '<!doctype html><meta charset="utf-8"><title>SwiftDuet</title><meta http-equiv="refresh" content="0; url=documentation/">' \
    > $site/index.html

# DocC's pages load their data with absolute paths, so they need a server, not file:// URLs.
port=${1:-$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')}
url=http://localhost:$port/documentation/

python3 -m http.server $port --bind 127.0.0.1 --directory $site > /dev/null 2>&1 &
server=$!
trap 'kill $server 2> /dev/null' EXIT INT TERM

# Waits for the server before opening the page.
for _ in {1..50}; do
    curl -s -o /dev/null $url && break
    sleep 0.1
done

echo "SwiftDuet $version's documentation is at $url (Ctrl-C stops the server)."
open $url
wait $server
