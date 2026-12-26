"""C14: every Portuguese text of the tables is one that 0.66 showed. The baseline is the first commit of this
repository; the areas renamed by the plan (Início, Bandeja, Cesta) are compared without their names."""
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, "Tests")
from swift_literals import SPECIFIER, literals, parts

# Portuguese that 0.66 did not show, and why.
NEW = {
    # The language setting did not exist in 0.66.
    **dict.fromkeys(("Reabra o Beiral para usar o novo idioma.", "Reabrir agora"), "language setting"),
    # 0.66 built these from the name of the kind ("\(count) imagem"/"imagens"); each plural is now a whole text.
    **dict.fromkeys(("1 link", "1 imagem", "1 vídeo", "1 PDF", "%lld links", "%lld imagens", "%lld vídeos",
                     "%lld PDFs"), "plural written out"),
    # 0.66 composed these sentences from two pieces; each variant is now a whole text.
    **dict.fromkeys(("Arraste daqui para levar os selecionados", "Arraste daqui para levar todos",
                     "Saindo agora, as anotações se perdem.",
                     "Saindo agora, as anotações se perdem, e a edição de vídeo também.",
                     "Sem acesso aos Lembretes.", "Trecho de %@ a %@", "Trecho de %@ a %@, removido",
                     "Ajustes > %@", "%@ (junto).pdf"), "composed sentence"),
    # The renamed areas change the gender of the words around them (um Pocket, uma Cesta).
    **dict.fromkeys((
        "%lld Cesta(s) minimizada(s)", "Permitir várias Cestas ao mesmo tempo", "Várias Cestas",
        "Copiar para a Bandeja o que entrar numa Cesta",
        "A largura da Bandeja não depende dos widgets do Início. Com o menu de áreas \"No notch\", ela não fica "
        "mais estreita do que o menu pede."), "renamed area"),
}


def git(*args):
    return subprocess.check_output(["git", *args])


AREA = re.compile(r"(?:\b(?:o|a|os|as|um|uma|no|na|do|da|ao|à|pelo|pela|seu|sua)\s+)?"
                  r"\b(?:nook|tray|pockets?|início|bandejas?|cestas?)\b", re.I)


def normalized(text):
    # The old name is filled in at run time (it may only be written where the plan keeps it).
    for old in ("Meu" + "Notch", "meu" + "notch"):
        text = text.replace(old, "{}")
    text = re.sub(r"\$\{\w+\}", "{}", text)
    text = re.sub("(?:" + SPECIFIER + ")", "{}", text).replace("%%", "%")
    return AREA.sub("<area>", text)


def base_texts():
    base = git("rev-list", "--max-parents=0", "HEAD").decode().split()[0]
    texts = set()
    for name in git("ls-tree", "-r", "-z", "--name-only", base, "--", "Sources", "Resources").decode().split("\0"):
        if not name.endswith((".swift", ".plist")):
            continue
        data = git("show", f"{base}:{name}")
        if name.endswith(".plist"):
            def walk(value):
                if isinstance(value, str):
                    texts.add(normalized(value))
                elif isinstance(value, dict):
                    for item in value.values():
                        walk(item)
                elif isinstance(value, list):
                    for item in value:
                        walk(item)
            walk(plistlib.loads(data))
            continue
        src = data.decode()
        # Literals written inside an interpolation are texts too.
        def nested(source):
            for _, raw in literals(source):
                for inner in re.findall(r'\\\(((?:[^()]|\((?:[^()]|\([^()]*\))*\))*)\)', raw):
                    for _, literal in literals(inner):
                        texts.add(normalized("{}".join(parts(literal))))
                    nested(inner)
        nested(src)
        previous_end, joined = None, []
        for start, raw in [*literals(src), (len(src), None)]:
            # "a" + "b" is one text.
            if joined and raw is not None and re.fullmatch(r"\s*\+\s*", src[previous_end:start]):
                joined.append(raw)
            else:
                if joined:
                    pieces = [parts(literal) for literal in joined]
                    whole = pieces[0]
                    for more in pieces[1:]:
                        whole = whole[:-1] + [whole[-1] + more[0]] + more[1:]
                    texts.add(normalized("{}".join(whole)))
                    for literal in pieces:
                        texts.add(normalized("{}".join(literal)))
                joined = [raw]
            if raw is not None:
                previous_end = start + len(raw)
    return texts


texts = base_texts()
missing = []
for path in sorted(Path("Resources").rglob("pt.lproj/*.strings")):
    values = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)]))
    for key, value in sorted(values.items()):
        if normalized(value) not in texts and value not in NEW:
            missing.append(f"{path}: {key!r} = {value!r}")
if missing:
    sys.exit("\n".join(missing))
