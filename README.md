<p align="center">
  <img src="assets/logo/listo-icon-1024.png" width="128" alt="Listo's app icon">
</p>

<h1 align="center">Listo</h1>

<p align="center"><strong>Hold. Speak. Listo.</strong></p>

Listo is a small Mac app that lives in the menu bar and lets you dictate into any app. Hold a key
in Slack, Mail, a browser or a code editor, say what you mean, let go, and your words are typed
where your cursor was. The transcription is done by the voice dictation built into Claude Code,
Anthropic's coding assistant, so you need a Claude.ai account that includes Claude Code.

**[Install Listo](#install)** · [What it does](#what-it-does) ·
[Privacy and permissions](#privacy-and-permissions) · [Troubleshooting](#troubleshooting)

> **Status:** early (0.1.0). macOS only. Listo depends on how Claude Code draws its screen and
> writes its debug log, which are not a public interface, so a Claude Code update can break it.
> See [Compatibility](#compatibility). Anthropic has not approved Listo, and using it may fall
> outside Anthropic's terms; see [Anthropic's terms](#anthropics-terms).

[![Watch the Listo launch film (43 seconds)](assets/video/listo-launch-poster.jpg)](assets/video/listo-launch.mp4)

*Watch the launch film (43 seconds, with sound).*

## What it does

- **Hold to talk.** Hold <kbd>Fn</kbd> (the 🌐 key on newer keyboards), speak, and let go. The
  transcript appears at your cursor.
- **Hands-free.** Press the shortcut twice quickly to keep recording without holding it. Press it
  again to finish, or <kbd>Esc</kbd> to throw the recording away.
- **A listening capsule.** A small waveform appears when recording has really started, so you know
  when to talk. If no speech was heard, it shakes instead of pasting.
- **Picks up where you left off.** A transcript pasted right after a word or sentence gets a space
  before it, so several dictations in a row read as one text.
- **Clipboard fallback.** If the field you dictated from lost focus, Listo copies the transcript
  so you can paste it yourself. Turn on *Copy Transcripts* to keep a clipboard copy
  even when Listo inserts the text for you.
- **Microphone control.** Pick a microphone in the *Microphone* menu, or leave it on *Automatic*.
  *Keep Headphones in High Quality* records from a wired or built-in microphone, so Bluetooth
  headphones don't drop to call quality. With the lid closed, Listo never records from the
  built-in microphone, which hears only silence then. When dictation uses another microphone than
  the one you picked, the menu names it and says why.
- **Your own shortcut.** *Change Shortcut…* in the menu sets another one: any modifier key, or
  several held together, from <kbd>Fn</kbd>, <kbd>Control</kbd>, <kbd>Option</kbd>,
  <kbd>Shift</kbd> and <kbd>Command</kbd>, with left and right keys counted separately. Letters and
  other keys can't be part of it, and <kbd>Shift</kbd> alone isn't allowed, since every capital
  would start a dictation. *Play Sounds* turns the sound cues on or off.
- **Ready when you log in.** Turn on *Open at Login* and Listo starts with your Mac. If macOS wants
  your approval first, the menu says so and opens Login Items in System Settings.

### Why Listo exists

Claude Code's speech-to-text is one of the best around. It catches technical words, punctuates
the way you would, and copes with the half-finished sentences people actually say. But it only
works in one place: the Claude Code prompt in your terminal.

Your writing happens everywhere else, and switching to a terminal, dictating, copying and
switching back breaks your train of thought. Listo removes that loop. It keeps a private Claude
Code session running in the background, presses Claude Code's voice key for you while you hold
yours, and puts the result in your text field or on the clipboard.

## Requirements

- macOS 13 (Ventura) or later, on Apple silicon or Intel. What was tested on which version is in
  [Compatibility](#compatibility).
- A Claude.ai account whose plan includes [Claude Code](https://code.claude.com/docs/en/setup),
  and Claude Code 2.1.290 or later signed in with that account. If Claude Code is missing, too old
  or signed out, Listo says so and offers a button that fixes it. Sign-ins with an API key, or
  through Bedrock, Vertex or Foundry, have no voice mode and do not work.

That is all for the download: Listo carries everything else it needs. Building it yourself also
needs Apple's Command Line Tools; see [Build from source](#build-from-source).

## Install

There are three ways in. Pick one:

- [Install with Claude](#install-with-claude): let Claude Code do the build for you.
- [Download the disk image](#download) and install it by hand.
- [Build from source](#build-from-source) on your own Mac.

### Install with Claude

If Claude Code is already on your Mac, it can follow this README for you and walk you through the
steps only you can do. Open Claude Code in Terminal and paste this prompt:

```text
Install Listo on this Mac by following the README at https://github.com/LucasACH/listo.
First check its Requirements, including Apple's Command Line Tools, and stop if one is missing.
Then build it from source into /Applications and open it.
Never use sudo. Ask me before changing anything outside the Listo install or any security setting.
Don't grant Microphone or Accessibility yourself: tell me what to click and wait for me.
Finish by having me hold Fn in any app, speak and let go. If no text appears, point me to the
README's Troubleshooting section.
```

### Download

Listo is not signed with an Apple Developer ID, so the first time you open it macOS says it cannot
verify the app. That is expected. If you'd rather not trust a download, [build it from
source](#build-from-source) instead.

1. Download `Listo-<version>-unsigned.dmg` from the [latest release](../../releases/latest).
2. Open it and drag Listo to Applications.
3. Open Listo from Applications. When macOS refuses, press *Done* (not *Move to Trash*).
4. Open System Settings › Privacy & Security, scroll down to the message about Listo and press
   *Open Anyway*. Confirm with your password or Touch ID, then press *Open Anyway* once more.

   Or, in Terminal, skip steps 3 and 4 with:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Listo.app
   ```

5. Continue with [First use](#first-use).

If you open Listo straight from the disk image or from Downloads, it offers to move itself to
Applications first. Accept: permissions given to a copy anywhere else are lost when that copy goes
away.

### Build from source

You need Apple's Command Line Tools, Apple's free developer tools for Terminal. To install them,
run `xcode-select --install` in Terminal and follow the dialog. The first build also needs a
network connection, to download the sources of tmux (see [How it works](#how-it-works)).

1. In Terminal, run:

   ```sh
   git clone https://github.com/LucasACH/listo.git
   cd listo
   scripts/build.sh
   open Listo.app
   ```

   This builds `Listo.app` inside the `listo` folder and opens it from there. To build straight
   into Applications instead, run `LISTO_APP=/Applications/Listo.app scripts/build.sh` and then
   `open /Applications/Listo.app`.
2. Continue with [First use](#first-use). An app you built on your own Mac opens without the
   "cannot verify" warning.

## First use

1. When Listo opens, macOS asks for the microphone. Press *Allow*.
2. macOS then asks you to allow Listo under *Accessibility*. Open System Settings › Privacy &
   Security › Accessibility and turn on Listo. Accessibility lets Listo see the shortcut and paste
   into other apps.
3. Listo's setup window lists what it needs: **Microphone**, **Accessibility**, **Claude Code**
   and **Try It**, each with a button for what is missing. If Claude Code is not installed, too
   old or not signed in, press the button in its row. Terminal opens and runs Anthropic's
   installer, the update or the sign-in. Follow it until Claude Code shows its prompt, then go back
   to Listo: it notices by itself. If the window says *Reopen Listo*, press it.
4. Click into a text field, hold <kbd>Fn</kbd>, speak, and let go. If Listo says *Transcript Copied*,
   press <kbd>⌘V</kbd> where you want the text.

Listo lives in the menu bar. If its mark is hidden there (behind the camera notch or a full menu
bar), open Listo again from Applications to get its window, or choose *Setup…* from its menu at
any time.

## Privacy and permissions

Listo asks macOS for two permissions:

- **Microphone.** Claude Code does the recording, and macOS holds Listo responsible for it, so
  the prompt names Listo. The microphone is live only during a dictation: while you hold the
  shortcut, or in hands-free mode until you finish or discard it.
- **Accessibility.** Listo watches key presses, modifier keys and mouse clicks to see the
  shortcut, and passes every one of them on unchanged. The one exception is <kbd>Esc</kbd> while
  a dictation is running, which Listo keeps for itself to discard it. Accessibility also lets
  Listo find and write to the focused text field, send ⌘V to it where the app ignores that write,
  and read the character before the cursor for spacing. Listo never writes to password fields or
  while Secure Input is active.

Where your words go:

- Your audio goes to Anthropic for transcription, exactly as with
  [voice dictation in Claude Code](https://code.claude.com/docs/en/voice-dictation). Transcription
  runs on your own Claude.ai account; no API key is needed. Listo itself has no network code. It
  sends nothing anywhere else and collects no telemetry or usage data.
- The transcript is taken out of Claude Code's prompt without being submitted, so it is never sent
  to Claude as a message.
- Listo inserts text directly into the field you dictated from through Accessibility. Browsers
  and Electron apps ignore that, so there Listo pastes with ⌘V: it borrows the clipboard, marks the
  transcript transient and concealed so clipboard managers that honour those marks skip it, and
  puts your previous contents back as soon as the app has read it. If the field lost focus, the
  transcript is copied instead. *Copy Transcripts* also keeps every inserted transcript on the
  clipboard.

Your Claude account:

- Listo runs the official, unmodified `claude` program on your Mac, signed in by you through
  Claude Code's own sign-in. Listo never reads, stores or passes on your account's sign-in tokens.
- To check the sign-in, it reads what `claude auth status` reports: whether you are signed in, and
  with which kind of account. The menu shows the account's email and plan; Listo keeps them
  nowhere else.
- The *Install Claude Code…*, *Update Claude Code…*, *Sign In…* and *Open Claude Code…* buttons
  open Terminal on a script you can read. Install runs Anthropic's installer
  (`curl -fsSL https://claude.ai/install.sh | bash`); update runs `claude update`, and falls back
  to the installer if that fails; sign-in runs `claude auth login --claudeai`.

What Listo keeps on your Mac:

| Where | What |
| --- | --- |
| `~/Library/Application Support/Listo/workspace` | An empty folder that Claude Code runs in. Claude Code records it as a trusted folder in its own settings |
| `~/Library/Application Support/Listo/Listo Setup.command` | The script a setup button last opened in Terminal, if you used one |
| `~/Library/Logs/Listo/listo.log` | What failed, and facts about what Claude Code's screen showed then (never its text, except at startup). Never a transcript. Up to 512 KB, plus one older file |
| `/tmp/listo-…` | The background session's tmux socket, Claude Code's debug log, draft and recovery record. Removed once Listo confirms the session has stopped |
| The app's preferences (`io.github.LucasACH.listo`) | Your shortcut, the microphone you picked, and the menu's on/off choices |

## Anthropic's terms

Anthropic has not approved Listo. Its
[Claude Code terms](https://code.claude.com/docs/en/legal-and-compliance) say that signing in with
a Claude.ai account is meant for ordinary use of Claude Code, and its
[Consumer Terms](https://www.anthropic.com/legal/consumer-terms) bar using its services through a
script unless Anthropic allows it. Listo drives Claude Code with software and uses its voice mode
outside the terminal, so it may fall outside those terms. Anthropic can enforce them without
notice, and that could mean limits on your Claude account or a change that stops Listo working.
Decide for yourself whether that risk is acceptable before you use Listo.

## Updating

Because Listo is not signed with a Developer ID, macOS treats each new version as a different app,
so after an update you have to give the Accessibility permission again.

1. Quit Listo from its menu.
2. Replace it with the new version: drag the new download into Applications, or, for a source
   build, run `git pull` and then `scripts/build.sh` in the `listo` folder (with the same `LISTO_APP`
   setting if you used one).
3. In System Settings › Privacy & Security › Accessibility, remove Listo with the minus button,
   then add it again with the plus button. Quit Listo before you remove it. A running copy checks
   its permission every second (four times a second during a dictation) and, once it is gone,
   stops watching the keyboard and ends any dictation; until that check, keys and clicks can
   pause for a moment.
4. Open Listo. A downloaded version needs *Open Anyway* again, as in [Download](#download), and
   macOS may ask for the microphone again.

## Troubleshooting

- **Fn opens the emoji picker or changes the keyboard language.** In System Settings › Keyboard,
  set *Press 🌐 key to* to *Do Nothing*, or pick another shortcut with *Change Shortcut…*. On a
  keyboard without Fn, pick another shortcut.
- **The shortcut does nothing after an update or a rebuild.** The Accessibility permission was
  lost. Follow steps 1, 3 and 4 of [Updating](#updating).
- **Dictation fails with the lid closed.** A MacBook's built-in microphone records only silence
  when the lid is closed (clamshell mode), so Listo uses another microphone, and says so when
  there is none. Connect a wired USB microphone.
- **Your voice sounds robotic.** Bluetooth headphones switched to their call profile. Leave *Keep
  Headphones in High Quality* on, or pick another microphone.
- **Listo says Claude Code needs you.** Claude Code is showing a question that only you can
  answer (usually its first-run setup). Press *Open Claude Code…*, answer it, and go back.
- **Something else.** `~/Library/Logs/Listo/listo.log` records what failed and describes what
  Claude Code's screen showed at that moment. It never contains a transcript. If Claude Code failed
  to start, it also quotes its startup screen, so read the log before you share it. If the log
  does not explain the problem, [open a bug report](../../issues/new/choose).

## Uninstall

1. Turn off *Open at Login*, then quit Listo from its menu.
2. While Listo is still in Applications, reset its permissions and remove what it keeps. Run this
   in Terminal (`tccutil` only knows apps that are installed):

   ```sh
   tccutil reset Microphone io.github.LucasACH.listo
   tccutil reset Accessibility io.github.LucasACH.listo
   defaults delete io.github.LucasACH.listo
   rm -rf ~/Library/Application\ Support/Listo ~/Library/Logs/Listo
   ```

3. Move Listo from Applications to the Trash. If you built it from source, you can also delete the
   `listo` folder you cloned.

Claude Code stays installed, and keeps a harmless entry for Listo's workspace folder in its own
settings.

## Compatibility

Listo follows Claude Code by reading its debug log and its screen. Neither is a public interface,
so a Claude Code update can change them and break dictation. Listo falls back to the screen when
the log changes, but it cannot foresee every change.

Last tested with:

| | Version |
| --- | --- |
| Claude Code | 2.1.335 (2.1.290 or later is required) |
| tmux | 3.6a, the copy bundled in Listo |
| macOS | 27.2 on Apple silicon, and the Intel build under Rosetta, by hand. 15 and 26, on both Apple silicon and Intel, in CI, which runs the tests, builds the disk image and starts the packaged app's engine. Listo is built for macOS 13 and expected to work there, but macOS 13 and 14 are untested because GitHub no longer hosts them, and so is a physical Intel Mac. CI cannot test the permissions, the paste or the real Claude Code |

If a Claude Code update breaks Listo, [open a bug report](../../issues/new/choose) with the output
of `claude --version` and the end of `~/Library/Logs/Listo/listo.log`.

## How it works

```
 you hold Fn ──▶ Listo (Swift, menu bar)
                   │  requests on stdin, JSON events on stdout
                   ▼
                 engine (the same program, run a second time)
                   │  tmux control mode, with the tmux inside the app
                   ▼
                 Claude Code, voice mode on, in a private workspace
                   │
                   ▼
 transcript ◀── read from Claude Code's prompt, then the prompt is cleared
```

Listo starts Claude Code once and keeps it running inside tmux, a standard open-source program
that runs terminal programs in the background. Because Claude Code is already running, a
dictation starts in a fraction of a second. When you hold the shortcut, Listo's engine holds
Claude Code's own voice key. It follows Claude Code's debug log and screen to know when recording
really starts and when the final transcript is assembled. Then it takes the draft out of the
prompt without ever submitting it. Nothing you dictate is sent to Claude as a message, and no
servers other than Anthropic's are involved.

## Development

[CONTRIBUTING.md](CONTRIBUTING.md) explains how to build, test and send a change. Building needs
Apple's Command Line Tools (`xcode-select --install`). The first build downloads the sources of
tmux, libevent and utf8proc, checks them against pinned checksums and caches them in
`.build/vendor`.

```sh
scripts/build.sh && open Listo.app
```

Every build is a new identity to macOS, so after each `scripts/build.sh` quit Listo, then remove and
re-add it in Accessibility, as in [Updating](#updating). `scripts/build.sh` quits the copy it replaces,
but not one installed elsewhere.

| Command | What it does |
| --- | --- |
| `scripts/test.sh` | Compiles everything and runs every test, without touching the built app. The engine tests use Python 3 |
| `scripts/build.sh` | Builds `Listo.app`: universal, tmux inside, signed ad hoc with the hardened runtime. `LISTO_APP` sets where, `LISTO_SIGN_IDENTITY` a Developer ID; the top of the script lists the rest |
| `scripts/release.sh` | Builds the disk image to hand out, in `.build/release`. Without a Developer ID it is signed ad hoc and named `Listo-<version>-unsigned.dmg`, which is what releases are for now; with one it is signed, notarized and stapled. The top of the script says what it needs |
| `scripts/verify-package.sh [dmg or folder]` | Checks the disk image `scripts/release.sh` made, as CI does, on the app copied out of it: signatures, both architectures and the macOS 13.0 target in both programs, the licence notices, and the app's executable run as the engine. An image named as a release must also be notarized, stapled and accepted by Gatekeeper; an ad-hoc one is reported as such. It writes nothing to the image and needs no permission |
| `scripts/selftest.sh` | Runs a separate copy of the real app against the real Claude Code with no hands: no shortcut, no paste, no permission prompt. Add `x86_64` to run the Intel half under Rosetta |
| `scripts/build-tmux.sh <file>` | Builds the tmux that ships inside the app |

## Contributing and security

- [CONTRIBUTING.md](CONTRIBUTING.md): building, testing, and what a good bug report includes.
- [SECURITY.md](SECURITY.md): how to report a vulnerability privately.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md): how we treat each other here.
- [CHANGELOG.md](CHANGELOG.md): what changed in each version.

## The name

*¡Listo!* is how Argentines close a conversation: done, sorted, ready. It is also the last thing
that happens each time you use the app: hold, speak, let go, *listo*. Say it LEE-stoh.

## Credits

All the speech recognition is Claude Code's voice mode, by [Anthropic](https://www.anthropic.com).
Listo only makes it reachable from any app. Listo is an independent project, not affiliated with or
endorsed by Anthropic. Claude and Claude Code are trademarks of Anthropic.

Listo carries a copy of [tmux](https://github.com/tmux/tmux), built with
[libevent](https://libevent.org) and [utf8proc](https://github.com/JuliaStrings/utf8proc). Their
licenses ship inside the app, in `Contents/Resources/Licenses`.

## License

Listo is released under the [MIT License](LICENSE).
