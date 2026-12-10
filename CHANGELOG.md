# Changelog

All notable changes to Listo are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Listo uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). While the version starts with 0, any
release can change how Listo behaves.

## [Unreleased]

## [0.1.3] - 2026-12-10

### Changed

- Recording starts as soon as the shortcut is pressed. Listo used to ask the app in front for its
  text field first, which on a busy Mac could hold up the start by up to about a second; it now
  asks once the microphone is on its way.
- When a transcript is copied rather than pasted, the log in `~/Library/Logs/Listo` says why, such
  as focus moving to another element. It never records what was dictated.

## [0.1.2] - 2026-12-10

### Fixed

- Dictating into a search box with suggestions, such as YouTube's or Google's, pastes instead of
  only copying. Such boxes describe themselves as combo boxes, which Listo did not count as text
  fields. Listo now also pastes into any element that lets its selected text be replaced, whatever
  it calls itself.

## [0.1.1] - 2026-12-09

### Fixed

- Dictating into a web page in a Chromium browser (Slack in Dia or Chrome, for example) pastes
  again instead of only copying. Such browsers describe a page to Listo only once it asks, so the
  field was not found when the shortcut was pressed. Listo now asks, and looks again when the
  shortcut is released.
- Listo no longer grows by about 1 GB for every hour of dictation: the app and its engine now free
  what each event used.

## [0.1.0] - 2026-12-04

The first public release.

### Added

- Hold-to-talk dictation in any app: hold <kbd>Fn</kbd> (or another shortcut), speak, and let go,
  and the transcript appears at the cursor. Press the shortcut twice to dictate hands-free, and
  <kbd>Esc</kbd> to discard.
- Transcription through Claude Code's voice mode, kept warm in a private background session, so a
  dictation starts in a fraction of a second. The draft is taken out of the prompt without being
  submitted. Holds longer than Claude Code's own limit keep going into the same transcript.
- When Listo cannot tell that Claude Code finished transcribing, it says the transcript may be
  incomplete instead of reporting success, and starts a new session so late words cannot land in
  the next dictation.
- A listening capsule that shows when the microphone is really live, with its own shape and sound
  for starting, listening, processing, no speech, and failure.
- Text goes only into the field you dictated from: written directly through Accessibility, or, where
  the app ignores that (browsers, Electron apps), pasted with ⌘V on a borrowed clipboard that is
  given back as soon as the app reads it. If the field lost focus, the transcript is copied for you
  to paste. A space goes before a transcript that follows other text, and nothing is ever written
  to a password field. *Copy Transcripts* keeps every transcript on the clipboard as well.
- A *Microphone* menu, and *Keep Headphones in High Quality*, which keeps Bluetooth headphones out
  of their call profile. With the lid closed, Listo never records from the built-in microphone: it
  uses a wired microphone, then any other, then Bluetooth headphones, and says so when there is
  none. When dictation uses another microphone than the one picked, the menu names it and says why.
- *Change Shortcut…* for any modifier key or combination, *Play Sounds*, and *Open at Login*, which
  opens Login Items in System Settings when macOS wants approval first.
- The menu shows the Claude.ai account dictation runs on, with its plan.
- A setup window that names each missing piece (Microphone, Accessibility, Claude Code missing,
  outdated or signed out, a first-run question) with the button that fixes it.
- Listo offers to move itself to Applications when opened from a disk image or Downloads.
- A log in `~/Library/Logs/Listo` that records failures and never a transcript or an email address.
- A universal app for Apple silicon and Intel, for macOS 13 and later, that carries its own tmux,
  built from pinned sources with the licence notices of every file compiled in, and needs neither
  Python nor developer tools.
- `scripts/test.sh` and `scripts/selftest.sh` for testing, `scripts/release.sh` for the disk image
  and `scripts/verify-package.sh` to check it, with a test workflow for pull requests and a release
  workflow for the signed and notarized path.
- The MIT license, contributing guide, security policy, code of conduct and issue forms.

[Unreleased]: https://github.com/LucasACH/listo/compare/v0.1.3...HEAD
[0.1.3]: https://github.com/LucasACH/listo/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/LucasACH/listo/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/LucasACH/listo/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/LucasACH/listo/releases/tag/v0.1.0
