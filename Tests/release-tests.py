#!/usr/bin/env python3
"""Release claims, tested against real artifacts and an isolated local server."""
import contextlib
import functools
import hashlib
import http.server
import io
import os
from pathlib import Path
import plistlib
import re
import runpy
import sys
from finder_layout import read_layout, assert_layout
import shutil
import subprocess
import tempfile
import threading

ROOT = Path(__file__).resolve().parent.parent

def run(*args, **kwargs):
    try:
        return subprocess.run(args, check=True, text=True, capture_output=True, **kwargs)
    except subprocess.CalledProcessError as error:
        print(f"ERROR: Command failed ({error.returncode}): {args}", file=sys.stderr)
        print(error.stderr or "(no stderr)", file=sys.stderr, end="\n")
        raise

def ok(name):
    print("ok - " + name, flush=True)

dmg = Path(os.environ["BEIRAL_TEST_DMG"]).resolve()
app = Path(os.environ["BEIRAL_TEST_APP"]).resolve()
assert dmg.is_file() and app.is_dir()
assert hashlib.sha256(dmg.read_bytes()).hexdigest() == Path(str(dmg) + ".sha256").read_text().split()[0]
with tempfile.TemporaryDirectory(prefix="beiral-release-") as temporary:
    work = Path(temporary)
    mount = work / "mount"
    mount.mkdir()
    run("hdiutil", "attach", str(dmg), "-readonly", "-nobrowse", "-mountpoint", str(mount))
    try:
        assert (mount / "Beiral.app").is_dir()
        assert (mount / "Applications").is_symlink()
        assert os.readlink(mount / "Applications") == "/Applications"
        assert (mount / "Read Me - Leia-me.txt").is_file()
        assert (mount / ".background/background.tiff").is_file()
        assert (mount / ".DS_Store").is_file()
        # Read the persisted layout without launching Finder or opening a window.
        assert_layout(read_layout((mount / ".DS_Store").read_bytes()))
        ok("dmg contents and layout")
        text = (mount / "Read Me - Leia-me.txt").read_text()
        en, pt = text.split("Português", 1)
        for fragment in ["not notarized", "System Settings › Privacy & Security › Open Anyway",
                         "xattr -dr com.apple.quarantine /Applications/Beiral.app",
                         "only when you use", "Music may ask for Automation on its own",
                         "when Beiral reads Spotify or Apple Music directly", "the system reading does not answer",
                         "or has not reported a track yet",
                         "https://lucasruon.github.io/beiral/"]:
            assert fragment in en
        for fragment in ["não é notarizado", "Privacidade e Segurança › Abrir Mesmo Assim",
                         "xattr -dr com.apple.quarantine /Applications/Beiral.app",
                         "quando você usa", "a Música pode pedir Automação sozinha",
                         "quando o Beiral lê o Spotify ou o Apple Music diretamente", "a leitura do sistema não responde",
                         "ou ainda não informou nenhuma faixa",
                         "https://lucasruon.github.io/beiral/"]:
            assert fragment in pt
        ok("read me explains first launch in both languages")
        run("bash", "scripts/verify-signature.sh", str(mount / "Beiral.app"))
        run("bash", "scripts/verify-signature.sh", str(app))
        # Independent assertions protect against a weakened publication verifier.
        signed_app = mount / "Beiral.app"
        for name in ["LICENSE", "THIRD-PARTY-LICENSES.md"]:
            assert (signed_app / "Contents/Resources" / name).read_text() == (ROOT / name).read_text(), name
        requirement = run("codesign", "-d", "-r-", str(signed_app)).stdout
        assert 'identifier "com.lucasruon.Beiral"' in requirement
        assert 'certificate leaf = H"' in requirement
        components = [signed_app] + [p for p in signed_app.rglob("*") if p.suffix in [".appex", ".dylib", ".framework"]]
        for index, component in enumerate(components):
            entitlement = run("codesign", "-d", "--entitlements", "-", "--xml", str(component))
            assert "get-task-allow" not in entitlement.stdout + entitlement.stderr
            prefix = work / f"certificate-{index}-"
            run("codesign", "-d", "--extract-certificates=" + str(prefix), str(component))
            certificates = sorted(work.glob(prefix.name + "*"))
            assert certificates
            subject = run("openssl", "x509", "-inform", "DER", "-in", str(certificates[0]),
                          "-noout", "-subject", "-nameopt", "RFC2253").stdout
            assert subject.strip().removeprefix("subject=").strip() == "CN=Beiral"
            for certificate in certificates:
                details = run("openssl", "x509", "-inform", "DER", "-in", str(certificate), "-text", "-noout").stdout
                assert "email:" not in details and "emailAddress" not in details and "@" not in details
        ok("release signature uses the Beiral certificate")
    finally:
        run("hdiutil", "detach", str(mount))

    version = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
    server_root = work / "server"
    assets = server_root / "releases/download" / ("v" + version)
    assets.mkdir(parents=True)
    # Re-sign only a temporary copy; every installer fixture uses the disposable key.
    staging = work / "image"
    staging.mkdir()
    fixture_app = staging / "Beiral.app"
    shutil.copytree(app, fixture_app, symlinks=True)
    def sign(path):
        run("codesign", "--force", "--sign", "Beiral", "--keychain", os.environ["BEIRAL_TEST_KEYCHAIN"],
            "--preserve-metadata=identifier,entitlements,flags", str(path))
    nested = [p for p in fixture_app.rglob("*") if p.suffix in [".appex", ".dylib", ".framework"]]
    for item in sorted(nested, key=lambda p: len(p.parts), reverse=True):
        sign(item)
    sign(fixture_app)
    run("bash", "scripts/verify-signature.sh", str(fixture_app))
    # A sound package with one executable signed by someone else is refused, whatever its name.
    foreign = work / "Foreign.app"
    shutil.copytree(fixture_app, foreign, symlinks=True)
    shutil.copyfile("/usr/bin/true", foreign / "Contents/Resources/tool")
    (foreign / "Contents/Resources/tool").chmod(0o755)
    run("codesign", "--force", "--sign", "-", str(foreign / "Contents/Resources/tool"))
    sign(foreign)
    run("codesign", "--verify", "--deep", "--strict", str(foreign))
    result = subprocess.run(["bash", "scripts/verify-signature.sh", str(foreign)], text=True, capture_output=True)
    assert result.returncode != 0 and "Contents/Resources/tool" in result.stderr, result.stderr
    signer = re.search(r'certificate leaf = H"([0-9a-f]{40})"', run("codesign", "-d", "-r-", str(fixture_app)).stdout)[1]
    asset_name = f"Beiral-{version}.dmg"
    test_dmg = assets / asset_name
    run("hdiutil", "create", "-volname", "Beiral Test", "-srcfolder", str(staging),
        "-fs", "HFS+", "-format", "UDZO", str(test_dmg))
    checksum = assets / (asset_name + ".sha256")
    checksum.write_text(hashlib.sha256(test_dmg.read_bytes()).hexdigest() + "  " + asset_name + "\n")

    class Handler(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass
        def do_GET(self):
            if self.path == "/releases/latest":
                self.send_response(302)
                self.send_header("Location", "/releases/tag/v" + version)
                self.end_headers()
            elif self.path == "/releases/tag/v" + version:
                self.send_response(200)
                self.end_headers()
            else:
                super().do_GET()

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=str(server_root)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    stubs = work / "bin"
    stubs.mkdir()
    events = work / "events"
    for name in ["open", "tccutil", "pgrep"]:
        body = "exit 1" if name == "pgrep" else f'printf "%s\\n" "{name} $*" >> "$BEIRAL_TEST_EVENTS"'
        path = stubs / name
        path.write_text("#!/bin/bash\n" + body + "\n")
        path.chmod(0o755)
    env = dict(os.environ, PATH=str(stubs) + ":" + os.environ["PATH"],
               BEIRAL_BASE_URL=f"http://127.0.0.1:{server.server_port}",
               BEIRAL_DEST=str(work / "destination"), BEIRAL_MACOS_VERSION="26.0",
               BEIRAL_ARCH="arm64", BEIRAL_TEST_EVENTS=str(events), BEIRAL_NO_OPEN="0",
               BEIRAL_SIGNER=signer, TMPDIR=str(work))
    env.pop("BEIRAL_VERSION", None)

    def install(**changes):
        return subprocess.run(["bash", "scripts/install.sh"], env=env | changes, text=True, capture_output=True)
    try:
        result = install()
        assert result.returncode == 0, result.stderr
        installed = Path(env["BEIRAL_DEST"]) / "Beiral.app"
        assert installed.is_dir() and "open " in events.read_text()
        for overrides, message in [({"BEIRAL_MACOS_VERSION": "15.0"}, "macOS 26"),
                                   ({"BEIRAL_ARCH": "x86_64"}, "Apple Silicon")]:
            result = install(**overrides)
            assert result.returncode == 1 and message in result.stderr, result.stderr
            if "BEIRAL_MACOS_VERSION" in overrides:
                assert "This Mac runs 15.0." in result.stderr, result.stderr
        # A valid older signed app must survive a corrupted download unchanged.
        plist_path = installed / "Contents/Info.plist"
        old_plist = plistlib.loads(plist_path.read_bytes())
        old_plist["CFBundleShortVersionString"] = "0.0.1"
        plist_path.write_bytes(plistlib.dumps(old_plist))
        sign(installed)
        before_plist = plist_path.read_bytes()
        before_executable = hashlib.sha256((installed / "Contents/MacOS/Beiral").read_bytes()).hexdigest()
        original_hash = checksum.read_text()
        checksum.write_text("0" * 64 + "  " + asset_name + "\n")
        result = install()
        assert result.returncode == 1 and "SHA-256 mismatch" in result.stderr and plist_path.read_bytes() == before_plist
        assert hashlib.sha256((installed / "Contents/MacOS/Beiral").read_bytes()).hexdigest() == before_executable
        run("codesign", "--verify", "--strict", str(installed))
        checksum.write_text(original_hash)
        shutil.rmtree(installed)
        shutil.copytree(fixture_app, installed, symlinks=True)
        plist_path = installed / "Contents/Info.plist"
        plist = plistlib.loads(plist_path.read_bytes())
        plist["CFBundleShortVersionString"] = "999.0.0"
        plist_path.write_bytes(plistlib.dumps(plist))
        sign(installed)
        before = plist_path.read_bytes()
        result = install()
        assert result.returncode == 0 and plist_path.read_bytes() == before, result.stderr
        # A sound package signed with another certificate is refused, and nothing changes. So is an installer
        # that does not know the certificate.
        plist["CFBundleShortVersionString"] = "0.0.1"
        plist_path.write_bytes(plistlib.dumps(plist))
        sign(installed)
        before = plist_path.read_bytes()
        for unknown, message in [("0" * 40, "not signed with the certificate"), ("", "does not know the certificate")]:
            result = install(BEIRAL_SIGNER=unknown)
            assert result.returncode == 1 and message in result.stderr, result.stderr
            assert plist_path.read_bytes() == before and not list(installed.parent.glob(".beiral.*"))
        # The installer as published, with the certificate written in it by the line make-signing-cert.sh prints.
        source = (ROOT / "scripts/install.sh").read_text()
        configured, count = re.subn(r'(?m)^SIGNER="\$\{BEIRAL_SIGNER-[0-9a-f]*\}"$', f'SIGNER="${{BEIRAL_SIGNER-{signer}}}"', source)
        assert count == 1
        assert """SIGNER="\\${BEIRAL_SIGNER-$(echo""" in (ROOT / "scripts/make-signing-cert.sh").read_text()
        (work / "install.sh").write_text(configured)
        published = env | {"BEIRAL_NO_OPEN": "1"}
        published.pop("BEIRAL_SIGNER")
        # While one installation runs, another one leaves without touching anything; a dead one does not block.
        lock = Path(env["TMPDIR"]) / "com.lucasruon.Beiral.install"
        lock.symlink_to(str(os.getpid()))
        result = install()
        assert result.returncode == 1 and "Another installation" in result.stderr, result.stderr
        assert plist_path.read_bytes() == before and lock.is_symlink()
        lock.unlink()
        lock.symlink_to("99999999")
        result = subprocess.run(["bash", str(work / "install.sh")], env=published, text=True, capture_output=True)
        assert result.returncode == 0 and not lock.is_symlink(), result.stderr
        assert plistlib.loads(plist_path.read_bytes())["CFBundleShortVersionString"] == version
        # Of several that find a dead installation at once, one installs.
        for _ in range(3):
            plist_path.write_bytes(before)
            sign(installed)
            lock.symlink_to("99999999")
            racing = [subprocess.Popen(["bash", "scripts/install.sh"], env=env | {"BEIRAL_NO_OPEN": "1"}, text=True,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE) for _ in range(8)]
            errors = [process.communicate()[1] for process in racing]
            assert sorted(process.returncode for process in racing) == [0] + [1] * 7, errors
            assert sum("Another installation" in error for error in errors) == 7, errors
            assert not list(work.glob("com.lucasruon.Beiral.install*"))
        # The release step reads the same line.
        pattern = re.search(r"sed -n '(.*)' scripts/install\.sh", (ROOT / ".github/workflows/release.yml").read_text())[1]
        assert run("sed", "-n", pattern, str(work / "install.sh")).stdout.strip() == signer
        plist_path.write_bytes(before)
        sign(installed)
        before = plist_path.read_bytes()
        # Another installation finishes, or another item appears, during the download.
        curl = stubs / "curl"
        for change, message in [(f'plutil -replace CFBundleShortVersionString -string 5.0.0 "{plist_path}"', "changed at"),
                                (f'plutil -replace CFBundleIdentifier -string other "{plist_path}"', "Another item")]:
            curl.write_text(f'#!/bin/bash\n/usr/bin/curl "$@"; s=$?\ncase "$*" in *.sha256*) {change} ;; esac\nexit $s\n')
            curl.chmod(0o755)
            plist_path.write_bytes(before)
            result = install()
            assert result.returncode == 1 and message in result.stderr, result.stderr
            assert installed.is_dir() and plist_path.read_bytes() != before
        curl.unlink()
        plist_path.write_bytes(before)
        ok("installer cases")
        # An older ad-hoc bundle has a different designated requirement.
        plist["CFBundleShortVersionString"] = "0.0.1"
        plist_path.write_bytes(plistlib.dumps(plist))
        run("codesign", "--force", "--sign", "-", str(installed))
        events.write_text("")
        result = install()
        assert result.returncode == 0, result.stderr
        assert events.read_text().count("tccutil reset All com.lucasruon.Beiral") == 1
        assert "macOS will ask for permissions again" in result.stdout
        # The same version, built with another signature, becomes the one from the release; after that, nothing to do.
        run("codesign", "--force", "--sign", "-", str(installed))
        for resets in [1, 0]:
            events.write_text("")
            result = install()
            assert result.returncode == 0 and events.read_text().count("tccutil") == resets, result.stderr
        plist_path.write_bytes(plistlib.dumps(plist))
        sign(installed)
        events.write_text("")
        result = install()
        assert result.returncode == 0 and "tccutil" not in events.read_text(), result.stderr
        plist_path.write_bytes(plistlib.dumps(plist))
        (installed / "Contents/Resources/rollback-marker").write_text("previous")
        sign(installed)
        (stubs / "open").write_text("#!/bin/bash\nexit 1\n")
        result = install()
        assert result.returncode == 1 and (installed / "Contents/Resources/rollback-marker").read_text() == "previous", result.stderr
        # With the permissions already reset, the new app stays even if it does not open.
        run("codesign", "--force", "--sign", "-", str(installed))
        events.write_text("")
        result = install()
        assert result.returncode == 1 and "Could not open" in result.stderr, result.stderr
        assert events.read_text().count("tccutil") == 1
        assert plistlib.loads(plist_path.read_bytes())["CFBundleShortVersionString"] == version
        ok("permissions reset only when the signature changes")
    finally:
        server.shutdown()
        server.server_close()

    # Each note cites its pull request, also when it mentions one whose number starts the same way.
    notes = runpy.run_path(str(ROOT / "scripts/release-notes.py"))
    assert notes["cite"](["- Fixes #12", "- Fixes #1", "  detail"], 1) == ["- Fixes #12 (#1)", "- Fixes #1", "  detail"]
    # Only list items are published: not the notes of internal pull requests nor what follows the section.
    def pull(number, english, portuguese):
        return {"number": number, "body": f"Intro\n\n## Release notes\n\n{english}\n\n### Portuguese\n\n{portuguese}"}
    def compose(*pulls):
        with contextlib.redirect_stderr(io.StringIO()) as log:
            return notes["compose"]("o/r", "v1.0.1", "abc", "v1.0.0", list(pulls)), log.getvalue()
    internal = pull(2, "No change for people who use the app.", "Nada muda para quem usa o app.\n\nCloses #9\n\nSignature")
    text, log = compose(pull(1, "- One\n  detail", "- Um\n  detalhe"), internal, pull(3, "- Two", "- Dois\n\nCloses #8"))
    assert "# Beiral 1.0.1\n\n- One (#1)\n  detail\n- Two (#3)\n\n## Install" in text, text
    assert "\n\n- Um (#1)\n  detalhe\n- Dois (#3)\n\n### " in text, text
    for left_out in ("No change for people", "Nada muda", "Closes #", "Signature"):
        assert left_out not in text and left_out in log, left_out
    text, _ = compose(pull(5, "* One\n+ Two", "1. Um\n - Dois\n\n Closes #7\n\n ### Tests\n\n- [x] swift test"))
    assert "\n\n- One (#5)\n- Two (#5)\n\n## Install" in text and "\n\n- Um (#5)\n- Dois (#5)\n\n### " in text, text
    text, _ = compose(internal)
    assert "- Maintenance and distribution improvements." in text and "- Melhorias de manutenção e distribuição." in text, text
    for portuguese in ("Nada muda para quem usa o app.", "### Tests\n\n- [x] swift test"):
        try:
            compose(pull(4, "- Three", portuguese))
        except ValueError as error:
            assert "#4" in str(error)
        else:
            raise AssertionError(f"changes listed in only one language were accepted: {portuguese}")

    # Exercise the release gate in a disposable repository, never this worktree.
    repo = work / "repo"
    (repo / "Resources").mkdir(parents=True)
    (repo / "scripts").mkdir()
    shutil.copy2(ROOT / "scripts/release-plan.sh", repo / "scripts/release-plan.sh")
    shutil.copy2(ROOT / "Resources/Info.plist", repo / "Resources/Info.plist")
    initial_plist = repo / "Resources/Info.plist"
    initial = plistlib.loads(initial_plist.read_bytes())
    initial["CFBundleShortVersionString"] = "1.0.0"
    initial["CFBundleVersion"] = "1"
    initial_plist.write_bytes(plistlib.dumps(initial))
    (repo / "Sources").mkdir()
    (repo / "Sources/app.swift").write_text("// Initial\n")
    run("git", "init", "-q", str(repo))
    def git(*args):
        return run("git", "-C", str(repo), *args).stdout.strip()
    def commit():
        git("add", ".")
        git("-c", "user.name=Release Test", "-c", "user.email=release-test",
            "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "-qm", "Fixture")
    commit()
    base = git("rev-parse", "HEAD")
    git("tag", "v1.0.0")
    (repo / "Sources/app.swift").write_text("// Changed\n")
    commit()
    result = subprocess.run(["bash", "scripts/release-plan.sh", "HEAD", base], cwd=repo, capture_output=True)
    assert result.returncode == 1 and b"already has a release" in result.stderr, result.stderr
    # Each file the disk image is built from counts on its own.
    branch = git("branch", "--show-current")
    for name in ["scripts/appintents-protocols.json", "Resources/en.lproj/Localizable.strings", "Helper/mediabridge.m",
                 "Package.resolved", "scripts/dmg/background.swift", "scripts/make-icon.swift", "THIRD-PARTY-LICENSES.md"]:
        git("checkout", "-q", "-B", "single", base)
        single = repo / name
        single.parent.mkdir(parents=True, exist_ok=True)
        single.write_text("changed\n")
        commit()
        result = subprocess.run(["bash", "scripts/release-plan.sh", "HEAD", base], cwd=repo, capture_output=True)
        assert result.returncode == 1 and b"already has a release" in result.stderr, (name, result.stderr)
    git("checkout", "-q", branch)
    p = repo / "Resources/Info.plist"
    data = plistlib.loads(p.read_bytes())
    data["CFBundleShortVersionString"] = "1.0.1"
    data["CFBundleVersion"] = "2"
    p.write_bytes(plistlib.dumps(data))
    commit()
    run("bash", "scripts/release-plan.sh", "HEAD", base, cwd=repo)
    for bad, build, message in [("1.1", "2", b"Invalid version"), ("1.0.00", "2", b"Invalid version"), ("0.9.9", "2", b"older than"), ("1.0.1", "1", b"CFBundleVersion")]:
        p.write_bytes(plistlib.dumps(data | {"CFBundleShortVersionString": bad, "CFBundleVersion": build}))
        commit()
        for args in [["HEAD", base], ["HEAD"]]:
            result = subprocess.run(["bash", "scripts/release-plan.sh", *args], cwd=repo, capture_output=True)
            assert result.returncode == 1 and message in result.stderr, (bad, build, args, result.stderr)
    workflow = (ROOT / ".github/workflows/release.yml").read_text()
    for command in ["swift test", "bash Tests/strings-check.sh", "bash Tests/clean-check.sh"]:
        assert command in workflow
    assert "pull_request:" in workflow and "runs-on: xcode-27" in workflow
    ok("pull requests need a version bump and run every check")
    publish = workflow.split("\n  publish:", 1)[1]
    condition = next(line for line in publish.splitlines() if line.strip().startswith("if:"))
    assert "!github.event.repository.private" in condition
    assert "github.event_name != 'pull_request'" in condition
    assert "github.ref == 'refs/heads/main'" in condition
    expression = condition.partition("if:")[2].strip()
    for private in [False, True]:
        for event in ["push", "pull_request"]:
            for ref in ["refs/heads/main", "refs/heads/feature"]:
                for publish in ["true", "false"]:
                    values = {"github.event.repository.private": private, "github.event_name": event,
                              "github.ref": ref, "needs.build.outputs.publish": publish}
                    translated = expression
                    for key in sorted(values, key=len, reverse=True):
                        translated = translated.replace(key, repr(values[key]))
                    translated = translated.replace("&&", " and ").replace("||", " or ")
                    translated = re.sub(r"!(?!=)", " not ", translated).strip()
                    # Only constants and boolean/comparison operators may reach eval.
                    import ast
                    tree = ast.parse(translated, mode="eval")
                    allowed = (ast.Expression, ast.BoolOp, ast.And, ast.Or, ast.UnaryOp, ast.Not,
                               ast.Compare, ast.Eq, ast.NotEq, ast.Constant, ast.Load)
                    assert all(isinstance(node, allowed) for node in ast.walk(tree))
                    actual = eval(compile(tree, "<publish condition>", "eval"), {"__builtins__": {}})
                    assert actual == (publish == "true" and event != "pull_request" and not private and ref == "refs/heads/main")
    # The persistent certificate only reaches the step that signs a release from main.
    gate = ("steps.plan.outputs.publish == 'true' && github.event_name != 'pull_request' && "
            "!github.event.repository.private && github.ref == 'refs/heads/main'")
    secrets = [line.strip() for line in workflow.splitlines() if "secrets." in line]
    assert secrets == [f"{name}: ${{{{ {gate} && secrets.{name} || '' }}}}"
                       for name in ["BEIRAL_SIGN_P12", "BEIRAL_SIGN_P12_PASSWORD"]], secrets
    ok("private repository never publishes")
