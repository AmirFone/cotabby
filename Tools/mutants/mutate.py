#!/usr/bin/env python3
"""Breaks the code in many small ways and finds the breaks no test notices.

A test suite that passes says nothing about what it does not look at. Here every condition and
every plain statement of a source file is switched off in turn, and the tests that reach it are
run. A break they all pass over is a regression that could ship unnoticed: it needs a test.

All breaks are compiled into one build and one is switched on by number at launch, so nothing is
rebuilt between them:

    guard a, b else { return }    becomes    guard (broken(1) || (a)), (broken(2) || (b)) else { return }
    strip.hide()                  becomes    if !broken(3) { strip.hide() }

Only the copy of the repository made for this is changed (`run.py` makes it), never the sources.
Breaks stay on their own line, so a line number in the copy is the line in the source.
"""
import re
import sys

OPENERS, CLOSERS = "([{", ")]}"
NOT_A_STATEMENT = re.compile(
    r"^(let|var|return|case|guard|if|for|while|func|switch|default|else|do|try|catch|throw|break|continue|defer|super|init"
    r"|private|static|weak|lazy|class|struct|enum|extension|import|typealias|await|fallthrough|repeat|override|final|self\.init"
    r"|where|in|internal|public|fileprivate|mutating|nonisolated|deinit|CotabbyLogger|traceTyping|logStage|assert\w*|XCT\w*)\b"
)
STATEMENT = re.compile(r"^(self\.)?[a-z_]\w*([.?!\w\[\]]|\((?=.*\)$))*.*$")


def skip_token(text, i):
    """The end of the string or comment that begins at `i`, or None when neither does."""
    if text.startswith("//", i):
        end = text.find("\n", i)
        return len(text) if end < 0 else end
    if text.startswith("/*", i):
        return text.index("*/", i) + 2
    if text.startswith('"""', i):
        return text.index('"""', i + 3) + 3
    if text[i] == '"':
        i += 1
        while text[i] != '"':
            if text.startswith("\\(", i):
                depth, i = 1, i + 2
                while depth:
                    inner = skip_token(text, i)
                    if inner:
                        i = inner
                        continue
                    depth += {"(": 1, ")": -1}.get(text[i], 0)
                    i += 1
            else:
                i += 2 if text[i] == "\\" else 1
        return i + 1
    return None


def split(text, start, end, separators):
    """The spans of `text[start:end]` between top-level separators."""
    parts, depth, i, began = [], 0, start, start
    while i < end:
        past = skip_token(text, i)
        if past:
            i = past
            continue
        if text[i] in OPENERS:
            depth += 1
        elif text[i] in CLOSERS:
            depth -= 1
        elif depth == 0:
            found = next((s for s in separators if text.startswith(s, i)), None)
            if found:
                parts.append((began, i))
                i += len(found)
                began = i
                continue
        i += 1
    parts.append((began, end))
    return parts


def condition_end(text, start, is_guard):
    """Where the condition that begins at `start` stops: before `else` for a guard, else before `{`."""
    depth, i = 0, start
    while i < len(text):
        past = skip_token(text, i)
        if past:
            i = past
            continue
        if depth == 0:
            if is_guard and re.match(r"\belse\b", text[i:]) and not text[i - 1].isalnum():
                return i
            if not is_guard and text[i] == "{":
                return i
        if text[i] in OPENERS:
            depth += 1
        elif text[i] in CLOSERS:
            depth -= 1
            if depth < 0:
                return None
        i += 1
    return None


def expression_end(text, start):
    """Where the expression after `return` stops: the first line end that nothing continues."""
    depth, i = 0, start
    while i < len(text):
        past = skip_token(text, i)
        if past:
            i = past
            continue
        if text[i] in OPENERS:
            depth += 1
        elif text[i] in CLOSERS:
            depth -= 1
            if depth < 0:
                return i
        elif text[i] == "\n" and depth == 0:
            rest = text[i:].lstrip()
            if not re.match(r"(&&|\|\||\?|:|\.|==|!=|<|>|\+|-)", rest) and not re.search(r"(&&|\|\||==|[?:+,])\s*$", text[start:i]):
                return i
        i += 1
    return len(text)


def trimmed(text, span):
    start, end = span
    while start < end and text[start].isspace():
        start += 1
    while end > start and text[end - 1].isspace():
        end -= 1
    return start, end


class Mutator:
    def __init__(self, path, text, first, dropped):
        self.path, self.text, self.next, self.dropped = path, text, first, dropped
        self.insertions, self.found = [], []

    def line(self, at):
        return self.text.count("\n", 0, at) + 1

    def add(self, span, before, after, what):
        number = self.next
        self.next += 1
        if number in self.dropped:
            return
        start, end = span
        code = " ".join(self.text[start:end].split())
        self.found.append({"id": number, "file": self.path, "line": self.line(start), "what": what, "code": code,
                           "lines": [self.line(start), self.line(end)]})
        self.insertions.append((start, 1, before.format(n=number)))
        self.insertions.append((end, 0, after.format(n=number)))

    def clause(self, span, what):
        """`a && b` is broken part by part: each part taken as true."""
        for part in split(self.text, *span, ["&&"]):
            part = trimmed(self.text, part)
            code = self.text[part[0]:part[1]]
            if not code or re.match(r"(let|var|case|try|await|#)\b|#", code) or "//" in code:
                continue
            self.add(part, "(broken({n}) || (", "))", what)

    def run(self):
        text = self.text
        for match in re.finditer(r"^(?P<indent>[ \t]*)(?P<else>\} else )?(?P<key>guard|if|return)\b", text, re.M):
            if text[text.rfind("\n", 0, match.start()) + 1:match.start()].strip().startswith("//"):
                continue
            start, key = match.end(), match["key"]
            if key == "return":
                end = expression_end(text, start)
                alternatives = split(text, start, end, ["||"])
                if len(alternatives) > 1 and not self.has_ternary(start, end):
                    for part in alternatives:
                        part = trimmed(text, part)
                        if "//" not in text[part[0]:part[1]]:
                            self.add(part, "(!broken({n}) && (", "))", "taken as false")
                elif len(split(text, start, end, ["&&"])) > 1 and not self.has_ternary(start, end):
                    self.clause((start, end), "taken as true")
                continue
            end = condition_end(text, start, key == "guard")
            if end is None:
                continue
            clauses = split(text, start, end, [","])
            for span in clauses:
                if key == "guard" or len(clauses) > 1 or len(split(text, *span, ["&&"])) > 1:
                    if len(split(text, *span, ["||"])) == 1:
                        self.clause(span, "taken as true")
                    else:
                        span = trimmed(text, span)
                        if not re.match(r"(let|var|case)\b", text[span[0]:span[1]]) and "//" not in text[span[0]:span[1]]:
                            self.add(span, "(broken({n}) || (", "))", "taken as true")
            if key == "if":
                last = trimmed(text, clauses[-1])
                self.add((last[1], last[1]), "", ", !broken({n})", "never taken")
                self.found and self.found[-1].update(code="if " + " ".join(text[start:end].split()))
        self.statements()
        return self

    def has_ternary(self, start, end):
        return len(split(self.text, start, end, [" ? "])) > 1

    def statements(self):
        at, inside = 0, False
        for line in self.text.split("\n"):
            code = line.strip()
            start = at + len(line) - len(line.lstrip())
            at += len(line) + 1
            if code.count('"""') % 2:
                inside = not inside
                continue
            if inside or not code or code[0] in "/@}{.&|)?:+#\"" or NOT_A_STATEMENT.match(code) or not STATEMENT.match(code):
                continue
            if code[-1] in ",({[&|+=?:" or " in" == code[-3:] or "//" in code or "{" in code:
                continue
            if code.count("(") != code.count(")") or code.count("[") != code.count("]"):
                continue
            is_call = re.match(r"^[\w.?!\[\]]+\(.*\)$", code) and not self.is_compared(code)
            is_assignment = re.match(r"^[\w.?!\[\]]+ (=|\+=|-=) .+$", code)
            if is_call or is_assignment or re.match(r"^[\w.]+\.(toggle|removeAll)\(\)$", code):
                self.add((start, start + len(code)), "if !broken({n}) {{ ", " }}", "left out")

    @staticmethod
    def is_compared(code):
        """`end(of: one) == end(of: other)` starts and ends like a call and is a value."""
        return len(split(code, 0, len(code), [" "])) > 1

    def result(self):
        pieces, last = [], 0
        for at, _, inserted in sorted(self.insertions, key=lambda i: (i[0], i[1])):
            pieces += [self.text[last:at], inserted]
            last = at
        return "".join(pieces + [self.text[last:]])


def mutate(path, text, first, dropped=frozenset()):
    """The text with every break built in, and the list of breaks numbered from `first`."""
    mutator = Mutator(path, text, first, dropped).run()
    return mutator.result(), mutator.found, mutator.next


if __name__ == "__main__":
    changed, found, _ = mutate(sys.argv[1], open(sys.argv[1], encoding="utf-8").read(), 1)
    print(len(found), "breaks")
    for item in found[:int(sys.argv[2]) if len(sys.argv) > 2 else 20]:
        print(item["line"], item["what"], "|", item["code"][:120])
