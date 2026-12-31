#!/usr/bin/env python3
"""Prüft ohne Mac, ob die Bestandteile beider Apps zusammenpassen (die Oberfläche übersetzt nur Xcode).

    tools/check.py

- Syntax jeder Datei je Bestandteil, mit und ohne KUNDEN (swiftc -parse; Swift aus $SWIFTC, PATH oder $CSERP_WERKZEUGE/swift)
- jeder verwendete Typ und jeder statische Zugriff (Typ.name) muss in den Quellen desselben Bestandteils oder in CsKit stehen
- cs.ERP enthält keine Funktionen für Mitarbeiter:innen (Standort, CarPlay, …)
Findet nicht alles, was der Compiler findet; der Build auf GitHub bleibt maßgeblich. Benötigt PyYAML.
"""
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
os.chdir(ROOT)
DECL = re.compile(r"\b(?:struct|class|enum|protocol|actor|typealias)\s+([A-Z]\w*)")
FUNC = re.compile(r"\bfunc (\w+)")
# Namen, die auch Parameter oder Funktionen von Apple tragen
COMMON = {"actions", "pair", "invalidate", "alert", "block", "late", "change", "draw", "register"}
PRIVATE = re.compile(r"^(?:@\w+ )*(?:private|fileprivate) (?:final )?(?:struct|class|enum|func|let|var) (\w+)", re.M)
# übliche Namen für Objekte in den Ansichten
OBJECTS = {"repo": "Repo", "nav": "Nav", "phone": "Phone", "Repo.shared": "Repo", "Nav.shared": "Nav", "Phone.shared": "Phone"}
FORBIDDEN = ["CLLocationManager", "import CoreLocation", "import CarPlay", "import ActivityKit", "import FileProvider", "/api/v1/einsatz", "/api/v1/kunden"]


def swiftc():
    local = Path(os.environ.get("CSERP_WERKZEUGE", "/nonexistent")) / "swift/usr/bin/swiftc"
    return os.environ.get("SWIFTC") or shutil.which("swiftc") or (str(local) if local.exists() else None)


def strip(text):
    """Kommentare und Text entfernen, Einsetzungen \\(…) in Texten behalten."""
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    out, i, stack = [], 0, []           # stack: Klammertiefe je offener Einsetzung
    mode = "code"
    while i < len(text):
        c = text[i]
        if mode == "code":
            if text.startswith("//", i):
                i = text.find("\n", i) if "\n" in text[i:] else len(text)
                continue
            if c == '"':
                mode = "str"
            elif stack and c == "(":
                stack[-1] += 1; out.append(c)
            elif stack and c == ")":
                stack[-1] -= 1
                if stack[-1] == 0:
                    stack.pop(); mode = "str"; out.append(" ")
                else:
                    out.append(c)
            else:
                out.append(c)
            i += 1
        else:
            if text.startswith("\\(", i):
                stack.append(1); mode = "code"; out.append(" "); i += 2
            elif c == "\\":
                i += 2
            else:
                if c == '"':
                    mode = "code"; out.append(" _ ")
                i += 1
    return "".join(out)


def active(text, flags):
    """#if KUNDEN / #if !KUNDEN / #else / #endif auswerten; andere Bedingungen bleiben stehen."""
    out, stack = [], []
    for line in text.split("\n"):
        s = line.strip()
        if s.startswith("#if"):
            cond = s[3:].strip()
            stack.append({"KUNDEN": "KUNDEN" in flags, "!KUNDEN": "KUNDEN" not in flags}.get(cond))
        elif s.startswith("#else") and stack:
            stack[-1] = None if stack[-1] is None else not stack[-1]
        elif s.startswith("#endif") and stack:
            stack.pop()
        elif all(x is not False for x in stack):
            out.append(line)
    return "\n".join(out)


def members(text):
    """Typ → alle darin (auch in Erweiterungen) vereinbarten Namen, grob über die Klammertiefe."""
    found = {}
    for m in re.finditer(r"\b(?:struct|class|enum|actor|extension)\s+([A-Z]\w*)[^{\n]*\{", text):
        depth, i = 1, m.end()
        while depth and i < len(text):
            depth += {"{": 1, "}": -1}.get(text[i], 0); i += 1
        body = text[m.end():i]
        names = re.findall(r"\b(?:func|let|var|struct|class|enum)\s+(\w+)", body)
        for case in re.findall(r"^\s*case ([a-z]\w*(?:\([^\n]*\))?(?:\s*=[^\n:]*)?(?:,[^\n:]*)*)$", body, re.M):
            names += re.findall(r"(?:^|,)\s*(\w+)", re.sub(r"\([^)]*\)", "", case))
        found.setdefault(m[1], set()).update(names)
    return found


def main():
    project = yaml.safe_load(Path("project.yml").read_text())
    kit = "\n".join(strip(p.read_text()) for p in Path("CsKit/Sources").rglob("*.swift"))
    kit_types = set(DECL.findall(kit)); kit_members = members(kit)
    sources, errors, checked = {}, [], set()
    for name, t in project["targets"].items():
        flags = "KUNDEN" if "KUNDEN" in str(t["settings"]["base"].get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "")) else ""
        files = []
        for s in t["sources"]:
            p = Path(s)
            if not p.exists():
                errors.append(f"{name}: Quelle {s} fehlt"); continue
            files += [p] if p.is_file() else sorted(p.rglob("*.swift"))
        sources[name] = (flags, {f: strip(active(f.read_text(), flags)) for f in files})
    everywhere, functions = set(), set()
    for _, files in sources.values():
        for text in files.values():
            everywhere |= set(DECL.findall(text)); functions |= set(FUNC.findall(text))
    used_files = {f for _, files in sources.values() for f in files}
    for f in ROOT.rglob("*.swift"):
        r = f.relative_to(ROOT)
        if r.parts[0] not in ("CsKit", "build", ".build") and r not in used_files:
            errors.append(f"{r} gehört zu keinem Bestandteil")
    tool = swiftc()
    for name, (flags, files) in sources.items():
        text = "\n".join(files.values())
        types = set(DECL.findall(text)) | kit_types
        names = members(text)
        for k, v in kit_members.items():
            names.setdefault(k, set()).update(v)
        dup = [d for d in set(re.findall(r"^(?:final )?(?:struct|class|enum) (\w+)", text, re.M)) if len(re.findall(rf"^(?:final )?(?:struct|class|enum) {d}\b", text, re.M)) > 1]
        errors += [f"{name}: {d} doppelt" for d in dup]
        missing = functions - set(FUNC.findall(text)) - set(FUNC.findall(kit)) - COMMON
        private = {n: f for f, body in files.items() for n in PRIVATE.findall(body)}
        for f, body in files.items():
            for w in sorted(set(re.findall(r"\b([a-z]\w+)\(", body)) & missing):
                errors.append(f"{name}: {f} ruft {w}() auf, das es dort nicht gibt")
            for w, home in private.items():
                if home != f and re.search(rf"(?<!\.)\b{w}\b", body) and not re.search(rf"\b(?:let|var|func|struct|enum|class) {w}\b|\b{w}:", body):
                    errors.append(f"{name}: {f} verwendet {w}, das in {home} privat ist")
            for obj, ty in OBJECTS.items():
                if obj == "phone" and "phone = Phone.shared" not in body:
                    continue                    # sonst eine Rufnummer
                for mem in set(re.findall(rf"(?<![.\w]){re.escape(obj)}\.([a-z]\w*)", body)):
                    if ty in names and mem not in names[ty]:
                        errors.append(f"{name}: {f}: {obj}.{mem} fehlt")
            for w in sorted(set(re.findall(r"\b[A-Z]\w+", body)) & (everywhere - types)):
                errors.append(f"{name}: {f} verwendet {w}, das es dort nicht gibt")
            for ty, mem in sorted(set(re.findall(r"(?<![.\w])([A-Z]\w+)\.(?:shared\.)?([a-z]\w*)", body))):
                if ty in names and ty in (everywhere | kit_types) and mem not in names[ty] | {"init", "self", "allCases", "shared", "updateAppShortcutParameters"}:
                    errors.append(f"{name}: {f}: {ty}.{mem} fehlt")
            if flags:
                raw = f.read_text() if f.parts[0] == "Kunden" else body
                errors += [f"{name}: {f} enthält {x}" for x in FORBIDDEN if x in raw]
        if tool:
            r = subprocess.run([tool, "-parse", *(["-D", flags] if flags else []), *map(str, files)], capture_output=True, text=True)
            errors += [f"{name}: {line}" for line in r.stderr.splitlines() if "error:" in line]
        checked.add(name)
        print(f"{name}: {len(files)} Dateien" + (" (KUNDEN)" if flags else ""))
    if not tool:
        errors.append("swiftc nicht gefunden – Syntax nicht geprüft")
    print("\n".join(dict.fromkeys(errors)) or "Alles passt.")
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
