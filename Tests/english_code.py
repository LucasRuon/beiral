"""Reject Portuguese in source comments, messages, test names, workflows and Swift test identifiers."""
import ast
import io
import re
import sys
import tokenize
import unicodedata
from pathlib import Path

from swift_literals import literals, parts

ROOT = Path(__file__).resolve().parent.parent


def folded(text):
    return ''.join(c for c in unicodedata.normalize('NFD', text.casefold())
                   if not unicodedata.combining(c))


# Words both languages write.
ENGLISH = {'converter', 'principal', 'cores'}
# The interface vocabulary plus the one of comments, messages and test names.
VOCABULARY = set(' '.join(line.split('#', 1)[0] for name in ('portuguese-words.txt', 'portuguese-code-words.txt')
                         for line in (ROOT / 'Tests' / name).read_text().splitlines()).split()) - ENGLISH
# Calls whose text a person reads. In Swift, only the first argument of @Test and @Suite is a name: the rest is data.
SWIFT_CALL = re.compile(r'(@(?:Test|Suite)|(?<![\w.])(?:print|debugPrint|NSLog|fatalError|preconditionFailure|assertionFailure)'
                        r'|\b(?:[Ll]og(?:ger)?|Logger\([^()\n]*\))\.'
                        r'(?:trace|debug|info|notice|warning|error|critical|fault|log))\s*\(')
SHELL_CALL = re.compile(r'(?<![\w.$/-])(?:die|echo|print|printf|fail|info|warn|error|NSLog|fprintf)(?![\w=-]).*')
PYTHON_CALLS = {'print', 'exit', 'write', 'fail', 'SystemExit'}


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


def blank(source, spans):
    """The source with these (start, text) spans turned into spaces, keeping the line breaks."""
    masked = list(source)
    for start, text in spans:
        masked[start:start + len(text)] = ['\n' if c == '\n' else ' ' for c in text]
    return ''.join(masked)


def swift_messages(source):
    """(line, text) of the literals written inside a log, print or failure call, and of the test names."""
    strings = list(literals(source))
    code = blank(source, strings + list(code_comments(source)))
    for call in SWIFT_CALL.finditer(source):
        if code[call.start()] == ' ':
            continue  # written inside a comment or a string
        end, depth = call.end(), 1
        while end < len(code) and depth:
            depth += {'(': 1, ')': -1}.get(code[end], 0)
            end += 1
        for start, raw in strings:
            if call.end() <= start < end:
                if call[1] in ('@Test', '@Suite') and source[call.end():start].strip():
                    continue
                yield source.count('\n', 0, start) + 1, ' '.join(parts(raw))


def script_messages(source):
    """(line, text) of what follows die, echo, print and the like on a shell, Perl or Objective-C line."""
    for number, line in enumerate(source.splitlines(), 1):
        match = SHELL_CALL.search(line)
        if match and not line.lstrip().startswith(('#', '//')):
            yield number, re.sub(r'["\']', ' ', match[0])


def python_messages(source):
    """(line, text) of the string constants passed to print, sys.exit and the like."""
    for node in ast.walk(ast.parse(source)):
        if isinstance(node, ast.Call):
            name = getattr(node.func, 'id', None) or getattr(node.func, 'attr', None)
            if name in PYTHON_CALLS:
                for item in ast.walk(node):
                    if isinstance(item, ast.Constant) and isinstance(item.value, str):
                        yield item.lineno, item.value


def check():
    errors = set()
    paths = [ROOT / 'Package.swift']
    for directory in ('Sources', 'Tests', 'scripts', 'Helper', '.github'):
        paths.extend(sorted((ROOT / directory).rglob('*')))
    for path in paths:
        if not path.is_file() or path.name.startswith('portuguese-'):
            continue
        if path.suffix not in ('.swift', '.m', '.h', '.sh', '.pl', '.py', '.plist', '.xml', '.yml', '.yaml'):
            continue
        source = path.read_text()
        if path.suffix in ('.swift', '.m', '.h'):
            comments = [(source.count('\n', 0, start) + 1, text)
                        for start, text in code_comments(source)]
        elif path.suffix in ('.plist', '.xml'):
            comments = [(source.count('\n', 0, match.start()) + 1, match[0])
                        for match in re.finditer(r'<!--.*?-->', source, re.S)]
        elif path.suffix in ('.yml', '.yaml'):
            # A workflow is read whole: comments, step names and the script lines.
            comments = [(number, re.sub(r'["\']', ' ', line)) for number, line in enumerate(source.splitlines(), 1)]
        else:
            comments = list(hash_comments(source))
        for number, text in comments:
            for offset, line in enumerate(text.splitlines()):
                found = words(line) & VOCABULARY
                if found:
                    errors.add((str(path.relative_to(ROOT)), number + offset,
                                'Portuguese comment: ' + ', '.join(sorted(found))))
        if path.suffix == '.swift':
            messages = swift_messages(source)
        elif path.suffix in ('.sh', '.pl', '.m', '.h'):
            messages = script_messages(source)
        elif path.suffix == '.py':
            messages = python_messages(source)
        else:
            messages = []
        for number, text in messages:
            found = words(text) & VOCABULARY
            if found:
                errors.add((str(path.relative_to(ROOT)), number, 'Portuguese message: ' + ', '.join(sorted(found))))
        if path.suffix == '.swift' and path.parent == ROOT / 'Tests/BeiralTests':
            masked = blank(source, list(literals(source)) + list(code_comments(source)))
            for match in re.finditer(r'\b(?:func|struct|class|enum|let|var)\s+(`?\w+`?)', masked):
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
