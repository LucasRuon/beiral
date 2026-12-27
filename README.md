[Português](README.pt-BR.md) · [Website](https://lucasruon.github.io/beiral/?lang=en) · [Download](https://github.com/LucasRuon/beiral/releases/latest)

# Beiral

Beiral is an open-source Mac app that turns the notch, or the top of a screen without one, into a place for your music,
files, clipboard history, screen captures and small widgets.

It lives in the menu bar. Move the pointer to the middle of the top edge of the screen to open it.

![The notch open on Home, with music playing and the widgets beside it](docs/images/en/home.png)

## Install

Requires macOS 26 (Tahoe) or later on a Mac with Apple Silicon.

### Terminal (recommended)

```bash
curl -fsSL --retry 3 https://raw.githubusercontent.com/LucasRuon/beiral/main/scripts/install.sh | bash
```

Run the same command to install or update. The script downloads the latest release, checks the SHA-256 of the disk
image and that the app is signed with the certificate of the Beiral releases, copies it to `/Applications` (or updates
the copy in `~/Applications`), removes the quarantine flag and opens it. If the installed version is newer, or is the
same and signed with that certificate, nothing is changed; a copy of the same version that is not the release one is
replaced. To install a specific version, replace `| bash` with `| BEIRAL_VERSION=1.0.0 bash`.

### DMG

Download `Beiral-<version>.dmg` from the [latest release](https://github.com/LucasRuon/beiral/releases/latest), open it
and drag Beiral to **Applications**. The release also has a `.sha256` file:
`shasum -a 256 -c Beiral-<version>.dmg.sha256`.

## First launch

The app is **not notarized by Apple**, so macOS may block a copy downloaded with a browser. After checking that it came
from this repository, choose one of these:

- Open **System Settings › Privacy & Security**, find the message about Beiral and click **Open Anyway**.
- Or run `xattr -dr com.apple.quarantine /Applications/Beiral.app` in Terminal.

On the first launch, a welcome tour explains the main features and lets you turn off the parts you will not use.

## Features

- **Home** shows what is playing on the Mac, with artwork and controls, next to the widgets you choose.
- **Shelf** keeps files, links and text in the notch. Files dropped there are copied, and the originals stay where they
  are. Send them by AirDrop, convert or compress them.
- **Basket**: shake what you are dragging and a holding area opens near the pointer.
- **Clipboard panel**: press ⌃⌘6 to search what you copied, filter it, keep favorites and pinboards and paste into the
  app you were in.
- **Capture and recording**: area, window, full screen and scrolling screenshots, text and QR codes read from the
  screen, an image editor, pinned images, screen recording as MP4 or GIF and a video editor. The Capture area also
  repeats the last area (Previous Area), captures the whole screen after a countdown (With Timer), lets you select an
  area and then choose what to do with it (All-in-One), brings back the last capture (Reopen Last), opens an image you
  copied (Copied Image), searches your captures (Capture History) and hides the desktop icons.
- **Messages**: read and reply to the conversations of the Messages app.
- **AI agents**: follow Claude Code, Codex, Cursor, Copilot CLI, Antigravity and Grok. Where the agent allows it, approve
  requests from the notch.
- **Widgets**: Calendar, Notes, To-dos, Pomodoro, Timers, Clipboard, Mirror, Pulse, Shortcuts, Terminal, Prompter,
  Volume, AI Usage and Weather.
- **Notices**: volume, brightness and Caps Lock, battery and charger, timers, headphones and downloads.
- **Lock screen** (off by default): music and widgets while the Mac is locked.
- Video download from a copied link, through the `yt-dlp` you have installed.
- Actions for the Shortcuts app, a Share extension, Services menu items and, if you turn it on, `beiral://` links.

Which areas appear in the menu of the open notch, and whether the menu shows their names, you choose in Settings. Home
is always there, and Widgets appears while a widget you have on is neither in Home nor in an area of its own.

![The Shelf with a few files](docs/images/en/shelf.png)

![The Clipboard panel with a history of copied items](docs/images/en/clipboard.png)

![The image editor with an annotated screenshot](docs/images/en/capture.png)

![The Agents area following a session](docs/images/en/agents.png)

## Permissions, data and network

"On by default" is the factory setting. Every permission is optional and unlocks only the feature described. Each
permission is requested only when you use the feature that needs it, with one exception in Music: if Spotify or Apple
Music is open and the system has not reported a track yet, or does not answer, Beiral reads that app directly and macOS
may ask for Automation on its own. "Private macOS API" means an interface Apple does not document, which a macOS update
can change or remove.

| Feature | Permission asked | Reads or writes | Internet | Private macOS API | On by default |
|---|---|---|---|---|---|
| Music | None to read what the Mac is playing. Automation when Spotify or Apple Music is read directly (chosen as the source, or when the system reading does not answer or has not reported a track yet). Screen & System Audio Recording for the optional real-time spectrum | Title, artist, album, artwork and playback position | Only Spotify artwork, from the address Spotify gives, when Spotify is read directly | Yes: MediaRemote, loaded inside `/usr/bin/perl` | Yes (real-time spectrum off) |
| Lock screen | Calendar, only for the appointment widget | Shows music, battery, timers and what you add (next event, to-dos, agents) while the Mac is locked; controls work without the password | Only what Weather and Lyrics fetch, if you turn them on | Yes: SkyLight | No (the padlock animation and the lock sounds are on) |
| Messages | Full Disk Access; Automation on the first reply; Contacts for names and Microphone for voice notes, both optional | Reads the Messages database, read-only; voice notes and attachment copies go to `~/Pictures/Beiral` and are deleted after a day | None of its own; the Messages app sends what you write | No | Yes (reads only with Full Disk Access) |
| AI agents | Automation to type into a session's terminal | Events from the hooks you install, which edit the agent's configuration file and keep a copy of the original; local session logs in `~/.claude/projects` and `~/.codex/sessions` for usage and estimated cost | None | No | Yes (hooks only when you click Install) |
| Video download (yt-dlp) | Downloads folder | Watches the clipboard for video links when `yt-dlp` is installed; saves the video to Downloads or the folder you choose | The video's site, through your `yt-dlp`, only when you ask for the download | No | Yes (needs `yt-dlp`) |
| Weather (Open-Meteo) | Location, only if you choose "where the Mac is" | Rounded coordinates or the city you type; keeps the last forecast on the Mac | `api.open-meteo.com`, `air-quality-api.open-meteo.com` and `geocoding-api.open-meteo.com` | No | No |
| Lyrics (LRCLIB) | None | Sends the title, artist, album and duration of the song | `lrclib.net` | No | No |
| Link previews | None | The links you copy, without known tracking parameters; sensitive and local network links are left out | The page of the link and the third parties it loads from, which see your IP address; the interactive preview asks once, and the answer counts for the next links | No | No |
| New version notice | None | The number of the latest release | `api.github.com`, at most once a day and when you click Check Now | No | Yes |
| Clipboard history | Accessibility, to paste directly into the app and for Stack to see the ⌘V you press in other apps | What you copy, kept in memory; if you turn on saving, encrypted on disk with the key in the Keychain. Reads the text in images on this Mac | None | No | Yes (saving to disk off) |
| Capture and recording | Screen Recording; Accessibility for automatic scrolling; Microphone, Camera and Input Monitoring only if you turn on sound, camera or keystrokes | Saves captures and recordings to `~/Pictures/Beiral` or the folder you choose; captures you do not save stay in `~/Library/Caches/Beiral/Capturas`, and those older than 3 days are deleted when the app opens or at a later capture. The recording studio, on from the factory, also notes the pointer and clicks for automatic zoom and, if Input Monitoring or Accessibility is already granted, the instant of each keystroke (not which key) | None | No. Only if you hand it ⇧⌘3, ⇧⌘4 and ⇧⌘5, it runs a helper from a private framework to apply the change | Yes (microphone, camera and keystrokes off) |
| Volume and brightness notices | Accessibility, only to replace the macOS notice | Volume, brightness, Caps Lock and, with the permission, the media keys | None | Yes: DisplayServices, for brightness | Yes (replacing the macOS notice off) |
| Per-app volume | System Audio Recording, on the first adjustment | The sound of the app you turned down, to change its volume; nothing is recorded | None | Yes: TCC, to check and request the permission, and `responsibility_get_pid_responsible_for_pid`, to find which app each sound comes from | Yes (acts only below 100%) |
| Headphones and Bluetooth notice | Bluetooth | Accessory name and battery level | None | Yes: an undocumented IOKit function for accessory batteries | No |
| Download progress | Downloads folder | Names and sizes of the temporary files of downloads in progress | None | No | No |
| Calendar and reminders | Calendar and Reminders, when you click to allow | Shows, creates and deletes events; shows, creates and completes reminders | None of its own; macOS syncs your accounts | No | Yes |
| Mirror | Camera, when you first turn it on | Shows the camera; records nothing | None | No | Yes (camera off until you turn it on) |
| Prompter | Microphone and Speech Recognition, only to follow your voice | Your scripts; speech is recognized on the Mac | None | No | Yes (scrolls by speed until you choose voice) |
| Send a note to Apple Notes | Automation (Notes) | Creates the note in the Notes app | None | No | Yes (only when you ask) |

## Privacy

Beiral collects no usage data, has no account and has no server of its own. The app uses the internet only for the
items in the table above. What your shortcuts, scripts and Terminal sessions do is up to you.

The `beiral://` links are off by default, because any app or web page can open a link. Saving the clipboard history to
disk is off by default too, and items that password managers mark as hidden are never kept.

## Requirements

- macOS 26 (Tahoe) or later.
- Apple Silicon (arm64). Intel Macs are not supported.
- Optional: `yt-dlp` to download videos; `ffmpeg` to trim videos, to download above 1080p and to convert a video to
  GIF; `cwebp` and `gif2webp` to convert images and GIFs to WebP. Beiral does not install them.

## Language

The interface is in English and Brazilian Portuguese. Beiral follows the first of the two in your Mac's language list,
and uses English if neither is there. To choose one, open **Settings › General › Language** and relaunch the app.

![Settings, General page, with the language picker](docs/images/en/settings.png)

## Build

Requires Xcode 26 (Swift 6.2).

```bash
git clone https://github.com/LucasRuon/beiral.git
cd beiral
./scripts/build.sh             # creates build/Beiral.app
./scripts/build.sh --install   # also copies it to /Applications and opens it
swift test
```

Without a certificate named "Beiral" in your keychain, the build is signed ad hoc and macOS asks for the permissions
again after each build. `scripts/make-signing-cert.sh` creates one; read its header first. See
[CONTRIBUTING.md](CONTRIBUTING.md) before sending a change.

## License

[MIT](LICENSE). Licenses of the code from other projects are in [THIRD-PARTY-LICENSES.md](THIRD-PARTY-LICENSES.md).
