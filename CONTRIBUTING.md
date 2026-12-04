# Contributing to Listo

Thanks for helping. Listo is small and run by one person, so a short issue before a large change
saves both of us time. Bug fixes, clearer wording and tests are welcome without asking first.

By taking part you agree to the [Code of Conduct](CODE_OF_CONDUCT.md). Security problems go
through [SECURITY.md](SECURITY.md), never a public issue.

## What you need

- A Mac with macOS 13 or later.
- Apple's Command Line Tools (`xcode-select --install`). There is no Xcode project and no package
  manager: `swiftc` builds everything. The Command Line Tools also provide `/usr/bin/python3`,
  which the build and the engine tests use (see below).
- A network connection the first time. The build fetches the sources of tmux, libevent and
  utf8proc, checks them against pinned checksums and caches them in `.build/vendor`.
- Claude Code, signed in with a Claude.ai account, only to try a change in the real app. The tests
  do not need it.

## Build and test

```sh
scripts/test.sh
```

`scripts/test.sh` compiles the app, runs every unit test, then runs the engine end to end. It
writes nothing to `Listo.app`, so the copy you use keeps its Accessibility grant. Run it before
every pull request. The first run takes a few minutes while tmux builds.

```sh
scripts/build.sh && open Listo.app
```

`scripts/build.sh` builds `Listo.app` here, signed ad hoc. Every build is a new identity to macOS, which
invalidates the Accessibility grant. After a build, quit Listo, then in System Settings › Privacy &
Security › Accessibility remove it with the minus button and add it again. Quit it first: a running
copy keeps its keyboard tap while its grant is removed, and that can freeze all input. `scripts/build.sh`
quits the copy it is about to replace for the same reason, but not one installed elsewhere.

`scripts/selftest.sh` runs a separate copy of the real app against the real Claude Code, with no
shortcut, no paste and no permission prompt. It uses its own bundle identifier, so your installed
Listo is not disturbed. The README's [Development](README.md#development) section lists every
script.

The README also explains [how Listo works](README.md#how-it-works).

## How Listo is tested

- **Pure logic** lives in plain Swift types with no AppKit state: the push-to-talk gesture, the
  menu model, the setup window's contents, spacing, the environment and version checks, and the
  reading of Claude Code's screen and log. Each has a test in `tests/swift/`. A test is compiled
  with only the sources it exercises, listed on its `unit` line in `scripts/test.sh`; add a line there for
  a new test.
- **The engine** is tested end to end in `tests/engine/test_engine.py`: the compiled app run with
  `--engine`, the bundled tmux, and `tests/engine/fake_claude.py`, a stand-in that behaves like
  Claude Code's voice mode. On a slow or busy machine, `LISTO_TEST_SLACK=3` widens the stand-in's
  200 ms window and the tests' time limits threefold, as CI does.
- **Python** is used in the build as well as in the engine tests, always as macOS's own
  `/usr/bin/python3` and only the standard library: `scripts/build.sh` makes the sound cues with
  it, `scripts/build-tmux.sh` collects the tmux licence notices with `scripts/license-notices.py`,
  and `scripts/verify-package.sh` drives its engine check with it. The app itself has no Python.
- **The real app** is checked by hand, and with `scripts/selftest.sh` against the real Claude Code.
- **The package** is checked by CI on every pull request: `scripts/test.sh` and a run of
  `scripts/release.sh` (unsigned) followed by `scripts/verify-package.sh`, on GitHub's macOS 15 and
  26 runners, Apple silicon and Intel. GitHub no longer hosts macOS 13 or 14, so those are not
  tested. CI cannot grant Accessibility or the microphone and has no Claude Code, so the shipped
  app's permissions, paste and real dictation are still checked by hand. After a change to
  `build.sh` or `release.sh`, run `scripts/release.sh && scripts/verify-package.sh` yourself.
  `verify-package.sh` checks the app copied out of the disk image, never the one next to it, and
  says when a package is only ad hoc.
- **The signed release** is checked by `.github/workflows/release.yml`, which runs only on a pushed
  version tag (`v` and the contents of `VERSION`) or by hand from the Actions tab, never on a pull
  request. It imports the Developer ID certificate into a temporary keychain, runs
  `scripts/release.sh` signed and notarized, and runs `scripts/verify-package.sh` on the image it
  made, which then has to be notarized, stapled and accepted by Gatekeeper. It needs these
  repository secrets, which only the owner can set:

  | Secret | What it holds |
  | --- | --- |
  | `LISTO_CERTIFICATE_P12` | The "Developer ID Application" certificate with its private key, exported as a `.p12` file and base64-encoded |
  | `LISTO_CERTIFICATE_PASSWORD` | The password the `.p12` file was exported with |
  | `LISTO_SIGN_IDENTITY` | The certificate's name, `Developer ID Application: Name (TEAMID)` |
  | `LISTO_NOTARY_APPLE_ID` | The Apple ID of the developer account |
  | `LISTO_NOTARY_TEAM_ID` | Its team ID |
  | `LISTO_NOTARY_PASSWORD` | An app-specific password for that Apple ID |

  Without them, a tag push counts as an unsigned release: the workflow says so and skips signing,
  and the release gets the image `scripts/release.sh` makes without secrets. Run by hand, it fails
  and names what is missing. It keeps a signed image as a workflow artifact; publishing a release
  stays a step a person takes.

Listo follows Claude Code through its debug log and its screen, which are not a public interface.
If you change how Listo reads them (the patterns in `app/Engine/Voice.swift`, the timings in
`app/Engine/Session.swift`, the keys it sends), change `fake_claude.py` to match, and say in the
pull request which Claude Code version you measured against. A fix for a Claude Code update should
come with a fake that reproduces the new behaviour, so the test fails without the fix.

## Commits and pull requests

- Write the subject as a plain imperative sentence that says what the change does, with no prefix
  and no closing period: `Restore the clipboard as soon as the target app reads the transcript`.
- Use the body, wrapped at about 100 columns, for why. Keep one change per commit.
- Match the code around you: names that read as words, and comments that say why rather than what.
- Fill in the pull request template. Say whether you tried the change in the real app, and on what
  (macOS version, Apple silicon or Intel, which microphone).

## Reporting a bug

Use the bug report form in [Issues](../../issues/new/choose). A good report includes:

- what you did, what you expected, and what happened instead;
- your macOS version, your Mac model, and whether the lid was closed;
- `claude --version`, and the Listo version from Finder's Get Info;
- the microphone: built-in, wired, or Bluetooth;
- the lines from `~/Library/Logs/Listo/listo.log` around the failure. The log never holds a
  transcript, and it describes Claude Code's screen without quoting it, except its startup screen
  when Claude Code fails to start. Read it before you paste it.

## License

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).
