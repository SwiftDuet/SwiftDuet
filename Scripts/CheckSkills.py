#!/usr/bin/env python3
"""Validates SwiftDuet's public agent skills under skills/ against Package.swift and SwiftDuetVersion.

Checks:
1. Every skills/<name>/SKILL.md has frontmatter that a YAML parser accepts (for what skills use: plain, quoted and
   block scalars), with name == <name> and a non-empty description.
2. Every relative markdown link (./...) inside skills/**/*.md points to an existing file.
3. Every public product and trait declared in Package.swift is documented in skills/swiftduet-project/SKILL.md.
4. Every `from: "X.Y.Z"` dependency snippet in skills/swiftduet-project/SKILL.md matches SwiftDuetVersion
   (skipped when SwiftDuetVersion is a prerelease, matching Scripts/SetVersion.sh).
5. .claude-plugin/marketplace.json, which offers the skills as a Claude Code plugin, is valid JSON with a name, an
   owner and one plugin at the repository's root, which lists every skill under skills/ and no other, and whose
   version is SwiftDuetVersion (also skipped for a prerelease).
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SKILLS_DIR = ROOT / "skills"
PACKAGE_SWIFT = ROOT / "Package.swift"
VERSION_FILE = ROOT / "Sources/SwiftDuetVersion/SwiftDuetVersion.swift"
MARKETPLACE = ROOT / ".claude-plugin/marketplace.json"

# Characters that can't start a plain (unquoted) YAML scalar.
PLAIN_SCALAR_INDICATORS = tuple(",[]{}#&*!|>'\"%@`")


def parse_frontmatter(text: str) -> tuple[dict[str, str], list[str]] | None:
    """Reads the top-level `key: value` fields of a SKILL.md's YAML frontmatter.

    Python has no YAML parser of its own, so this reads only what skill frontmatter uses: plain and quoted scalars,
    on one line or continued on indented lines, and `|` or `>` block scalars. Beside the fields, it returns what a
    YAML parser would reject, such as a plain scalar containing ": ", since an agent that loads the skill with one
    would fail. Returns `None` when the file has no frontmatter.
    """
    match = re.match(r"^---\n(.*?)\n---\n", text, flags=re.DOTALL)
    if not match:
        return None
    problems: list[str] = []
    # Each entry is a top-level line and the indented or blank lines that continue it.
    entries: list[list[str]] = []
    for line in match.group(1).splitlines():
        if line.startswith((" ", "\t")) or not line.strip():
            if entries:
                entries[-1].append(line)
            elif line.strip():
                problems.append(f"indented line before any key: {line.strip()!r}")
        elif not line.startswith("#"):
            entries.append([line])
    fields: dict[str, str] = {}
    for first, *rest in entries:
        key, separator, value = first.partition(":")
        if not separator or (value and not value[0].isspace()):
            problems.append(f"{first!r} isn't `key: value`")
            continue
        key = key.strip()
        if key in fields:
            problems.append(f"{key}: appears twice")
        value = value.strip()
        continuation = [line.strip() for line in rest if line.strip()]
        if value.startswith(("|", ">")):
            fields[key] = ("\n" if value.startswith("|") else " ").join(continuation)
            continue
        value = " ".join([value, *continuation]).strip()
        if value.startswith('"'):
            try:
                # YAML's double-quoted escapes include JSON's, which is all skills need.
                fields[key] = str(json.loads(value))
            except ValueError:
                problems.append(f"{key}: the double-quoted value isn't closed, or has text after it or a bad escape")
        elif value.startswith("'"):
            inner = value[1:-1]
            if len(value) < 2 or not value.endswith("'") or "'" in inner.replace("''", ""):
                problems.append(f"{key}: the single-quoted value isn't closed, or has text after it")
            else:
                fields[key] = inner.replace("''", "'")
        else:
            if value.startswith(PLAIN_SCALAR_INDICATORS) or value.startswith(("- ", "? ", ": ")):
                problems.append(f"{key}: an unquoted value can't start with {value[0]!r}; quote it")
            elif ": " in value or value.endswith(":") or " #" in value:
                problems.append(f"{key}: an unquoted value can't contain ': ' or ' #'; quote it")
            fields[key] = value
    return fields, problems


def extract_package_products_and_traits(manifest: str) -> tuple[list[str], list[str]]:
    """Returns the names of the products and of the package's own traits that `Package.swift` declares."""
    products_block = re.search(r"products:\s*\[(.*?)\n\s*\],", manifest, flags=re.DOTALL)
    products = re.findall(r'name:\s*"([^"]+)"', products_block.group(1)) if products_block else []
    # Only `.trait(name:)` declares a trait: `traits:` also appears in conditions, such as `.when(traits: [...])`.
    traits = re.findall(r'\.trait\(\s*name:\s*"([^"]+)"', manifest)
    return products, traits


def current_version() -> str:
    """Returns `swiftDuetVersion` as `Sources/SwiftDuetVersion` writes it."""
    text = VERSION_FILE.read_text(encoding="utf-8")
    match = re.search(r'^public let swiftDuetVersion = "([^"]+)"$', text, flags=re.MULTILINE)
    if not match:
        raise RuntimeError(f"Could not read swiftDuetVersion from {VERSION_FILE}")
    return match.group(1)


def check_marketplace(skill_names: list[str], version: str) -> list[str]:
    """Returns what is wrong with `.claude-plugin/marketplace.json`, which offers the skills as a Claude Code plugin.

    The plugin is the repository's root and lists its skills one by one, so that only those load: Claude Code doesn't
    scan the default `skills/` directory of a plugin at a marketplace's root when the entry names skills. Its version
    pins what users have installed until the next release, as `Scripts/SetVersion.sh` changes it.
    """
    where = MARKETPLACE.relative_to(ROOT)
    try:
        marketplace = json.loads(MARKETPLACE.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return [f"{where} does not exist"]
    except ValueError as error:
        return [f"{where}: invalid JSON: {error}"]
    if not isinstance(marketplace, dict):
        return [f"{where}: isn't a JSON object"]

    errors: list[str] = []
    if not marketplace.get("name"):
        errors.append(f"{where}: missing name")
    owner = marketplace.get("owner")
    if not isinstance(owner, dict) or not owner.get("name"):
        errors.append(f"{where}: missing owner.name")
    plugins = marketplace.get("plugins")
    if not isinstance(plugins, list) or len(plugins) != 1 or not isinstance(plugins[0], dict):
        errors.append(f"{where}: plugins should hold one plugin, the SwiftDuet skills")
        return errors

    plugin = plugins[0]
    if not plugin.get("name"):
        errors.append(f"{where}: the plugin has no name")
    if plugin.get("source") != "./":
        errors.append(f"{where}: the plugin's source is {plugin.get('source')!r}, not './', the repository's root")
    listed = plugin.get("skills")
    expected = [f"./skills/{name}" for name in skill_names]
    if not isinstance(listed, list):
        errors.append(f"{where}: the plugin's skills should list {expected}")
    else:
        for path in expected:
            if path not in listed:
                errors.append(f"{where}: the plugin's skills don't list {path}")
        for path in listed:
            if path not in expected:
                errors.append(f"{where}: the plugin's skills list {path!r}, which isn't a skill under skills/")
    if "-" not in version and plugin.get("version") != version:
        errors.append(f"{where}: the plugin's version {plugin.get('version')!r} != swiftDuetVersion {version!r}")
    return errors


def main() -> int:
    """Runs every check, prints the errors, and returns the exit status."""
    errors: list[str] = []

    if not SKILLS_DIR.is_dir():
        print(f"error: {SKILLS_DIR} does not exist", file=sys.stderr)
        return 1

    skill_dirs = sorted(p for p in SKILLS_DIR.iterdir() if p.is_dir())
    if not skill_dirs:
        errors.append("no skill directories found under skills/")

    for skill_dir in skill_dirs:
        skill_md = skill_dir / "SKILL.md"
        if not skill_md.is_file():
            errors.append(f"{skill_dir.relative_to(ROOT)}: missing SKILL.md")
            continue
        text = skill_md.read_text(encoding="utf-8")
        parsed = parse_frontmatter(text)
        if parsed is None:
            errors.append(f"{skill_md.relative_to(ROOT)}: missing YAML frontmatter")
        else:
            fm, problems = parsed
            for problem in problems:
                errors.append(f"{skill_md.relative_to(ROOT)}: invalid YAML frontmatter: {problem}")
            if fm.get("name") != skill_dir.name:
                errors.append(
                    f"{skill_md.relative_to(ROOT)}: frontmatter name {fm.get('name')!r} != dir {skill_dir.name!r}"
                )
            if not fm.get("description"):
                errors.append(f"{skill_md.relative_to(ROOT)}: empty description")

    # Verify all relative markdown links resolve.
    for md in sorted(SKILLS_DIR.rglob("*.md")):
        text = md.read_text(encoding="utf-8")
        for target in re.findall(r"\]\((\./[^)#]+)", text):
            resolved = (md.parent / target).resolve()
            if not resolved.is_file():
                errors.append(f"{md.relative_to(ROOT)}: broken relative link {target}")

    # Verify Package.swift products, traits, and release version appear in swiftduet-project.
    project_skill = SKILLS_DIR / "swiftduet-project/SKILL.md"
    if project_skill.is_file():
        project_text = project_skill.read_text(encoding="utf-8")
        products, traits = extract_package_products_and_traits(PACKAGE_SWIFT.read_text(encoding="utf-8"))
        if not traits:
            errors.append("Package.swift: no `.trait(name:)` found; teach Scripts/CheckSkills.py how traits are written")
        for product in products:
            if f"`{product}`" not in project_text:
                errors.append(f"skills/swiftduet-project/SKILL.md: missing Package.swift product `{product}`")
        for trait in traits:
            if f"`{trait}`" not in project_text:
                errors.append(f"skills/swiftduet-project/SKILL.md: missing Package.swift trait `{trait}`")

        version = current_version()
        if "-" not in version:
            from_versions = re.findall(
                r'url:\s*"https://github\.com/SwiftDuet/SwiftDuet(?:\.git)?",\s*from:\s*"([^"]+)"',
                project_text,
            )
            if not from_versions:
                errors.append("skills/swiftduet-project/SKILL.md: missing SwiftDuet dependency `from:` snippet")
            for found in from_versions:
                if found != version:
                    errors.append(
                        f"skills/swiftduet-project/SKILL.md: dependency from: {found!r} != swiftDuetVersion {version!r}"
                    )
    else:
        errors.append("missing skills/swiftduet-project/SKILL.md")

    errors += check_marketplace([skill_dir.name for skill_dir in skill_dirs], current_version())

    if errors:
        for err in errors:
            print(f"CheckSkills: error: {err}", file=sys.stderr)
        return 1

    print(
        f"CheckSkills: OK ({len(skill_dirs)} skills verified against Package.swift, version {current_version()} "
        f"and {MARKETPLACE.relative_to(ROOT)})"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
