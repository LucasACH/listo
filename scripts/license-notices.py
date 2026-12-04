"""Collects the license notices of the source files that went into a build, for scripts/build-tmux.sh.

Usage: license-notices.py [--head FILE --out FILE | --check LICENSE] [--skip FILE]... --root DIR OBJECT... [--root DIR OBJECT...]

Every OBJECT (an object file name relative to its --root) is mapped to the source it was compiled
from, and the headers the compiler read for it are added (from the dependency file the build left
beside it). The license comments at the start of each of those files are copied word for word, with
only the comment marks removed.

  --head FILE --out FILE  writes OUT: the text of HEAD, then each distinct notice with the files it
                          covers. A file with no notice at its start fails the run
  --check LICENSE         for a library whose own license file stands for its files: fails if a
                          copyright holder named anywhere in a compiled file is not named in LICENSE
  --skip FILE             a header the build generates, which has no notice of its own
"""
import os
import re
import sys

MARK = "PER-FILE NOTICES"
LINE = "=" * 78


def leading_comments(text):
    found, pos = [], 0
    while True:
        m = re.compile(r"\s*/\*(.*?)\*/", re.S).match(text, pos)
        if not m:
            return found
        found.append(m.group(1))
        pos = m.end()


def read(path):
    if not os.path.exists(path):
        return ""
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def notices_of(text):
    """The license comments at the start of a file, as plain text."""
    found = []
    for block in leading_comments(text):
        block = re.sub(r"^[-*=]*[ \t]*\n", "", block)  # the dash of a "/*-" comment
        lines = [re.sub(r"^[ \t]*\* ?", "", l).rstrip() if l.lstrip().startswith("*") else l.strip()
                 for l in block.split("\n")]
        text = "\n".join(lines).strip("\n")
        if re.search(r"public domain", text, re.I) or (re.search(r"copyright", text, re.I) and
                                                       re.search(r"permission|redistribut|licen[cs]e|used freely", text, re.I)):
            found.append(text)
    return found


def dependencies(root, obj):
    stem = obj[:-2]
    deps = os.path.join(os.path.dirname(stem), ".deps", os.path.basename(stem))
    for dep in (stem + ".d", deps + ".Po", deps + ".Plo"):
        if os.path.exists(os.path.join(root, dep)):
            names = read(os.path.join(root, dep)).replace("\\\n", " ").split(":", 1)[1].split()
            return [os.path.normpath(n) for n in names if not os.path.isabs(n) and os.path.exists(os.path.join(root, n))]
    return []


def holders(text):
    """The names on the copyright lines of a text."""
    found = set()
    lines = [re.sub(r"^\s*(?:/\*|\*|//)*", "", l) for l in text.split("\n")]
    for i, line in enumerate(lines):
        m = re.match(r"\s*copyright\s*(?:\(c\)|©|(?=\d))\s*(?:[\d,\- ]*\d)?\s*(.*)", line, re.I)
        if m:
            name = m.group(1) or (lines[i + 1] if i + 1 < len(lines) else "")
            name = re.sub(r"\s*(<.*|all rights.*|\*/.*)|(?<=[a-z]{2})\.(\s.*)?$", "", name.strip(), flags=re.I).strip(" ,")
            if name:
                found.add(name)
    return found


def main(argv):
    opts, skip, roots = {}, set(), []
    while argv:
        arg = argv.pop(0)
        if arg == "--skip":
            skip.add(argv.pop(0))
        elif arg in ("--head", "--out", "--check"):
            opts[arg] = argv.pop(0)
        elif arg == "--root":
            roots.append((argv.pop(0), []))
        else:
            roots[-1][1].append(arg)
    notices, missing, named, total = {}, set(), set(), set()
    for root, objects in roots:
        files = set()
        for obj in objects:
            files.update([os.path.normpath(obj[:-2] + ".c")] + dependencies(root, obj))
        for name in sorted(files - skip):
            text = read(os.path.join(root, name))
            texts = notices_of(text)
            # A parser generated from a .y file carries the license of the .y file.
            if not texts and name.endswith(".c"):
                texts = notices_of(read(os.path.join(root, name[:-2] + ".y")))
            for t in texts:
                notices.setdefault(" ".join(t.split()), (t, set()))[1].add(name)
            if not texts:
                missing.add(name)
            named |= holders(text)
            total.add(name)
    if not total:
        sys.exit("no compiled source files were found")
    check, out = opts.get("--check"), opts.get("--out")
    if check:
        known = " ".join(read(check).lower().split())
        # "A, B, C and other contributors" is covered when the license file names the first and has that phrase too.
        parts = [re.split(r",| and ", h)[:1 if re.search(r"other contributors$", h) else None] for h in named]
        gap = {n for p in parts for n in p if " ".join(n.lower().split()) not in known}
        if gap:
            sys.exit("not named in %s: %s" % (check, "; ".join(sorted(gap))))
        print("%d files checked, every copyright holder is named in the license file; no notice at the start of: %s"
              % (len(total), ", ".join(sorted(missing)) or "none"))
        return
    if missing:
        sys.exit("a compiled file has no license notice at its start: " + ", ".join(sorted(missing)))
    ordered = sorted(notices.values(), key=lambda n: min(n[1]))
    body = [read(opts["--head"]).rstrip("\n"), "", LINE, MARK, LINE, "",
            "The text above is the license file that comes with the source. Below is each distinct",
            "notice found at the start of the source files compiled into the binary, and of the",
            "headers they include, copied from the sources without change, with the files it",
            "covers. Listo's build generates it from the sources it compiled.", ""]
    for n, (text, covered) in enumerate(ordered, 1):
        body += [LINE, "Notice %d of %d, covering:" % (n, len(ordered))] + ["  " + c for c in sorted(covered)] + ["", text, ""]
    with open(out, "w", encoding="utf-8") as f:
        f.write("\n".join(body))
    print("%d files, %d distinct notices, holders: %s" % (len(total), len(ordered), "; ".join(sorted({h for t, _ in ordered for h in holders(t)}))))


main(sys.argv[1:])
