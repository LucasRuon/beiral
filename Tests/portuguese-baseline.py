"""C14: every Portuguese text of the tables is the one 0.66 showed for that key. `portuguese-0.66.json` holds key -> text
of 0.66, paired with the root commit of this repository (0.66) literal by literal, in order; every text in it is checked
to exist there. The areas renamed by the plan (Início, Bandeja, Cesta) are compared by area, not by name."""
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, "Tests")
from swift_literals import SPECIFIER, literals, parts


def changed(reason, texts):
    return {key: (value, reason) for key, value in texts.items()}


# Portuguese that differs from 0.66 on purpose: {key: (the exact text, why)}.
CHANGED = {
    **changed("the language setting did not exist in 0.66", {
        "Relaunch Beiral to use the new language.": "Reabra o Beiral para usar o novo idioma.",
        "Relaunch Now": "Reabrir agora"}),
    **changed("0.66 built these from the name of the kind; each plural is now a whole text", {
        "1 link": "1 link", "1 image": "1 imagem", "1 video": "1 vídeo", "1 PDF": "1 PDF", "%lld links": "%lld links",
        "%lld images": "%lld imagens", "%lld videos": "%lld vídeos", "%lld PDFs": "%lld PDFs"}),
    **changed("0.66 composed these sentences from two pieces; each variant is now a whole text", {
        "Drag from here to take the selected ones": "Arraste daqui para levar os selecionados",
        "Drag from here to take them all": "Arraste daqui para levar todos",
        "If you quit now, the annotations are lost.": "Saindo agora, as anotações se perdem.",
        "If you quit now, the annotations are lost, and so is the video edit.":
            "Saindo agora, as anotações se perdem, e a edição de vídeo também.",
        "No access to Reminders.": "Sem acesso aos Lembretes.",
        "Clip from %@ to %@": "Trecho de %@ a %@",
        "Clip from %@ to %@, removed": "Trecho de %@ a %@, removido",
        "Settings > %@": "Ajustes > %@",
        "%@ (merged).pdf": "%@ (junto).pdf"}),
    **changed("the renamed areas change the gender of the words around them (um Pocket, uma Cesta)", {
        "%lld minimized Basket(s)": "%lld Cesta(s) minimizada(s)",
        "Allow several Baskets at once": "Permitir várias Cestas ao mesmo tempo",
        "Several Baskets": "Várias Cestas",
        "Copy into the Shelf what goes into a Basket": "Copiar para a Bandeja o que entrar numa Cesta",
        "The Shelf width doesn’t depend on the Home widgets. With the areas menu set to “In the notch”, it never gets "
        "narrower than the menu needs.":
            "A largura da Bandeja não depende dos widgets do Início. Com o menu de áreas \"No notch\", ela não fica "
            "mais estreita do que o menu pede."}),
    **changed("the search reads the date in the region's order, so the help names it, and yyyy-mm-dd", {
        "Search accepts app:, type: (text, link, color, image, file, sensitive) and date: (today, yesterday, week, "
        "month, %@ or yyyy-mm-dd). Space opens the large preview.":
            "Na busca valem app:, tipo: (texto, link, cor, imagem, arquivo, sensível) e data: (hoje, ontem, semana, "
            "mês, %@ ou aaaa-mm-dd). Espaço abre a prévia grande."}),
    **changed("the update check reads the public release instead of a private repository through gh", {
        "Couldn’t check for updates. Check your internet connection and try again.":
            "Não foi possível buscar atualizações. Verifique sua conexão com a internet e tente novamente.",
        "Once a day Beiral checks the latest public release on GitHub without sending usage data. It doesn’t download or "
        "install anything.":
            "Uma vez por dia, o Beiral consulta a última versão pública no GitHub sem enviar dados de uso. Ele não baixa "
            "nem instala nada."}),
}


def git(*args):
    return subprocess.check_output(["git", *args])


# Old and new name of each area, with the article before it (its gender changed with the name).
AREAS = [(name, re.compile(rf"(?:\b(?:o|a|os|as|um|uma|no|na|do|da|ao|à|pelo|pela|seu|sua)\s+)?\b(?:{words})\b", re.I))
         for name, words in (("<home>", "nook|início"), ("<shelf>", "tray|bandejas?"), ("<basket>", "pockets?|cestas?"))]


def normalized(text):
    # The old name is filled in at run time (it may only be written where the plan keeps it).
    for old in ("Meu" + "Notch", "meu" + "notch"):
        text = text.replace(old, "{}")
    text = re.sub(r"\$\{\w+\}", "{}", text)
    text = re.sub("(?:" + SPECIFIER + ")", "{}", text).replace("%%", "%")
    for name, pattern in AREAS:
        text = pattern.sub(name, text)
    return text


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
baseline = json.loads(Path("Tests/portuguese-0.66.json").read_text())
problems, seen = [], set()
for path in sorted(Path("Resources").rglob("pt.lproj/*.strings")):
    values = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)]))
    name = str(path)
    expected = baseline.get(name, {})
    for key, value in sorted(values.items()):
        if key in CHANGED:
            seen.add(key)
            if value != CHANGED[key][0]:
                problems.append(f"{path}: {key!r} = {value!r}, expected {CHANGED[key][0]!r} ({CHANGED[key][1]})")
        elif key not in expected:
            problems.append(f"{path}: {key!r} has no 0.66 text in Tests/portuguese-0.66.json")
        elif normalized(value) != normalized(expected[key]):
            problems.append(f"{path}: {key!r} = {value!r}, 0.66 showed {expected[key]!r}")
    problems += [f"Tests/portuguese-0.66.json: {name} {key!r} is not in {path}" for key in sorted(set(expected) - set(values))]
problems += [f"{name}: the table is missing" for name in sorted(baseline) if not Path(name).is_file()]
for name, entries in sorted(baseline.items()):
    problems += [f"Tests/portuguese-0.66.json: {name} {key!r}: {text!r} is not a text of 0.66"
                 for key, text in sorted(entries.items()) if normalized(text) not in texts]
problems += [f"Tests/portuguese-baseline.py: changed key {key!r} is in no table" for key in sorted(set(CHANGED) - seen)]
if problems:
    sys.exit("\n".join(problems))
