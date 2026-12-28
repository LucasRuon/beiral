"""Swift string literals, for the translation checks (strings-check.sh and portuguese-baseline.py)."""
import re

def literals(src):
    """(start, raw) of every outermost Swift string literal; comments are skipped."""
    return ((start, src[start:end]) for start, end, comment in tokens(src) if not comment)


def code_only(src):
    """The source with its comments and literals blanked, so that a search finds only code, at the same positions."""
    for start, end, _ in tokens(src):
        src = src[:start] + " " * (end - start) + src[end:]
    return src


def tokens(src):
    """(start, end, whether it is a comment) of every comment and outermost literal."""
    opening = re.compile(r'(#*)("""|")')
    i, n = 0, len(src)
    while i < n:
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j < 0 else j
            yield i, j, True
            i = j
            continue
        if src.startswith("/*", i):
            start, depth, i = i, 1, i + 2
            while i < n and depth:
                if src.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                elif src.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                else:
                    i += 1
            yield start, i, True
            continue
        match = opening.match(src, i)
        if match:
            end = scan(src, i, match)
            yield i, end, False
            i = end
            continue
        i += 1


def scan(src, start, match):
    hashes, quote = match.group(1), match.group(2)
    opening = re.compile(r'(#*)("""|")')
    j = start + len(hashes) + len(quote)
    close, escape = quote + hashes, "\\" + hashes
    while j < len(src):
        if src.startswith(escape, j):
            k = j + len(escape)
            if src[k] == "(":
                depth, k = 1, k + 1
                while depth:
                    nested = opening.match(src, k)
                    if nested:
                        k = scan(src, k, nested)
                        continue
                    depth += {"(": 1, ")": -1}.get(src[k], 0)
                    k += 1
                j = k
                continue
            j = k + 1
            continue
        if src.startswith(close, j):
            return j + len(close)
        j += 1
    return j


ESCAPES = {"n": "\n", "t": "\t", '"': '"', "'": "'", "\\": "\\", "r": "\r", "0": "\0"}


def parts(raw):
    """The fixed segments of a literal, unescaped; an interpolation separates two segments."""
    hashes = len(raw) - len(raw.lstrip("#"))
    body = raw[hashes:len(raw) - hashes]
    if body.startswith('"""'):
        lines = body[3:-3].split("\n")
        indent = len(lines[-1])
        body = "\n".join(line[indent:] for line in lines[1:-1])
        body = re.sub(r"\\\n", "", body)
    else:
        body = body[1:-1]
    escape = "\\" + "#" * hashes
    segments, current, i = [], "", 0
    opening = re.compile(r'(#*)("""|")')
    while i < len(body):
        if body.startswith(escape, i):
            k = i + len(escape)
            if body[k] == "(":
                depth, k = 1, k + 1
                while depth:
                    nested = opening.match(body, k)
                    if nested:
                        k = scan(body, k, nested)
                        continue
                    depth += {"(": 1, ")": -1}.get(body[k], 0)
                    k += 1
                segments.append(current)
                current, i = "", k
                continue
            unicode_escape = re.compile(r"u\{([0-9A-Fa-f]+)\}").match(body, k)
            if unicode_escape:
                current += chr(int(unicode_escape[1], 16))
                i = unicode_escape.end()
                continue
            current += ESCAPES.get(body[k], body[k])
            i = k + 1
            continue
        current += body[i]
        i += 1
    segments.append(current)
    return segments


SPECIFIER = r"%(?:\d+\$)?[-+0-9.]*(?:hh|h|ll|l|z|q)?[@dDiuUxXfFeEgGcs]"


def every_literal(src, base=0):
    """(start, raw) of every literal, including the ones written inside another literal's interpolation."""
    for start, raw in literals(src):
        yield base + start, raw
        for offset, inner in interpolations(raw):
            yield from every_literal(inner, base + start + offset)


def interpolations(raw):
    """(offset, source) of each interpolation of a literal: \\(...), or \\#(...) with as many # as the literal has."""
    escape = "\\" + "#" * (len(raw) - len(raw.lstrip("#")))
    opening = re.compile(r'(#*)("""|")')
    i = 0
    while (i := raw.find(escape, i)) >= 0:
        i += len(escape)
        if raw[i:i + 1] != "(":
            i += 1
            continue
        start, depth, i = i + 1, 1, i + 1
        while depth and i < len(raw):
            nested = opening.match(raw, i)
            if nested:
                i = scan(raw, i, nested)
                continue
            depth += {"(": 1, ")": -1}.get(raw[i], 0)
            i += 1
        yield start, raw[start:i - 1]


def placeholders(src):
    """App Intents interpolations (\\(\\.$name), \\(.applicationName)) as the tables write them: ${name}."""
    return re.sub(r"\\\(\\?\.\$?(\w+)\)", r"${\1}", src)
