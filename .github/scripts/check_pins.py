#!/usr/bin/env python3
"""OpenVision OC: fail when any dependency floats (docs/fork/PLAN.md section 12, the pin check).

1. Every remote package in project.yml uses exactVersion or revision.
2. The committed project.pbxproj asks for the same versions and revisions.
3. The app's Package.resolved is committed and agrees with project.yml.
4. Packages/OVCore/Package.swift pins every dependency with exact: or revision:, and its
   Package.resolved is committed and agrees.
5. Every action under .github is local or pinned to a full commit SHA, and every container
   image is pinned by digest.
"""

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = ROOT / "project.yml"
PBXPROJ = ROOT / "OpenVision.xcodeproj" / "project.pbxproj"
APP_RESOLVED = ROOT / "OpenVision.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
CORE_MANIFEST = ROOT / "Packages/OVCore/Package.swift"
CORE_RESOLVED = ROOT / "Packages/OVCore/Package.resolved"
FLOATING_KEYS = ("from", "majorVersion", "minorVersion", "branch", "minVersion", "maxVersion", "version")

errors: list[str] = []


def error(message: str) -> None:
    errors.append(message)
    print(f"::error::{message}")


def rel(path: Path) -> str:
    return path.relative_to(ROOT).as_posix()


def load_spec() -> dict:
    try:
        import yaml  # PyYAML, when it's installed
    except ImportError:
        out = subprocess.run(["yq", "-o=json", ".", str(SPEC)], check=True, capture_output=True, text=True)
        return json.loads(out.stdout)
    return yaml.safe_load(SPEC.read_text(encoding="utf-8"))


def normalize(url: str) -> str:
    url = url.strip().strip('"').lower().rstrip("/")
    return url[:-4] if url.endswith(".git") else url


def is_committed(path: Path) -> bool:
    result = subprocess.run(["git", "ls-files", "--error-unmatch", rel(path)], cwd=ROOT, capture_output=True)
    return path.exists() and result.returncode == 0


def resolved_pins(path: Path) -> dict[str, dict]:
    data = json.loads(path.read_text(encoding="utf-8"))
    return {normalize(pin["location"]): pin["state"] for pin in data.get("pins", [])}


def check_against_resolved(path: Path, pins: dict[str, tuple[str, str, str]], what: str) -> None:
    if not is_committed(path):
        error(f"{rel(path)} isn't committed. Commit the one CI uploads (see CLAUDE.md).")
        return
    resolved = resolved_pins(path)
    for url, (name, kind, value) in sorted(pins.items()):
        state = resolved.get(url)
        if state is None:
            error(f"{rel(path)} has no pin for {name} ({what} asks for {kind} {value})")
        elif state.get(kind) != value:
            error(f"{rel(path)} has {name} at {kind} {state.get(kind)}, but {what} asks for {value}")


# 1. project.yml
spec_pins: dict[str, tuple[str, str, str]] = {}
for name, package in (load_spec().get("packages") or {}).items():
    if "path" in package:
        continue  # local packages (Vendor/, Packages/) have no version
    url = package.get("url") or f"https://github.com/{package.get('github', '')}"
    floating = [key for key in FLOATING_KEYS if key in package]
    if floating:
        error(f"project.yml: {name} uses {', '.join(floating)}; pin it with exactVersion or revision")
    pinned = [key for key in ("exactVersion", "revision") if key in package]
    if len(pinned) != 1:
        error(f"project.yml: {name} needs exactly one of exactVersion or revision")
        continue
    kind = "version" if pinned[0] == "exactVersion" else "revision"
    spec_pins[normalize(url)] = (name, kind, str(package[pinned[0]]))

# 2. project.pbxproj
reference = re.compile(
    r'/\* XCRemoteSwiftPackageReference "(?P<name>[^"]+)" \*/ = \{\s*'
    r"isa = XCRemoteSwiftPackageReference;\s*"
    r'repositoryURL = "?(?P<url>[^";]+)"?;\s*'
    r"requirement = \{(?P<requirement>[^}]*)\};"
)
pbx_urls = set()
for match in reference.finditer(PBXPROJ.read_text(encoding="utf-8")):
    name, url = match["name"], normalize(match["url"])
    pbx_urls.add(url)
    fields = dict(re.findall(r"(\w+) = \"?([^\";]+)\"?;", match["requirement"]))
    kind = fields.get("kind")
    if kind not in ("exactVersion", "revision"):
        error(f"{rel(PBXPROJ)}: {name} has requirement kind {kind}; regenerate the project from project.yml")
        continue
    value = fields.get("version" if kind == "exactVersion" else "revision")
    expected = spec_pins.get(url)
    if expected and (expected[1], expected[2]) != ("version" if kind == "exactVersion" else "revision", value):
        error(f"{rel(PBXPROJ)}: {name} is {kind} {value}, but project.yml says {expected[1]} {expected[2]}")
for url, (name, _, _) in sorted(spec_pins.items()):
    if url not in pbx_urls:
        error(f"{rel(PBXPROJ)} has no reference to {name}; regenerate the project from project.yml")

# 3. The app's Package.resolved
check_against_resolved(APP_RESOLVED, spec_pins, "project.yml")

# 4. OVCore
core_pins: dict[str, tuple[str, str, str]] = {}
for match in re.finditer(r"\.package\((.*?)\)", CORE_MANIFEST.read_text(encoding="utf-8"), re.S):
    args = match.group(1)
    if "path:" in args:
        continue
    url = re.search(r'url:\s*"([^"]+)"', args)
    pin = re.search(r'\b(exact|revision):\s*"([^"]+)"', args)
    if not url or not pin:
        error(f"{rel(CORE_MANIFEST)}: .package({' '.join(args.split())}) isn't pinned with exact: or revision:")
        continue
    kind = "version" if pin.group(1) == "exact" else "revision"
    core_pins[normalize(url.group(1))] = (url.group(1).rsplit("/", 1)[-1], kind, pin.group(2))
check_against_resolved(CORE_RESOLVED, core_pins, rel(CORE_MANIFEST))

# 5. Actions and container images
for path in sorted((ROOT / ".github").rglob("*.y*ml")):
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        uses = re.match(r"^\s*(?:-\s*)?uses:\s*['\"]?([^\s'\"#]+)", line)
        if uses and not uses.group(1).startswith(("./", "docker://")):
            if not re.fullmatch(r"[\w.-]+/[\w./-]+@[0-9a-f]{40}", uses.group(1)):
                error(f"{rel(path)}:{number}: {uses.group(1)} isn't pinned to a full commit SHA")
        image = re.match(r"^\s*image:\s*['\"]?([^\s'\"#]+)", line)
        if image and "@sha256:" not in image.group(1):
            error(f"{rel(path)}:{number}: image {image.group(1)} isn't pinned by digest")

if errors:
    print(f"\n{len(errors)} pin problem(s).")
    sys.exit(1)
print("Every dependency is pinned:")
for _, (name, kind, value) in sorted(spec_pins.items()) + sorted(core_pins.items()):
    print(f"  {name}: {kind} {value}")
