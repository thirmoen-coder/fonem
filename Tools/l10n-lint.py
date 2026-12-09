#!/usr/bin/env python3
# ============================================================
#  Checks the English translation.
#
#    python3 Tools/l10n-lint.py                      the whole app
#    python3 Tools/l10n-lint.py Sources/X.swift        only the keys in these files
#    python3 Tools/l10n-lint.py --build out.strings  writes the merged table
#    python3 Tools/l10n-lint.py --untranslated       lists Norwegian text that is not inside t("…")
#
#  (--bygg and --uoversatt are still accepted as aliases for --build and --untranslated.)
#
#  Finds every t("…") in Sources/*.swift, computes the key the same way
#  Localization.swift does ({1}, {2} … for interpolated values), and checks it
#  against Localization/en/*.strings:
#    – every key has a translation
#    – the translation uses the same placeholders as the key
#    – the same key does not have two different translations
#    – no translations are left over without being used
#  Exits with code 1 when something is missing or wrong.
#
#  A line in Swift with the comment marker "lang: ok" (or the older
#  "språk: ok") is skipped by --untranslated.
# ============================================================
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE = os.path.join(ROOT, "Sources")
TABLES = os.path.join(ROOT, "Localization", "en")
SKIP = {"Tests.swift"}
OK_MARKERS = ("lang: ok", "språk: ok")


class LintError(Exception):
    pass


def read_literal(s, i):
    """s[i] is the quote that opens a plain Swift string. Returns (key, number of values, end)."""
    if s.startswith('"""', i):
        raise LintError("multi-line string (\"\"\") cannot be used in t()")
    i += 1
    out = []
    count = 0
    while True:
        if i >= len(s):
            raise LintError("the string is not terminated")
        c = s[i]
        if c == '"':
            return "".join(out), count, i + 1
        if c == "\n":
            raise LintError("line break in the middle of the string")
        if c != "\\":
            out.append(c)
            i += 1
            continue
        d = s[i + 1]
        if d == "(":
            i = skip_expression(s, i + 2)
            count += 1
            out.append("{%d}" % count)
        elif d == "n":
            out.append("\n"); i += 2
        elif d == "t":
            out.append("\t"); i += 2
        elif d == "r":
            out.append("\r"); i += 2
        elif d == "0":
            out.append("\0"); i += 2
        elif d in "\"'\\":
            out.append(d); i += 2
        elif d == "u":
            m = re.match(r"u\{([0-9a-fA-F]+)\}", s[i + 1:])
            if not m:
                raise LintError("unknown \\u sequence")
            out.append(chr(int(m.group(1), 16)))
            i += 1 + m.end()
        else:
            raise LintError("unknown escape \\%s" % d)


def skip_expression(s, i):
    """i is right after "\\(". Returns the position after the closing parenthesis."""
    depth = 1
    while depth > 0:
        if i >= len(s):
            raise LintError("\\( is not terminated")
        c = s[i]
        if c == '"':
            _, _, i = read_literal(s, i)
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
        i += 1
    return i


T_CALL = re.compile(r'(?<![A-Za-z0-9_.])t\(\s*"')


def without_comments(text):
    """Replaces // … and /* … */ with spaces (same length), without touching strings."""
    out = list(text)
    i = 0
    n = len(text)
    while i < n:
        c = text[i]
        if c == '"':
            if text.startswith('"""', i):
                j = text.find('"""', i + 3)
                i = n if j < 0 else j + 3
                continue
            try:
                _, _, i = read_literal(text, i)
            except LintError:
                i += 1
            continue
        if text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            for k in range(i, j):
                out[k] = " "
            i = j
            continue
        if text.startswith("/*", i):
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
            for k in range(i, j):
                if out[k] != "\n":
                    out[k] = " "
            i = j
            continue
        i += 1
    return "".join(out)


def keys_in(path):
    """Every t("…") in the file: list of (key, number of values, line). Errors are collected in the second return value."""
    raw = open(path, encoding="utf-8").read()
    text = without_comments(raw)
    found, errors = [], []
    for m in T_CALL.finditer(text):
        start = m.end() - 1
        line = text.count("\n", 0, start) + 1
        try:
            key, count, end = read_literal(text, start)
        except LintError as e:
            errors.append("%s:%d: %s" % (os.path.relpath(path, ROOT), line, e))
            continue
        rest = text[end:end + 40].lstrip()
        if not rest.startswith(")"):
            errors.append("%s:%d: t() must take a single string literal and nothing else" % (os.path.relpath(path, ROOT), line))
            continue
        found.append((key, count, line))
    return found, errors


def read_strings(path):
    """Reads a .strings file: list of (key, value, line)."""
    s = open(path, encoding="utf-8").read()
    out = []
    i = 0
    n = len(s)

    def string(i):
        assert s[i] == '"'
        i += 1
        b = []
        while True:
            if i >= n:
                raise LintError("%s: the string is not terminated" % os.path.basename(path))
            c = s[i]
            if c == '"':
                return "".join(b), i + 1
            if c == "\\":
                d = s[i + 1]
                if d == "n":
                    b.append("\n")
                elif d == "t":
                    b.append("\t")
                elif d in "\"\\":
                    b.append(d)
                elif d == "U":
                    b.append(chr(int(s[i + 2:i + 6], 16)))
                    i += 4
                else:
                    raise LintError("%s:%d: unknown escape \\%s" % (os.path.basename(path), s.count("\n", 0, i) + 1, d))
                i += 2
                continue
            b.append(c)
            i += 1

    while i < n:
        c = s[i]
        if c.isspace():
            i += 1
        elif s.startswith("/*", i):
            j = s.find("*/", i + 2)
            if j < 0:
                raise LintError("%s: the comment is not terminated" % os.path.basename(path))
            i = j + 2
        elif s.startswith("//", i):
            j = s.find("\n", i)
            i = n if j < 0 else j
        elif c == '"':
            line = s.count("\n", 0, i) + 1
            k, i = string(i)
            m = re.match(r"\s*=\s*", s[i:])
            if not m or i + m.end() >= n or s[i + m.end()] != '"':
                raise LintError("%s:%d: expected = \"…\" after the key" % (os.path.basename(path), line))
            v, i = string(i + m.end())
            m = re.match(r"\s*;", s[i:])
            if not m:
                raise LintError("%s:%d: missing semicolon" % (os.path.basename(path), line))
            i += m.end()
            out.append((k, v, line))
        else:
            raise LintError("%s:%d: unexpected character %r" % (os.path.basename(path), s.count("\n", 0, i) + 1, c))
    return out


PLACEHOLDER = re.compile(r"\{(\d+)(?:\|[^|{}]*\|[^|{}]*)?\}")


def placeholders(s):
    return {int(m.group(1)) for m in PLACEHOLDER.finditer(s)}


def write_strings(pairs, path):
    def esc(s):
        return s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t")

    with open(path, "w", encoding="utf-8") as f:
        f.write("/* Built by Tools/l10n-lint.py from Localization/en/*.strings. Do not edit this file. */\n")
        for k in sorted(pairs):
            f.write('"%s" = "%s";\n' % (esc(k), esc(pairs[k])))


NORWEGIAN = re.compile(r"[æøåÆØÅ]")
WORD = re.compile(r"[A-Za-zæøåÆØÅ]{2,}")


def untranslated(paths):
    """Strings that look like Norwegian user-facing text but are not inside t("…")."""
    out = []
    for path in paths:
        raw = open(path, encoding="utf-8").read()
        text = without_comments(raw)
        lines = raw.split("\n")
        i = 0
        n = len(text)
        while i < n:
            if text[i] != '"':
                i += 1
                continue
            if text.startswith('"""', i):
                j = text.find('"""', i + 3)
                i = n if j < 0 else j + 3
                continue
            start = i
            try:
                key, _, i = read_literal(text, i)
            except LintError:
                i += 1
                continue
            line_no = text.count("\n", 0, start) + 1
            line = lines[line_no - 1]
            if any(marker in line for marker in OK_MARKERS):
                continue
            before = text[max(0, start - 12):start]
            if re.search(r'(?<![A-Za-z0-9_.])t\(\s*$', before):
                continue
            # log(…) is the app's own logging function in Sources/.
            if re.search(r"\b(log|logg|print|fatalError|assert|precondition)\(", line):
                continue
            clean = PLACEHOLDER.sub("", key)
            words = WORD.findall(clean)
            looks_norwegian = bool(NORWEGIAN.search(clean)) or (len(words) >= 2 and " " in clean.strip())
            if looks_norwegian:
                out.append("%s:%d: %s" % (os.path.relpath(path, ROOT), line_no, key[:90].replace("\n", "\\n")))
    return out


def main():
    args = sys.argv[1:]
    build_to = None
    for flag in ("--build", "--bygg"):
        if flag in args:
            n = args.index(flag)
            build_to = args[n + 1]
            del args[n:n + 2]
    show_untranslated = "--untranslated" in args or "--uoversatt" in args
    args = [a for a in args if a not in ("--untranslated", "--uoversatt")]
    all_files = sorted(f for f in glob.glob(os.path.join(SOURCE, "*.swift")) if os.path.basename(f) not in SKIP)
    paths = [os.path.abspath(a) for a in args] if args else all_files
    whole_app = not args

    if show_untranslated:
        found = untranslated(paths)
        print("\n".join(found))
        print("%d strings outside t()" % len(found))
        return 0

    errors = []
    used = {}
    for path in paths:
        found, e = keys_in(path)
        errors += e
        for key, count, line in found:
            used.setdefault(key, []).append((os.path.relpath(path, ROOT), line, count))

    table = {}
    where = {}
    try:
        for path in sorted(glob.glob(os.path.join(TABLES, "*.strings"))):
            for k, v, line in read_strings(path):
                location = "%s:%d" % (os.path.relpath(path, ROOT), line)
                if k in table and table[k] != v:
                    errors.append("%s: «%s» is translated differently in %s" % (location, k[:60], where[k]))
                table[k] = v
                where[k] = location
    except LintError as e:
        errors.append(str(e))

    missing = 0
    for key, locations in sorted(used.items()):
        path, line, count = locations[0]
        if key not in table:
            errors.append("%s:%d: missing translation: «%s»" % (path, line, key[:100].replace("\n", "\\n")))
            missing += 1
            continue
        expected = set(range(1, count + 1))
        got = placeholders(table[key])
        if not got <= expected:
            errors.append("%s: the translation uses %s, but the text only has %d values: «%s»" % (where[key], sorted(got - expected), count, key[:60]))
        elif expected - got:
            errors.append("%s: the translation is missing placeholder %s: «%s»" % (where[key], sorted(expected - got), key[:60]))
        if not table[key].strip():
            errors.append("%s: empty translation: «%s»" % (where[key], key[:60]))

    if whole_app:
        all_used = set(used)
        for k in sorted(set(table) - all_used):
            errors.append("%s: the translation is not used: «%s»" % (where[k], k[:80].replace("\n", "\\n")))

    for e in errors:
        print(e)
    print("%d texts in the code · %d translations · %d errors" % (len(used), len(table), len(errors)))
    if build_to and not errors:
        write_strings({k: table[k] for k in used}, build_to)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
