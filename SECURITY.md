# Security policy

Listo watches the keyboard, pastes into other apps and starts programs on your behalf, so a flaw in
it can matter. Thank you for reporting one privately.

## Supported versions

Only the latest release gets fixes. Listo is at 0.1, and there are no older lines to patch.

| Version | Supported |
| --- | --- |
| 0.1.x | Yes |

## How to report

Use GitHub's private vulnerability reporting: open the repository's **Security** tab and choose
**Report a vulnerability**, or go straight to the [reporting form](../../security/advisories/new).
Only the maintainer sees the report.

Please do not open a public issue, pull request or discussion about it.

Include what you can of: the version, macOS version and Mac model; what an attacker needs (local
access, another app, a crafted file or environment variable); the steps to reproduce; and what
happens.

## What to expect

Listo is maintained by one person in their own time. You can expect:

- an acknowledgement within 7 days;
- an assessment, and a plan or a reason for declining, within 30 days;
- a fix in a new release, with a GitHub security advisory that credits you unless you prefer
  otherwise.

## Scope

These are the parts where a flaw would matter most:

- **The global keyboard tap.** Listo sees every key press, modifier change and mouse click in the
  session. It must pass them all on unchanged, except <kbd>Esc</kbd> during a dictation, and must
  never stall input, including when Accessibility is revoked while it runs.
- **Accessibility.** Listo writes directly to the confirmed text field and reads the character
  before the cursor. Writes to other fields or to password fields are in scope.
- **The clipboard.** Listo borrows the clipboard for a ⌘V paste where direct insertion is
  ignored, and copies transcripts when the field lost focus or *Copy Transcripts* is enabled.
  Unexpected clipboard writes or exposure are in scope.
- **Launching processes.** The engine reads the login shell's environment, finds `claude` on the
  PATH, and runs it, tmux and short commands. The setup buttons write a script to
  `~/Library/Application Support/Listo` and open it in Terminal. Anything that lets another user,
  a file or an inherited variable change what runs is in scope.
- **The tmux session.** Its socket, Claude Code's debug log and the draft live in a private folder
  under `/tmp`, and the engine removes folders that dead engines left behind. Access to that
  session by another user, or a cleanup that touches what it should not, is in scope.
- **Installing itself.** Listo can copy itself to Applications and clear the quarantine mark on
  that copy.
- **The build.** The bundled tmux is built from sources pinned by SHA-256 in
  `scripts/build-tmux.sh`.

Out of scope:

- Claude Code itself, and Anthropic's services. Report those to Anthropic.
- That releases are signed ad hoc and not notarized, so Gatekeeper warns on first open. The README
  says so; it is a known limitation, not a vulnerability.
- What any app with Accessibility access can do by design.
