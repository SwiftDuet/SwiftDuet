#!/bin/zsh
#
# Sets the version of SwiftDuet, which its tool, sd-cli, prints with --version, everywhere it's
# written: in the code, in the documentation (including that of the code) that tells how to depend
# on SwiftDuet, and, when the website's repository is beside this one (../Learn), in the site and in
# its examples' packages.
# Usage: Scripts/SetVersion.sh X.Y.Z[-prerelease]
# Without an argument, prints the current version.
#
# A prerelease only changes the code: the documentation, the site and the examples tell readers how
# to depend on a release, so they follow the version only when it has no prerelease.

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

# The files whose text changed, and the places where the version should have been and wasn't.
changed=()
missing=()

# Applies a Perl substitution, such as 's#a#b#g', to a file, with the version in $ENV{SD_VERSION} and
# the next major version, which excludes the versions that `from:` accepts, in $ENV{SD_NEXT_MAJOR}.
# Records the file in `changed` if its text changed, and in `missing` if the substitution matched
# nothing, which means the file was rewritten in a way that this script doesn't know.
substitute() {
    local file=$1 substitution=$2 before
    before=$(shasum $file)
    if ! SD_VERSION=$version SD_NEXT_MAJOR="$(( ${version%%.*} + 1 )).0.0" \
        perl -0pi -e "\$n += $substitution; END { exit(\$n ? 0 : 3) }" $file; then
        missing+=($file)
    fi
    # A file that several substitutions change, such as the README, is listed once.
    if [[ $before != $(shasum $file) ]] && (( ! ${changed[(Ie)$file]} )); then
        changed+=($file)
    fi
}

# What a project writes to depend on SwiftDuet, on one line or on two as `Package.swift` does it.
dependency='s#(url:\s*"https://github\.com/SwiftDuet/SwiftDuet(?:\.git)?",\s*from:\s*")[^"]*(")#$1$ENV{SD_VERSION}$2#g'

# The code.
substitute $versionFile 's#^(public let swiftDuetVersion = ")[^"]*(")$#$1$ENV{SD_VERSION}$2#mg'

if [[ $version == *-* ]]; then
    echo "$version has a prerelease: the documentation, the site and the examples keep the release they have."
else
    # The documentation.
    substitute README.md $dependency
    substitute README.md 's#(`from: ")[^"]*("` accepts any version before `)[0-9]+\.0\.0(`)#$1$ENV{SD_VERSION}$2$ENV{SD_NEXT_MAJOR}$3#g'
    substitute Documentation/GeneratorManual.md $dependency
    substitute Sources/SwiftDuet/Application/WindowConfig/WindowConfiguration.swift $dependency
    substitute skills/swiftduet-project/SKILL.md $dependency
    # The version of the plugin that offers the skills, which keeps users on what they installed until it changes.
    substitute .claude-plugin/marketplace.json 's#("version":\s*")[^"]*(")#$1$ENV{SD_VERSION}$2#g'

    # The site, with the examples whose packages its lessons show.
    learn=../Learn
    if [[ -d $learn ]]; then
        substitute $learn/FrontendSource/src/site.ts 's#^(export const swiftDuetVersion = ")[^"]*(")$#$1$ENV{SD_VERSION}$2#mg'
        for package in $learn/Examples/*/Package.swift(N); do
            substitute $package $dependency
        done
    else
        echo "note: $learn isn't there, so the site and its examples keep the version they have."
    fi
fi

echo "SwiftDuet's version was $current, and is now $version."
if (( $#changed > 0 )); then
    echo "Changed ${#changed} file(s):"
    printf '  %s\n' $changed
fi
if (( $#missing > 0 )); then
    echo "warning: the version wasn't found where this script expects it in:" >&2
    printf '  %s\n' $missing >&2
    echo "error: fix those files, or teach this script how they are written, before committing and tagging." >&2
    exit 1
fi
echo "Commit, in SwiftDuet and, if it changed, in Learn; then tag SwiftDuet's commit: git tag $version"
