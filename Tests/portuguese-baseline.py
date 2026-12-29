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
from swift_literals import SPECIFIER, interpolations, literals, parts


def changed(reason, texts):
    return {key: (value, reason) for key, value in texts.items()}


# Portuguese that differs from 0.66 on purpose: {key: (the exact text, why)}.
CHANGED = {
    **changed("the news of 1.0.5 did not exist in 0.66", {
        "Lighter in the background": "Mais leve em segundo plano",
        "Beiral uses less processor while the pointer is away from the notch and while you are not using the Mac.":
            "O Beiral usa menos processador enquanto o ponteiro está longe do notch e enquanto você não usa o Mac."}),
    **changed("the news of 1.0.4 did not exist in 0.66", {
        "Smoother notch": "Notch mais fluido",
        "The notch opens, closes and changes areas without bouncing. The content stays still while the shape reveals it, and one area fades out before the next one appears.":
            "O notch abre, fecha e troca de área sem balançar. O conteúdo fica parado enquanto a forma o revela, e uma área some antes de a próxima aparecer.",
        "Month changes in Calendar": "Troca de mês no Calendário",
        "The days of one month blur into the next.": "Os dias de um mês se desfocam até virar o seguinte."}),
    **changed("the news of 1.0.3 did not exist in 0.66", {
        "Edits are safe when Beiral relaunches": "Edições protegidas ao reabrir o Beiral",
        "If you edit an image or video while a recording is being saved, Beiral asks again before it quits or relaunches.":
            "Se você editar uma imagem ou um vídeo enquanto uma gravação é salva, o Beiral pergunta de novo antes de sair ou reabrir.",
        "Very long file names": "Nomes de arquivo muito longos",
        "Converting files or merging them into a PDF now works when the name is close to the system limit.":
            "Converter arquivos ou juntá-los num PDF agora funciona quando o nome está perto do limite do sistema."}),
    **changed("the news of 1.0.2 did not exist in 0.66", {
        "Safer cleanup of old voice notes": "Limpeza de notas de voz antigas mais segura",
        "Only old voice note files are deleted. A folder or a link with the same name stays where it is.":
            "Só arquivos antigos de notas de voz são apagados. Uma pasta ou um link com o mesmo nome fica onde está."}),
    **changed("the news of 1.0.1 did not exist in 0.66", {
        "Numbers in your language": "Números no seu idioma",
        "AI usage costs and token counts use the decimal separator of the interface language.":
            "Os custos e as contagens de tokens do uso de IA usam o separador decimal do idioma da interface."}),
    **changed("0.66 left the link previews out of what uses the internet", {
        'Beiral collects no usage data and has no server of its own. It only uses the internet to fetch the music artwork when the player gives just the address, to download the video you ask for (yt-dlp), to fetch the Weather widget forecast from Open-Meteo (if you turn it on), the song lyrics and the previews of the links you copy (if you turn them on) and to check for a new version on GitHub. What your shortcuts, scripts and Terminal do is up to you.':
            'O Beiral não coleta dados de uso e não tem servidor próprio. Ele só usa a internet para buscar a capa da música quando o player entrega apenas o endereço, baixar o vídeo que você pedir (yt-dlp), buscar a previsão do widget Clima no Open-Meteo (se você o ligar), a letra da música e a prévia dos links que você copia (se ligar) e conferir a versão nova no GitHub. O que os seus atalhos, scripts e o Terminal fizerem é por sua conta.'}),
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
        "Close All": "Fechar todas",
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
    **changed("the About page states the license and links the site and the repository (AC 43)", {
        "License": "Licença",
        "Website": "Site",
        "Source Code on GitHub": "Código-fonte no GitHub"}),
    **changed("the news start at 1.0.0 and list the main features (AC 44)", {
        "Music in the notch":
            "Música no notch",
        "Artwork, controls and a progress bar for whatever is playing on the Mac.":
            "Capa, controles e barra de progresso do que estiver tocando no Mac.",
        "Shelf and Basket":
            "Bandeja e Cesta",
        "Keep files, links and text on the Shelf, or shake what you are dragging to open a Basket near the pointer.":
            "Guarde arquivos, links e texto na Bandeja ou balance o que está arrastando para abrir uma Cesta perto do cursor.",
        "Search what you copied and paste it into the app you were in. It stays in memory unless you turn on saving.":
            "Busque o que você copiou e cole no app em que estava. Fica só na memória, a menos que você ligue o salvamento.",
        "Screenshots with an editor, scrolling capture, text from the screen and screen recording as video or GIF.":
            "Capturas com editor, captura com rolagem, texto da tela e gravação da tela em vídeo ou GIF.",
        "Messages and AI agents":
            "Mensagens e agentes de IA",
        "Reply to conversations from the Messages app and follow Claude Code, Codex and other agents from the notch.":
            "Responda conversas do app Mensagens e acompanhe Claude Code, Codex e outros agentes pelo notch.",
        "Calendar, notes, to-dos, Pomodoro, timers, Mirror, Prompter, Terminal and more.":
            "Calendário, notas, tarefas, Pomodoro, timers, Mirror, Prompter, Terminal e mais.",
        "English and Portuguese":
            "Inglês e português",
        "Beiral follows your Mac’s language, or you can choose one in Settings > General.":
            "O Beiral segue o idioma do Mac ou você escolhe em Ajustes > Geral."}),
}


def git(*args):
    return subprocess.check_output(["git", *args])


# The word before an area changes gender with its name ("no Tray", "na Bandeja"), never meaning ("da Bandeja").
ARTICLES = {word: pair[0] for pair in (("o", "a"), ("os", "as"), ("um", "uma"), ("no", "na"), ("do", "da"), ("ao", "à"),
                                       ("pelo", "pela"), ("seu", "sua")) for word in pair}
# Old and new name of each area, with the article before it.
AREAS = [(name, re.compile(rf"(?:\b({'|'.join(ARTICLES)})\s+)?\b(?:{words})\b", re.I))
         for name, words in (("<home>", "nook|início"), ("<shelf>", "tray|bandejas?"), ("<basket>", "pockets?|cestas?"))]


def normalized(text):
    # The old name is filled in at run time (it may only be written where the plan keeps it).
    for old in ("Meu" + "Notch", "meu" + "notch"):
        text = text.replace(old, "{}")
    text = re.sub(r"\$\{\w+\}", "{}", text)
    text = re.sub("(?:" + SPECIFIER + ")", "{}", text).replace("%%", "%")
    for name, pattern in AREAS:
        text = pattern.sub(lambda m, name=name: f"{ARTICLES[m[1].lower()]} {name}" if m[1] else name, text)
    return text


def base_texts():
    if git("rev-parse", "--is-shallow-repository").decode().strip() == "true":
        sys.exit("a shallow clone has no 0.66 to compare with: run `git fetch --unshallow`")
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
                for _, inner in interpolations(raw):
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
