#!/usr/bin/env python3
# ============================================================
#  Sjekker oversettelsen til engelsk.
#
#    python3 Verktoy/sprak-lint.py                 hele appen
#    python3 Verktoy/sprak-lint.py Kilde/X.swift   bare nøklene i disse filene
#    python3 Verktoy/sprak-lint.py --bygg ut.strings   skriver den samlede tabellen
#    python3 Verktoy/sprak-lint.py --uoversatt     lister norsk tekst som ikke står i t("…")
#
#  Finner hver t("…") i Kilde/*.swift, regner ut nøkkelen slik
#  Sprak.swift gjør det ({1}, {2} … for verdier som settes inn),
#  og sjekker mot Sprak/en/*.strings:
#    – hver nøkkel har en oversettelse
#    – oversettelsen bruker de samme plassholderne som nøkkelen
#    – samme nøkkel har ikke to ulike oversettelser
#    – ingen oversettelser står igjen uten å være i bruk
#  Avslutter med kode 1 når noe mangler eller er feil.
# ============================================================
import glob
import os
import re
import sys

ROT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KILDE = os.path.join(ROT, "Kilde")
TABELLER = os.path.join(ROT, "Sprak", "en")
HOPP_OVER = {"Test.swift"}


class Feil(Exception):
    pass


def les_literal(s, i):
    """s[i] er anførselstegnet som åpner en vanlig Swift-streng. Gir (nøkkel, antall verdier, slutt)."""
    if s.startswith('"""', i):
        raise Feil("flerlinjet streng (\"\"\") kan ikke brukes i t()")
    i += 1
    ut = []
    antall = 0
    while True:
        if i >= len(s):
            raise Feil("strengen avsluttes ikke")
        c = s[i]
        if c == '"':
            return "".join(ut), antall, i + 1
        if c == "\n":
            raise Feil("linjeskift midt i strengen")
        if c != "\\":
            ut.append(c)
            i += 1
            continue
        d = s[i + 1]
        if d == "(":
            i = hopp_over_uttrykk(s, i + 2)
            antall += 1
            ut.append("{%d}" % antall)
        elif d == "n":
            ut.append("\n"); i += 2
        elif d == "t":
            ut.append("\t"); i += 2
        elif d == "r":
            ut.append("\r"); i += 2
        elif d == "0":
            ut.append("\0"); i += 2
        elif d in "\"'\\":
            ut.append(d); i += 2
        elif d == "u":
            m = re.match(r"u\{([0-9a-fA-F]+)\}", s[i + 1:])
            if not m:
                raise Feil("ukjent \\u-sekvens")
            ut.append(chr(int(m.group(1), 16)))
            i += 1 + m.end()
        else:
            raise Feil("ukjent escape \\%s" % d)


def hopp_over_uttrykk(s, i):
    """i står rett etter «\\(». Gir posisjonen etter den avsluttende parentesen."""
    dybde = 1
    while dybde > 0:
        if i >= len(s):
            raise Feil("\\( avsluttes ikke")
        c = s[i]
        if c == '"':
            _, _, i = les_literal(s, i)
            continue
        if c == "(":
            dybde += 1
        elif c == ")":
            dybde -= 1
        i += 1
    return i


T_KALL = re.compile(r'(?<![A-Za-z0-9_.])t\(\s*"')


def uten_kommentarer(tekst):
    """Bytter // … og /* … */ med mellomrom (samme lengde), uten å røre strenger."""
    ut = list(tekst)
    i = 0
    n = len(tekst)
    while i < n:
        c = tekst[i]
        if c == '"':
            if tekst.startswith('"""', i):
                j = tekst.find('"""', i + 3)
                i = n if j < 0 else j + 3
                continue
            try:
                _, _, i = les_literal(tekst, i)
            except Feil:
                i += 1
            continue
        if tekst.startswith("//", i):
            j = tekst.find("\n", i)
            j = n if j < 0 else j
            for k in range(i, j):
                ut[k] = " "
            i = j
            continue
        if tekst.startswith("/*", i):
            j = tekst.find("*/", i + 2)
            j = n if j < 0 else j + 2
            for k in range(i, j):
                if ut[k] != "\n":
                    ut[k] = " "
            i = j
            continue
        i += 1
    return "".join(ut)


def nokler_i(fil):
    """Alle t("…") i fila: liste av (nøkkel, antall verdier, linje). Feil samles i andre retur."""
    raa = open(fil, encoding="utf-8").read()
    tekst = uten_kommentarer(raa)
    funn, feil = [], []
    for m in T_KALL.finditer(tekst):
        start = m.end() - 1
        linje = tekst.count("\n", 0, start) + 1
        try:
            nokkel, antall, slutt = les_literal(tekst, start)
        except Feil as e:
            feil.append("%s:%d: %s" % (os.path.relpath(fil, ROT), linje, e))
            continue
        rest = tekst[slutt:slutt + 40].lstrip()
        if not rest.startswith(")"):
            feil.append("%s:%d: t() skal ha én tekstliteral og ikke noe mer" % (os.path.relpath(fil, ROT), linje))
            continue
        funn.append((nokkel, antall, linje))
    return funn, feil


def les_strings(fil):
    """Leser en .strings-fil: liste av (nøkkel, verdi, linje)."""
    s = open(fil, encoding="utf-8").read()
    ut = []
    i = 0
    n = len(s)

    def streng(i):
        assert s[i] == '"'
        i += 1
        b = []
        while True:
            if i >= n:
                raise Feil("%s: strengen avsluttes ikke" % os.path.basename(fil))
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
                    raise Feil("%s:%d: ukjent escape \\%s" % (os.path.basename(fil), s.count("\n", 0, i) + 1, d))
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
                raise Feil("%s: kommentaren avsluttes ikke" % os.path.basename(fil))
            i = j + 2
        elif s.startswith("//", i):
            j = s.find("\n", i)
            i = n if j < 0 else j
        elif c == '"':
            linje = s.count("\n", 0, i) + 1
            k, i = streng(i)
            m = re.match(r"\s*=\s*", s[i:])
            if not m or i + m.end() >= n or s[i + m.end()] != '"':
                raise Feil("%s:%d: venter = \"…\" etter nøkkelen" % (os.path.basename(fil), linje))
            v, i = streng(i + m.end())
            m = re.match(r"\s*;", s[i:])
            if not m:
                raise Feil("%s:%d: mangler semikolon" % (os.path.basename(fil), linje))
            i += m.end()
            ut.append((k, v, linje))
        else:
            raise Feil("%s:%d: uventet tegn %r" % (os.path.basename(fil), s.count("\n", 0, i) + 1, c))
    return ut


PLASS = re.compile(r"\{(\d+)(?:\|[^|{}]*\|[^|{}]*)?\}")


def plassholdere(s):
    return {int(m.group(1)) for m in PLASS.finditer(s)}


def skriv_strings(par, fil):
    def esc(s):
        return s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t")

    with open(fil, "w", encoding="utf-8") as f:
        f.write("/* Bygd av Verktoy/sprak-lint.py fra Sprak/en/*.strings. Ikke rediger denne fila. */\n")
        for k in sorted(par):
            f.write('"%s" = "%s";\n' % (esc(k), esc(par[k])))


NORSK = re.compile(r"[æøåÆØÅ]")
ORD = re.compile(r"[A-Za-zæøåÆØÅ]{2,}")


def uoversatt(filer):
    """Strenger som ser ut som norsk tekst til brukeren, men ikke står i t("…")."""
    ut = []
    for fil in filer:
        raa = open(fil, encoding="utf-8").read()
        tekst = uten_kommentarer(raa)
        linjer = raa.split("\n")
        i = 0
        n = len(tekst)
        while i < n:
            if tekst[i] != '"':
                i += 1
                continue
            if tekst.startswith('"""', i):
                j = tekst.find('"""', i + 3)
                i = n if j < 0 else j + 3
                continue
            start = i
            try:
                nokkel, _, i = les_literal(tekst, i)
            except Feil:
                i += 1
                continue
            linjenr = tekst.count("\n", 0, start) + 1
            linje = linjer[linjenr - 1]
            if "språk: ok" in linje:
                continue
            foran = tekst[max(0, start - 12):start]
            if re.search(r'(?<![A-Za-z0-9_.])t\(\s*$', foran):
                continue
            if re.search(r"\b(logg|print|fatalError|assert|precondition)\(", linje):
                continue
            ren = PLASS.sub("", nokkel)
            ordene = ORD.findall(ren)
            ser_norsk_ut = bool(NORSK.search(ren)) or (len(ordene) >= 2 and " " in ren.strip())
            if ser_norsk_ut:
                ut.append("%s:%d: %s" % (os.path.relpath(fil, ROT), linjenr, nokkel[:90].replace("\n", "\\n")))
    return ut


def main():
    arg = sys.argv[1:]
    bygg_til = None
    if "--bygg" in arg:
        n = arg.index("--bygg")
        bygg_til = arg[n + 1]
        del arg[n:n + 2]
    vis_uoversatt = "--uoversatt" in arg
    arg = [a for a in arg if a != "--uoversatt"]
    alle = sorted(f for f in glob.glob(os.path.join(KILDE, "*.swift")) if os.path.basename(f) not in HOPP_OVER)
    filer = [os.path.abspath(a) for a in arg] if arg else alle
    hele = not arg

    if vis_uoversatt:
        funn = uoversatt(filer)
        print("\n".join(funn))
        print("%d strenger utenfor t()" % len(funn))
        return 0

    feil = []
    brukt = {}
    for fil in filer:
        funn, f = nokler_i(fil)
        feil += f
        for nokkel, antall, linje in funn:
            brukt.setdefault(nokkel, []).append((os.path.relpath(fil, ROT), linje, antall))

    tabell = {}
    hvor = {}
    try:
        for fil in sorted(glob.glob(os.path.join(TABELLER, "*.strings"))):
            for k, v, linje in les_strings(fil):
                sted = "%s:%d" % (os.path.relpath(fil, ROT), linje)
                if k in tabell and tabell[k] != v:
                    feil.append("%s: «%s» er oversatt på en annen måte i %s" % (sted, k[:60], hvor[k]))
                tabell[k] = v
                hvor[k] = sted
    except Feil as e:
        feil.append(str(e))

    mangler = 0
    for nokkel, steder in sorted(brukt.items()):
        fil, linje, antall = steder[0]
        if nokkel not in tabell:
            feil.append("%s:%d: mangler oversettelse: «%s»" % (fil, linje, nokkel[:100].replace("\n", "\\n")))
            mangler += 1
            continue
        ventet = set(range(1, antall + 1))
        fikk = plassholdere(tabell[nokkel])
        if not fikk <= ventet:
            feil.append("%s: oversettelsen bruker %s, men teksten har bare %d verdier: «%s»" % (hvor[nokkel], sorted(fikk - ventet), antall, nokkel[:60]))
        elif ventet - fikk:
            feil.append("%s: oversettelsen mangler plassholder %s: «%s»" % (hvor[nokkel], sorted(ventet - fikk), nokkel[:60]))
        if not tabell[nokkel].strip():
            feil.append("%s: tom oversettelse: «%s»" % (hvor[nokkel], nokkel[:60]))

    if hele:
        alle_brukt = set(brukt)
        for k in sorted(set(tabell) - alle_brukt):
            feil.append("%s: oversettelsen brukes ikke: «%s»" % (hvor[k], k[:80].replace("\n", "\\n")))

    for f in feil:
        print(f)
    print("%d tekster i koden · %d oversettelser · %d feil" % (len(brukt), len(tabell), len(feil)))
    if bygg_til and not feil:
        skriv_strings({k: tabell[k] for k in brukt}, bygg_til)
    return 1 if feil else 0


if __name__ == "__main__":
    sys.exit(main())
