#!/usr/bin/env python3
# Emulate the Claude Code behavior the helper relies on (measured on 2.1.334):
# hold-to-talk starts after 5 Spaces, finishes 200 ms after the last one (TEST_RELEASE), logs its
# voice events, reads the external editor's file back into the prompt, cancels a
# recording on a lone Escape, and quits on Ctrl-C at an empty prompt. A new hold appends to
# the draft. TEST_SELF_STOP ends each hold after that many seconds, as Claude Code does on its own.
# It goes on reading keys while it transcribes, so a draft asked for too soon is handed over
# without the words still to come, and those land in the prompt afterwards.
# The helper tests run it as LISTO_CLAUDE; the TEST_* variables pick a scenario.
import json, os, select, signal, sys, tempfile, time, tty, subprocess
if sys.argv[1:] == ["--version"]:
    print(os.getenv("TEST_VERSION", "2.1.335") + " (Claude Code)")
    sys.exit(0)
if sys.argv[1:3] == ["auth", "status"] and os.getenv("TEST_AUTH_FORMAT") == "text":
    print("Logged in as ana@example.com")
    sys.exit(0)
if sys.argv[1:3] == ["auth", "status"]:
    signed_out = os.getenv("TEST_LOGGED_OUT") == "1"
    status = {"loggedIn": not signed_out,
              "authMethod": "none" if signed_out else os.getenv("TEST_AUTH_METHOD", "claude.ai")}
    # TEST_AUTH_EMAIL names the account, and TEST_AUTH_PLAN its subscription, as Claude Code does.
    if os.getenv("TEST_AUTH_EMAIL") and not signed_out:
        status["email"] = os.environ["TEST_AUTH_EMAIL"]
        status["subscriptionType"] = os.getenv("TEST_AUTH_PLAN") or None
    print(json.dumps(status))
    sys.exit(1 if signed_out else 0)
assert "--safe-mode" in sys.argv
assert '"autoSubmit":false' in sys.argv[sys.argv.index("--settings") + 1]
debug = sys.argv[sys.argv.index("--debug-file") + 1]
# A later Claude Code that words its log anew. TEST_NEW_WORDING=1 rewords every line, so nothing
# Listo looks for is in it; a list such as "final" or "start,stop" rewords only those events.
events = {"start": ["startRecording"], "stop": ["finishRecording", "cancelRecording"],
          "final": ["Final transcript"]}
wording = os.getenv("TEST_NEW_WORDING", "")
reworded = [] if wording == "1" else [marker for name in filter(None, wording.split(",")) for marker in events[name]]
def log(line):
    if wording == "1" or any(marker in line for marker in reworded):
        line = "[speech] something happened"
    with open(debug, "a") as file:
        file.write(f"2026-12-02T00:00:00.000Z [DEBUG] {line}\n")
# Nothing the app happens to have set may reach Claude Code and switch voice mode off.
assert not [name for name in os.environ if name.startswith("ANTHROPIC_")], "ANTHROPIC_* reached Claude Code"
assert os.environ.get("LC_CTYPE", os.environ.get("LANG", "")).endswith("UTF-8")
tty.setraw(0)
# A Claude Code that does not go when its terminal does: only a kill stops it.
stubborn = os.getenv("TEST_STUBBORN") == "1"
if stubborn:
    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
if os.getenv("TEST_ONBOARDING") == "1":
    # A new account's first launch: Claude Code asks before it shows a prompt.
    sys.stdout.write("\x1b[2J\x1b[H Select login method:\r\n ❯ 1. Claude account with subscription\r\n")
    sys.stdout.flush()
    time.sleep(60)
if os.getenv("TEST_UNKNOWN_SCREEN") == "1":
    sys.stdout.write("\x1b[2J\x1b[H A screen no version of Listo has seen.\r\n")
    sys.stdout.flush()
    time.sleep(60)
if os.getenv("TEST_TRUST") == "1":
    # The answer Listo must not take is the one selected.
    sys.stdout.write("\x1b[2J\x1b[H Is this a project you trust?\r\n ❯ 1. No, exit\r\n   2. Yes, I trust this folder\r\n")
    sys.stdout.flush()
    assert os.read(0, 64) == b"\x1b[B\r", "Listo must move to Yes, then confirm"
prompt = ""
notice = ""
# What each hold transcribes, in place of the usual two lines.
transcript = os.getenv("TEST_TRANSCRIPT", "")
# An example text that Listo has never seen, in a version of Claude Code that words it anew.
placeholder = os.getenv("TEST_PLACEHOLDER", 'Try "how do I log an error?"')
def draw(body=None, footer=""):
    shown = prompt if body is None else body
    sys.stdout.write("\x1b[2J\x1b[H" + " " * 40 + notice + "\r\n" + "─" * 30 + "\r\n❯ " +
                     (shown or placeholder) + "\r\n" + "─" * 30 + "\r\n" + footer)
    if not shown:
        # The real one leaves the cursor at the start of an empty prompt, before the example.
        sys.stdout.write("\x1b[3;3H")
    sys.stdout.flush()
draw()
spaces = 0
state = "idle"
last_space = 0
recordings = 0
self_stop = float(os.getenv("TEST_SELF_STOP", "0"))
# How long after the last Space a hold ends: 200 ms in Claude Code. The tests widen it on a machine
# so busy that the engine's Spaces, 50 ms apart, can arrive further apart than that.
release = float(os.getenv("TEST_RELEASE", "0.2"))
# How long a transcript takes to come back once the hold has ended.
transcribing = float(os.getenv("TEST_TRANSCRIBING", "0.05"))
# A later Claude Code that also words anew what its screen shows meanwhile.
indicator = "Working on your words" if os.getenv("TEST_NEW_SCREEN") == "1" else "Transcribing…"
while True:
    timeout = max(0, last_space + release - time.monotonic()) if state == "recording" else None
    if state == "recording" and self_stop:
        timeout = max(0, min(timeout, recording_since + self_stop - time.monotonic()))
    if state == "transcribing":
        timeout = max(0, transcribed_at - time.monotonic())
    if not select.select([0], [], [], timeout)[0]:
        if state == "recording":
            state = "transcribing"
            transcribed_at = time.monotonic() + transcribing
            log("[voice] finishRecording: stopping recording, transitioning to processing")
            draw("", indicator)
            continue
        state = "idle"
        if os.getenv("TEST_NO_SPEECH") == "1":
            log("[voice] Final transcript assembled (0 chars)")
            notice = "No speech detected."
        else:
            # The burst of 5, then at least one repeat: the release grace sends one even when the key
            # is let go the moment the engine started a hold again after Claude ended the last one.
            assert spaces >= 6, "the release grace period should send extra repeats"
            recordings += 1
            prompt = (prompt + " " if prompt else "") + (transcript or f"Prueba de voz {recordings}.\nSecond line.")
            log(f"[voice] Final transcript assembled ({len(prompt)} chars)")
        spaces = 0
        draw()
        continue
    try:
        chunk = os.read(0, 64)
    except OSError:
        if not stubborn:
            raise
        chunk = b""
    if stubborn and not chunk:
        # The terminal is gone.
        time.sleep(600)
    if chunk.strip(b" ") == b"":
        spaces += len(chunk)
        last_space = time.monotonic()
        if os.getenv("TEST_NEVER_LISTENS") == "1":
            # An account without voice mode: the key does nothing. TEST_DRAFT is words that are in
            # the prompt by now, as the dictated ones of an earlier hold would be.
            if os.getenv("TEST_DRAFT") and prompt != os.environ["TEST_DRAFT"]:
                prompt = os.environ["TEST_DRAFT"]
                draw()
            continue
        if state == "idle" and spaces >= 5:
            if os.getenv("TEST_MIC_DENIED") == "1":
                log("[voice] Recording failed — Microphone access is denied")
                notice = "Microphone access is denied."
                spaces = 0
                draw()
                continue
            if os.getenv("TEST_SIGNED_OUT_VOICE") == "1":
                log("[voice] Failed to connect to voice_stream (no OAuth token?)")
                notice = "voice mode needs a claude.ai account · /login to sign in"
                spaces = 0
                draw()
                continue
            # An error Claude Code shows above its prompt box, with nothing in the log for it.
            notice = os.getenv("TEST_SCREEN_ERROR", notice)
            state = "recording"
            recording_since = time.monotonic()
            log("[voice] handleKeyEvent: idle, starting recording session immediately")
            log("[voice] startRecording: buffering audio while WebSocket connects")
            # The words come into the box as they are heard, before the meter, on their own lines.
            draw(((prompt + " " if prompt else "") + transcript + " " if transcript else "") + "▆", "listening…")
    elif chunk == b"\x07":
        with tempfile.NamedTemporaryFile(mode="w+") as draft:
            draft.write(prompt)
            draft.flush()
            subprocess.run([os.environ["EDITOR"], draft.name], check=True)
            draft.seek(0)
            prompt = draft.read()
        draw()
    elif chunk == b"\x1b" and state == "recording":
        log("[voice] cancelRecording: discarding without submit")
        state = "idle"
        spaces = 0
        draw()
    elif chunk == b"\x15":
        prompt = prompt.rsplit("\n", 1)[0] if "\n" in prompt else ""
        draw()
    elif chunk == b"\x03":
        assert prompt, "Ctrl-C at an empty prompt quits Claude Code"
        prompt = ""
        draw()
    elif chunk == b"\r":
        raise AssertionError("the draft must never be submitted")
