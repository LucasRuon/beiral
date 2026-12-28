# Contributing to Beiral

## Language

The repository is in English: code comments, logs, script output, test names, commit messages, pull requests and release
notes. Interface texts are written in English and translated to Brazilian Portuguese. `README.pt-BR.md` is the
Portuguese copy of `README.md`; change both together.

Commits follow [Conventional Commits](https://www.conventionalcommits.org/), with a subject of at most 72 characters.

## Adding a text with its translation

1. Write the English text in the code, in place: `Text("Copy Command")` or `String(localized: "Copied")`. The English
   text is the key.
2. Add the key to `Resources/en.lproj/Localizable.strings`, with the same text as its value, and to
   `Resources/pt.lproj/Localizable.strings`, with the Portuguese one. Keep the same specifiers (`%@`, `%lld`). The
   Share extension has its own tables in `Resources/Share`, and Siri phrases go in `AppShortcuts.strings`.
3. Add the new key to `CHANGED` in `Tests/portuguese-baseline.py`, with the Portuguese text and the reason.
4. Run `bash Tests/strings-check.sh`. It points at the file and line of a missing or unused translation.

## Proofs

Run these before opening a pull request. On every pull request, the release workflow runs
all of them except `strings-tests.sh` and `clean-tests.sh`, which only run on your Mac.

```bash
swift test
bash Tests/strings-check.sh
bash Tests/strings-tests.sh
bash Tests/clean-check.sh
bash Tests/clean-tests.sh
python3 Tests/docs-tests.py    # after swift build or swift package resolve
```

If you change the installer, the disk image or the signing, also run `bash Tests/release-tests.sh` after
`./scripts/make-dmg.sh`. It needs a signing certificate and a graphical session.

Do not weaken, delete or skip a test to make it pass.

## Pull requests and release notes

Release notes come from the pull requests merged since the last release. When a change is visible to the people who use
the app, add these two sections to the pull request description, both filled in:

```markdown
## Release notes

- The Shelf keeps the file order after a relaunch.

### Portuguese

- A Bandeja mantém a ordem dos arquivos depois de reabrir.
```

`scripts/release-notes.py` reads them. A pull request without a `## Release notes` section is left out of the notes.
Only list items are published: any other text in these sections, such as "No change for people who use the app.", stays
in the pull request.

## Version

A pull request that changes what goes in the disk image of an already released version fails the release workflow. To
release, raise `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`, add the version at the top
of `Sources/Beiral/System/ReleaseNotes.swift`, in both languages, and update the tests that list the versions. Merging
to `main` publishes the release once the repository is public.

## Personal data

Never commit personal data: names, e-mail addresses, phone numbers, home folder paths, messages, contacts, tokens,
keys or certificates. This also applies to test fixtures and screenshots, which use made-up content only.
`Tests/clean-check.sh` catches part of this; it does not replace reading your own diff.
