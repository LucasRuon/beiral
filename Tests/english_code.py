"""Reject Portuguese in source comments and Swift test identifiers."""
import io
import re
import sys
import tokenize
import unicodedata
from pathlib import Path

from swift_literals import literals

ROOT = Path(__file__).resolve().parent.parent


def folded(text):
    return ''.join(c for c in unicodedata.normalize('NFD', text.casefold())
                   if not unicodedata.combining(c))


# Words both languages write.
ENGLISH = {'converter', 'principal', 'cores'}
VOCABULARY = set(' '.join(line.split('#', 1)[0] for line in
                         (ROOT / 'Tests/portuguese-words.txt').read_text().splitlines()).split()) - ENGLISH


def words(text):
    text = re.sub(r'[\w./-]+\.(?:swift|sh|pl|py|plist|m)\b', '', text)
    # Quoted data, code spans and placeholders are examples, not prose.
    text = re.sub(r'`[^`]*`|"[^"]*"|“[^”]*”|\{\w+\}', '', text)
    text = re.sub(r'([a-zà-ÿ])([A-ZÀ-Þ])', r'\1 \2', text)
    return set(re.findall(r'[a-z]+', folded(text)))


def code_comments(source):
    """Yield comment offsets and text, preserving strings and nested block comments."""
    strings = dict(literals(source))
    i = 0
    while i < len(source):
        if i in strings:
            i += len(strings[i])
        elif source.startswith('//', i):
            end = source.find('\n', i)
            end = len(source) if end < 0 else end
            yield i, source[i:end]
            i = end
        elif source.startswith('/*', i):
            start, depth, i = i, 1, i + 2
            while i < len(source) and depth:
                if source.startswith('/*', i):
                    depth, i = depth + 1, i + 2
                elif source.startswith('*/', i):
                    depth, i = depth - 1, i + 2
                else:
                    i += 1
            yield start, source[start:i]
        elif source[i] == "'":
            # Objective-C character literals can contain comment delimiters.
            i += 1
            while i < len(source):
                if source[i] == '\\':
                    i += 2
                elif source[i] == "'":
                    i += 1
                    break
                else:
                    i += 1
        else:
            i += 1


def hash_comments(source):
    """Tokenize Python and Perl/shell comments without matching quoted hashes."""
    try:
        for token in tokenize.generate_tokens(io.StringIO(source).readline):
            if token.type == tokenize.COMMENT:
                yield token.start[0], token.string
    except (tokenize.TokenError, IndentationError, SyntaxError):
        # Shell syntax is not Python; scan each line while tracking quotes.
        for number, line in enumerate(source.splitlines(), 1):
            quote = None
            escaped = False
            for i, char in enumerate(line):
                if escaped:
                    escaped = False
                elif char == '\\' and quote != "'":
                    escaped = True
                elif quote:
                    if char == quote:
                        quote = None
                elif char in "\"'":
                    quote = char
                elif char == '#' and (i == 0 or line[i - 1].isspace()):
                    yield number, line[i:]
                    break


def check():
    errors = set()
    paths = [ROOT / 'Package.swift']
    for directory in ('Sources', 'Tests', 'scripts', 'Helper'):
        paths.extend(sorted((ROOT / directory).rglob('*')))
    for path in paths:
        if not path.is_file() or path.name.startswith('portuguese-'):
            continue
        if path.suffix not in ('.swift', '.m', '.h', '.sh', '.pl', '.py', '.plist', '.xml'):
            continue
        source = path.read_text()
        if path.suffix in ('.swift', '.m', '.h'):
            comments = [(source.count('\n', 0, start) + 1, text)
                        for start, text in code_comments(source)]
        elif path.suffix in ('.plist', '.xml'):
            comments = [(source.count('\n', 0, match.start()) + 1, match[0])
                        for match in re.finditer(r'<!--.*?-->', source, re.S)]
        else:
            comments = list(hash_comments(source))
        for number, text in comments:
            for offset, line in enumerate(text.splitlines()):
                found = words(line) & VOCABULARY
                if found:
                    errors.add((str(path.relative_to(ROOT)), number + offset,
                                'Portuguese comment: ' + ', '.join(sorted(found))))
        if path.suffix == '.swift' and path.parent == ROOT / 'Tests/BeiralTests':
            masked = list(source)
            for start, text in literals(source):
                masked[start:start + len(text)] = ['\n' if c == '\n' else ' ' for c in text]
            for start, text in code_comments(source):
                masked[start:start + len(text)] = ['\n' if c == '\n' else ' ' for c in text]
            for match in re.finditer(r'\b(?:func|struct|class|enum|let|var)\s+(`?\w+`?)', ''.join(masked)):
                found = words(match[1]) & VOCABULARY
                if found:
                    errors.add((str(path.relative_to(ROOT)), source.count('\n', 0, match.start()) + 1,
                                'Portuguese identifier: ' + match[1]))
    for path, number, message in sorted(errors):
        print(f'{path}:{number}: {message}')
    if errors:
        return 1
    print('ok - code and scripts are in English')
    return 0


if __name__ == '__main__':
    sys.exit(check())
