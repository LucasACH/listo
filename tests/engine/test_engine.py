import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

HERE = Path(__file__).parent
FAKE_CLAUDE = HERE / "fake_claude.py"
# The app's own executable, which test.sh has just compiled, run as the engine.
ENGINE = os.environ["LISTO_ENGINE"]
# How much slower than a Mac on a desk this one may be. A shared CI runner can leave the engine's
# Spaces, sent 50 ms apart, more than Claude Code's 200 ms apart, and its holds would end early.
# The stand-in's window and the time limits below grow by this factor; at 1 they are Claude Code's.
SLACK = float(os.environ.get("LISTO_TEST_SLACK", "1"))
RELEASE = 0.2 * SLACK


class DictationTest(unittest.TestCase):
    def launch(self, **env):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        process = subprocess.Popen(
            [ENGINE, "--engine"], text=True,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            # No login shell: the tests must not depend on this Mac's profile.
            env={**os.environ, "LISTO_CLAUDE": str(FAKE_CLAUDE), "LISTO_LOGIN_ENV": "0",
                 "LISTO_WORKSPACE": tmp.name, "TEST_RELEASE": str(RELEASE), **env},
        )
        def cleanup():
            process.stdin.close()
            try:
                process.wait(5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            finally:
                process.stdout.close()

        self.addCleanup(cleanup)
        return process

    def empty(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        return tmp.name

    def send(self, process, command):
        process.stdin.write(command + "\n")
        process.stdin.flush()

    def receive(self, process, include_level=False, include_starting=False):
        while True:
            event = json.loads(process.stdout.readline())
            if event["state"] == "starting" and not include_starting:
                continue
            if include_level or event["state"] != "level":
                return event

    def test_reuses_one_session_for_two_drafts(self):
        process = self.launch()
        self.assertEqual(self.receive(process), {"state": "ready"})
        for number in (1, 2):
            started = time.monotonic()
            self.send(process, "start")
            self.assertEqual(self.receive(process), {"state": "recording"})
            # The cue fires once audio is buffered, not after the stream connects.
            self.assertLess(time.monotonic() - started, 0.3 * SLACK)
            meter = self.receive(process, include_level=True)
            self.assertEqual(meter["state"], "level")
            self.assertAlmostEqual(meter["level"], 5 / 7)
            stopped = time.monotonic()
            self.send(process, "stop")
            self.assertEqual(self.receive(process), {"state": "finishing"})
            self.assertEqual(self.receive(process),
                             {"state": "done", "text": f"Prueba de voz {number}.\nSecond line."})
            # Grace 0.05 s + Claude's 0.2 s release + 0.05 s transcription, then no idle waits.
            self.assertLess(time.monotonic() - stopped, 0.55 * SLACK)
        process.stdin.close()
        self.assertEqual(process.wait(5), 0)

    def test_cancel_keeps_the_warm_session(self):
        process = self.launch()
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        self.assertEqual(self.receive(process), {"state": "recording"})
        self.send(process, "cancel")
        self.assertEqual(self.receive(process), {"state": "cancelled"})
        self.send(process, "start")
        self.assertEqual(self.receive(process), {"state": "recording"})
        self.send(process, "stop")
        self.assertEqual(self.receive(process), {"state": "finishing"})
        self.assertEqual(self.receive(process)["state"], "done")

    def test_start_cancel_does_not_export_a_draft(self):
        process = self.launch()
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start\ncancel")
        self.assertEqual(self.receive(process), {"state": "cancelled"})

    def test_reports_signed_out(self):
        process = self.launch(TEST_LOGGED_OUT="1")
        event = self.receive(process)
        self.assertEqual(event["state"], "error")
        self.assertEqual(event["problem"], "needsSignIn")

    def test_reports_an_api_key_sign_in(self):
        process = self.launch(TEST_AUTH_METHOD="api_key")
        event = self.receive(process)
        self.assertEqual(event["problem"], "needsSignIn")
        self.assertIn("API key", event["text"])

    def test_reports_a_sign_in_that_ended_while_running(self):
        process = self.launch(TEST_SIGNED_OUT_VOICE="1")
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        event = self.receive(process)
        self.assertEqual((event["state"], event["problem"]), ("error", "needsSignIn"))
        # Said once, and the engine ends so that the next one checks the sign-in afresh.
        self.assertEqual(process.stdout.readline(), "")
        self.assertEqual(process.wait(5), 1)

    def test_reports_an_old_claude_code(self):
        process = self.launch(TEST_VERSION="2.1.200")
        event = self.receive(process)
        self.assertEqual(event["problem"], "needsUpdate")
        self.assertIn("2.1.200", event["text"])

    def test_reports_a_missing_claude_code(self):
        process = self.launch(LISTO_CLAUDE="", HOME=self.empty(), PATH="/usr/bin:/bin")
        event = self.receive(process)
        self.assertEqual(event["problem"], "needsClaude")

    def test_reports_a_claude_code_that_does_not_start(self):
        broken = Path(self.empty()) / "claude"
        broken.write_text("#!/bin/sh\necho 'env: node: No such file or directory' >&2\nexit 127\n")
        broken.chmod(0o755)
        process = self.launch(LISTO_CLAUDE=str(broken))
        event = self.receive(process)
        self.assertEqual(event["problem"], "needsClaude")
        self.assertIn("Node.js", event["text"])

    def test_reports_first_run_questions_without_the_long_wait(self):
        started = time.monotonic()
        process = self.launch(TEST_ONBOARDING="1")
        event = self.receive(process)
        self.assertEqual(event["problem"], "needsAttention")
        self.assertLess(time.monotonic() - started, 6)
        self.assertEqual(process.wait(5), 1)

    def test_reports_a_screen_it_does_not_know(self):
        started = time.monotonic()
        process = self.launch(TEST_UNKNOWN_SCREEN="1")
        event = self.receive(process)
        self.assertEqual(event["problem"], "needsAttention")
        self.assertIn("did not show its prompt", event["text"])
        # Well before the 30 s a slow start is allowed.
        self.assertLess(time.monotonic() - started, 15)

    def test_reports_a_voice_mode_that_never_listens(self):
        process = self.launch(TEST_NEVER_LISTENS="1")
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        event = self.receive(process)
        self.assertEqual((event["state"], event["problem"]), ("error", "failed"))
        self.assertIn("may not be available for your Claude account", event["text"])
        # The session is still good for another try.
        self.assertIsNone(process.poll())

    def log_text(self):
        return (Path(os.environ["LISTO_LOG_DIR"]) / "listo.log").read_text()

    def test_the_log_never_holds_a_draft_that_is_on_screen_at_a_timeout(self):
        draft = "buy oat milk and call Marta about the xylophone invoice"
        process = self.launch(TEST_NEVER_LISTENS="1", TEST_DRAFT=draft)
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        event = self.receive(process)
        self.assertIn("did not start listening", event["text"])
        log = self.log_text()
        # What Listo saw is said as facts, with the version and the timing, and none of its words.
        self.assertIn("Claude Code did not start listening after 10.", log)
        self.assertIn("Claude Code 2.1.335; ", log)
        self.assertIn(f"prompt box with {len(draft)} chars on 1 lines", log)
        for word in ("oat milk", "Marta", "xylophone", draft):
            self.assertNotIn(word, log)

    def failure(self, process):
        """The event a capture ends in, past the cue that it started."""
        while (event := self.receive(process))["state"] == "recording":
            pass
        return event

    # Outside a prompt box Listo can find, a line that reads like an error may still be dictated
    # words on a screen drawn in a way Listo does not know, so it is said, never quoted.
    def test_an_error_line_on_screen_is_neither_logged_nor_shown(self):
        line = "I couldn't find my microphone near the zeppelin"
        process = self.launch(TEST_SCREEN_ERROR=line)
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        event = self.failure(process)
        self.assertEqual((event["state"], event["problem"]), ("error", "failed"))
        self.assertIn("does not recognise", event["text"])
        log = self.log_text()
        self.assertIn(f"Voice error on screen: unrecognised, {len(line)} chars", log)
        for word in ("zeppelin", "microphone near", line):
            self.assertNotIn(word, log)
            self.assertNotIn(word, event["text"])

    def test_a_known_error_is_logged_by_name_not_by_its_line(self):
        line = "the voice connection failed at Marta's zeppelin"
        process = self.launch(TEST_SCREEN_ERROR=line)
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        event = self.failure(process)
        self.assertIn("internet connection", event["text"])
        log = self.log_text()
        self.assertIn("Capture failed: voice connection failed", log)
        self.assertNotIn("zeppelin", log)
        self.assertNotIn("zeppelin", event["text"])

    def test_a_dictation_that_reads_like_an_error_is_delivered_intact(self):
        # Wrapped as a long draft is: the wording on a continuation line, and split across a break.
        words = ("Tell them the voice\nconnection failed again, and no audio detected in the recording.\n"
                 "I couldn't find my microphone near the zeppelin either.")
        process = self.launch(TEST_TRANSCRIPT=words)
        self.assertEqual(self.receive(process), {"state": "ready"})
        for _ in range(2):
            self.send(process, "start")
            self.assertEqual(self.receive(process), {"state": "recording"})
            # Long enough for the words to be on screen while Listo watches it for errors.
            time.sleep(0.5)
            self.send(process, "stop")
            self.assertEqual(self.receive(process), {"state": "finishing"})
            self.assertEqual(self.receive(process), {"state": "done", "text": words})
        # The log is shared by every test; this engine's lines carry its pid.
        mine = [line for line in self.log_text().splitlines() if f"[{process.pid}]" in line]
        self.assertFalse([line for line in mine if "Voice error on screen" in line], mine)
        self.assertNotIn("zeppelin", self.log_text())

    def test_a_real_error_beside_such_a_dictation_still_fails_the_capture(self):
        process = self.launch(TEST_TRANSCRIPT="no audio detected in the recording",
                              TEST_SCREEN_ERROR="Voice connection failed. Check your network")
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        event = self.failure(process)
        self.assertEqual((event["state"], event["problem"]), ("error", "failed"))
        # Explained by the error above the box, not by the words in it.
        self.assertIn("internet connection", event["text"])
        self.assertNotIn("lid is closed", event["text"])
        self.assertIn("Voice error on screen: voice connection failed, 43 chars", self.log_text())
        self.assertIsNone(process.poll())

    def test_the_startup_screen_is_still_logged_when_claude_code_never_shows_a_prompt(self):
        process = self.launch(TEST_UNKNOWN_SCREEN="1")
        self.receive(process)
        log = self.log_text()
        self.assertIn("Claude Code showed no empty prompt after", log)
        self.assertIn("no prompt box", log)
        # Nothing has been dictated into a session that is still starting, so its screen is kept.
        self.assertIn("A screen no version of Listo has seen.", log)

    def test_trusts_its_own_workspace_when_no_is_selected(self):
        process = self.launch(TEST_TRUST="1")
        self.assertEqual(self.receive(process), {"state": "ready"})

    def test_finds_the_prompt_behind_an_unknown_example_text(self):
        process = self.launch(TEST_PLACEHOLDER="Ask Claude anything, or press ? for help")
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        self.assertEqual(self.receive(process), {"state": "recording"})
        self.send(process, "stop")
        self.assertEqual(self.receive(process), {"state": "finishing"})
        self.assertEqual(self.receive(process)["state"], "done")
        # And again: the prompt was found empty after the first draft.
        self.send(process, "start")
        self.assertEqual(self.receive(process), {"state": "recording"})

    def test_says_when_claude_code_is_being_started(self):
        process = self.launch()
        self.assertEqual(self.receive(process, include_starting=True), {"state": "starting"})
        self.assertEqual(self.receive(process, include_starting=True), {"state": "ready"})

    def test_still_dictates_when_the_log_is_worded_anew(self):
        # The transcript takes long enough for the screen to be seen saying so: that is what
        # confirms it, where the log does not.
        process = self.launch(TEST_NEW_WORDING="1", TEST_TRANSCRIBING="0.3")
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        # Found on the screen instead, a moment later.
        self.assertEqual(self.receive(process), {"state": "recording"})
        self.send(process, "stop")
        self.assertEqual(self.receive(process), {"state": "finishing"})
        self.assertEqual(self.receive(process), {"state": "done", "text": "Prueba de voz 1.\nSecond line."})

    def dictates_when_worded_anew(self, events):
        process = self.launch(TEST_NEW_WORDING=events, TEST_TRANSCRIBING="0.3")
        self.assertEqual(self.receive(process), {"state": "ready"})
        for number in (1, 2):
            self.send(process, "start")
            self.assertEqual(self.receive(process), {"state": "recording"})
            stopped = time.monotonic()
            self.send(process, "stop")
            self.assertEqual(self.receive(process), {"state": "finishing"})
            # The second draft holds none of the first: the session was left clean.
            self.assertEqual(self.receive(process),
                             {"state": "done", "text": f"Prueba de voz {number}.\nSecond line."})
            # From the screen, not the last resort at the 12 s finalize timeout.
            self.assertLess(time.monotonic() - stopped, 5)

    def test_still_dictates_when_only_the_final_event_is_worded_anew(self):
        self.dictates_when_worded_anew("final")

    def test_still_dictates_when_only_the_stop_event_is_worded_anew(self):
        self.dictates_when_worded_anew("stop")

    def test_still_dictates_when_only_the_start_event_is_worded_anew(self):
        self.dictates_when_worded_anew("start")

    def test_long_hold_continues_when_only_the_final_event_is_worded_anew(self):
        process = self.launch(TEST_SELF_STOP="0.5", TEST_NEW_WORDING="final")
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        self.assertEqual(self.receive(process), {"state": "recording"})
        # Long enough for a second hold even if the screen never showed Claude transcribing.
        time.sleep(4.5)
        self.send(process, "stop")
        self.assertEqual(self.receive(process), {"state": "finishing"})
        event = self.receive(process)
        self.assertEqual(event["state"], "done")
        self.assertTrue(event["text"].startswith(
            "Prueba de voz 1.\nSecond line. Prueba de voz 2.\nSecond line."), event["text"])

    def dictate(self, process):
        """One capture, from the request to the event it ends in."""
        self.send(process, "start")
        self.assertEqual(self.receive(process), {"state": "recording"})
        self.send(process, "stop")
        self.assertEqual(self.receive(process), {"state": "finishing"})
        return self.receive(process)

    def assert_replaced(self, process):
        """The session is given up for a new one before anything else is said."""
        self.assertEqual(self.receive(process, include_starting=True), {"state": "starting"})
        self.assertEqual(self.receive(process, include_starting=True), {"state": "ready"})

    # A later Claude Code that words both its log and its screen anew: nothing Listo knows says
    # the transcript is finished, so it can only wait and take it as finished.
    def test_a_transcript_nothing_confirmed_is_delivered_with_a_warning(self):
        process = self.launch(TEST_NEW_WORDING="1", TEST_NEW_SCREEN="1")
        self.assertEqual(self.receive(process), {"state": "ready"})
        event = self.dictate(process)
        # The words that came are not withheld, and the user is told they may not be all.
        self.assertEqual((event["state"], event["text"]), ("done", "Prueba de voz 1.\nSecond line."))
        self.assertIn("may be incomplete", event["warning"])
        # That session is not trusted with another capture.
        self.assert_replaced(process)
        mine = [line for line in self.log_text().splitlines() if f"[{process.pid}]" in line]
        self.assertTrue([line for line in mine if "gave no sign of finishing its transcript" in line], mine)
        self.assertNotIn("Prueba", "".join(mine))

    def test_a_late_transcript_is_reported_and_kept_out_of_the_next_capture(self):
        # The transcript comes 2 s after the hold, long after Listo stopped waiting for a sign.
        process = self.launch(TEST_NEW_WORDING="1", TEST_NEW_SCREEN="1", TEST_TRANSCRIBING="2")
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        self.assertEqual(self.receive(process), {"state": "recording"})
        stopped = time.monotonic()
        self.send(process, "stop")
        self.assertEqual(self.receive(process), {"state": "finishing"})
        event = self.receive(process)
        self.assertLess(time.monotonic() - stopped, 1.5)
        # Nothing had come yet, and that is said: not passed off as silence.
        self.assertEqual((event["state"], event["text"]), ("done", ""))
        self.assertIn("may be incomplete", event["warning"])
        # The next capture is asked for at once and waits for a new session, so the words that
        # land late in the old one are not in it.
        self.send(process, "start")
        self.assert_replaced(process)
        self.assertEqual(self.receive(process), {"state": "recording"})
        self.send(process, "stop")
        self.assertEqual(self.receive(process), {"state": "finishing"})
        event = self.receive(process)
        self.assertEqual((event["state"], event["text"]), ("done", ""))
        self.assertIn("warning", event)

    def test_a_transcript_given_up_on_is_delivered_with_a_warning(self):
        # The screen says Claude is still transcribing when Listo stops waiting, at 12 s.
        process = self.launch(TEST_NEW_WORDING="final", TEST_TRANSCRIBING="14")
        self.assertEqual(self.receive(process), {"state": "ready"})
        event = self.dictate(process)
        self.assertEqual((event["state"], event["text"]), ("done", ""))
        self.assertIn("may be incomplete", event["warning"])
        self.assert_replaced(process)

    def test_a_transcript_the_screen_confirmed_carries_no_warning(self):
        # Slow, and not in the log, but seen on screen from start to end.
        process = self.launch(TEST_NEW_WORDING="1", TEST_TRANSCRIBING="2")
        self.assertEqual(self.receive(process), {"state": "ready"})
        for number in (1, 2):
            # The same session serves the second capture: its number goes on counting.
            self.assertEqual(self.dictate(process),
                             {"state": "done", "text": f"Prueba de voz {number}.\nSecond line."})

    def test_ignores_what_would_turn_voice_off(self):
        # The stand-in refuses to start if any of these reaches it.
        process = self.launch(ANTHROPIC_API_KEY="sk-test", ANTHROPIC_BASE_URL="http://localhost:1",
                              CLAUDE_CODE_USE_BEDROCK="1", LANG="C", LC_ALL="C")
        self.assertEqual(self.receive(process), {"state": "ready"})

    def sessions(self):
        return sorted(Path(os.environ["LISTO_TMP"]).glob("listo-*"))

    def test_leaves_nothing_behind_when_told_to_stop(self):
        process = self.launch()
        self.assertEqual(self.receive(process), {"state": "ready"})
        mine = [d for d in self.sessions() if (d / "pid").read_text() == str(process.pid)]
        self.assertEqual(len(mine), 1)
        socket = mine[0] / "socket"
        self.assertTrue(socket.exists())
        process.terminate()
        self.assertEqual(process.wait(5), 0)
        self.assertFalse(mine[0].exists())
        listing = subprocess.run([os.environ["LISTO_TMUX"], "-S", str(socket), "list-sessions"],
                                 capture_output=True)
        self.assertNotEqual(listing.returncode, 0)

    def tmux(self, session, *command):
        return subprocess.run([os.environ["LISTO_TMUX"], "-S", str(session / "socket"), *command],
                              capture_output=True, text=True)

    def running(self, pid):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        return True

    def test_a_killed_engine_s_session_is_gone_before_the_next_one_starts(self):
        # A Claude Code that outlives its terminal, so stopping the tmux server is not enough.
        process = self.launch(TEST_STUBBORN="1")
        self.assertEqual(self.receive(process), {"state": "ready"})
        left = [d for d in self.sessions() if (d / "pid").read_text() == str(process.pid)][0]
        server, claude = map(int, self.tmux(left, "display-message", "-p", "#{pid} #{pane_pid}").stdout.split())
        for pid in (server, claude):
            self.addCleanup(lambda pid=pid: self.running(pid) and os.kill(pid, signal.SIGKILL))
        process.kill()
        process.wait()
        self.assertTrue(self.running(server) and self.running(claude))
        process = self.launch()
        # Before the new engine starts a session of its own, nothing of the old one is left: not
        # its tmux server, not its Claude Code, not its folder and socket.
        self.assertEqual(self.receive(process, include_starting=True), {"state": "starting"})
        self.assertFalse(self.running(server))
        self.assertFalse(self.running(claude))
        self.assertFalse(left.exists())
        self.assertNotEqual(self.tmux(left, "list-sessions").returncode, 0)
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.assertEqual(len([d for d in self.sessions() if (d / "socket").exists()]), 1)

    def test_a_stubborn_claude_code_does_not_outlive_an_engine_told_to_stop(self):
        process = self.launch(TEST_STUBBORN="1")
        self.assertEqual(self.receive(process), {"state": "ready"})
        mine = [d for d in self.sessions() if (d / "pid").read_text() == str(process.pid)][0]
        server, claude = map(int, self.tmux(mine, "display-message", "-p", "#{pid} #{pane_pid}").stdout.split())
        for pid in (server, claude):
            self.addCleanup(lambda pid=pid: self.running(pid) and os.kill(pid, signal.SIGKILL))
        process.terminate()
        # Inside the time the engine allows itself, which the app outwaits before it uses force.
        self.assertEqual(process.wait(10), 0)
        self.assertFalse(self.running(server))
        self.assertFalse(self.running(claude))
        self.assertFalse(mine.exists())

    def test_unresolved_cleanup_keeps_a_legacy_session_and_blocks_its_replacement(self):
        process = self.launch(TEST_STUBBORN="1")
        self.assertEqual(self.receive(process), {"state": "ready"})
        left = next(d for d in self.sessions() if (d / "pid").read_text() == str(process.pid))
        server, claude = map(int, self.tmux(left, "display-message", "-p", "#{pid} #{pane_pid}").stdout.split())
        for pid in (server, claude):
            self.addCleanup(lambda pid=pid: self.running(pid) and os.kill(pid, signal.SIGKILL))
        # Old versions recorded the engine PID but had to ask tmux for its processes.
        (left / "processes.json").unlink(missing_ok=True)
        process.kill()
        process.wait()

        blocked = self.launch(LISTO_TMUX="/nonexistent/listo-tmux")
        event = self.receive(blocked, include_starting=True)
        self.assertEqual(event["state"], "error")
        self.assertIn("previous background session", event["text"])
        self.assertNotEqual(blocked.wait(15), 0)
        self.assertTrue((left / "socket").exists())
        self.assertEqual((left / "pid").read_text(), str(process.pid))
        self.assertTrue(self.running(server) and self.running(claude))

        retry = self.launch()
        self.assertEqual(self.receive(retry, include_starting=True), {"state": "starting"})
        self.assertFalse(left.exists())
        self.assertFalse(self.running(server))
        self.assertFalse(self.running(claude))
        self.assertEqual(self.receive(retry), {"state": "ready"})

    def test_recovery_stops_the_recorded_processes_after_losing_the_socket(self):
        process = self.launch(TEST_STUBBORN="1")
        self.assertEqual(self.receive(process), {"state": "ready"})
        left = next(d for d in self.sessions() if (d / "pid").read_text() == str(process.pid))
        server, claude = map(int, self.tmux(left, "display-message", "-p", "#{pid} #{pane_pid}").stdout.split())
        for pid in (server, claude):
            self.addCleanup(lambda pid=pid: self.running(pid) and os.kill(pid, signal.SIGKILL))
        process.kill()
        process.wait()
        (left / "socket").unlink()
        self.assertTrue(self.running(server) and self.running(claude))

        retry = self.launch()
        self.assertEqual(self.receive(retry), {"state": "ready"})
        self.assertFalse(left.exists())
        self.assertFalse(self.running(server))
        self.assertFalse(self.running(claude))

    def test_clears_up_after_an_engine_that_was_killed(self):
        process = self.launch()
        self.assertEqual(self.receive(process), {"state": "ready"})
        left = [d for d in self.sessions() if (d / "pid").read_text() == str(process.pid)][0]
        process.kill()
        process.wait()
        self.assertTrue(left.exists())
        # A folder that is not a dead engine's stays.
        other = Path(os.environ["LISTO_TMP"]) / "listo-keep"
        other.mkdir(exist_ok=True)
        (other / "pid").write_text(str(os.getpid()))
        self.addCleanup(lambda: (other / "pid").unlink() or other.rmdir())
        process = self.launch()
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.assertFalse(left.exists())
        self.assertTrue(other.exists())

    def test_reports_the_signed_in_account(self):
        process = self.launch(TEST_AUTH_EMAIL="ana@example.com", TEST_AUTH_PLAN="max")
        self.assertEqual(self.receive(process),
                         {"state": "ready", "email": "ana@example.com", "plan": "max"})

    def test_reports_an_account_without_a_plan(self):
        process = self.launch(TEST_AUTH_EMAIL="ana@example.com")
        self.assertEqual(self.receive(process), {"state": "ready", "email": "ana@example.com"})

    def test_reports_unreadable_sign_in_status(self):
        process = self.launch(TEST_AUTH_FORMAT="text")
        # An answer Listo cannot read is not a reason to stop, and not a sign-in either: the
        # engine says that it does not know.
        self.assertEqual(self.receive(process), {"state": "ready", "signIn": "unknown"})
        # It is logged for a bug report, but without the email address in it.
        log = Path(os.environ["LISTO_LOG_DIR"]) / "listo.log"
        self.assertIn("Unreadable claude auth status: Logged in as <email>", log.read_text())
        self.assertNotIn("ana@example.com", log.read_text())

    def test_reports_microphone_denial_and_stays_warm(self):
        process = self.launch(TEST_MIC_DENIED="1")
        self.assertEqual(self.receive(process), {"state": "ready"})
        for _ in range(2):
            self.send(process, "start")
            event = self.receive(process)
            self.assertEqual(event["state"], "error")
            # In Listo's words, not the ones Claude Code has for someone at its prompt.
            self.assertIn("System Settings", event["text"])
            self.assertEqual(event["problem"], "failed")
        self.assertIsNone(process.poll())

    def test_long_hold_continues_after_claude_ends_it(self):
        process = self.launch(TEST_SELF_STOP="0.5")
        self.assertEqual(self.receive(process), {"state": "ready"})
        self.send(process, "start")
        self.assertEqual(self.receive(process), {"state": "recording"})
        # Claude ends the hold at least once while the key is still down (twice on a fast Mac).
        time.sleep(1.3)
        self.send(process, "stop")
        self.assertEqual(self.receive(process), {"state": "finishing"})
        # Every hold went into the one draft, in order. How many fit in the time depends on the
        # machine, so the test asks for the order and at least one new hold, not an exact count.
        event = self.receive(process)
        self.assertEqual(event["state"], "done", event)
        holds = event["text"].count("Prueba de voz")
        self.assertGreaterEqual(holds, 2, event["text"])
        self.assertEqual(event["text"], " ".join(
            f"Prueba de voz {number}.\nSecond line." for number in range(1, holds + 1)))
        # The next capture starts from an empty draft.
        self.send(process, "start")
        self.assertEqual(self.receive(process), {"state": "recording"})
        self.send(process, "stop")
        self.assertEqual(self.receive(process), {"state": "finishing"})
        self.assertEqual(self.receive(process)["state"], "done")

    def test_no_speech_ends_silently_and_stays_warm(self):
        process = self.launch(TEST_NO_SPEECH="1")
        self.assertEqual(self.receive(process), {"state": "ready"})
        for _ in range(2):
            self.send(process, "start")
            self.assertEqual(self.receive(process), {"state": "recording"})
            self.send(process, "stop")
            self.assertEqual(self.receive(process), {"state": "finishing"})
            self.assertEqual(self.receive(process), {"state": "done", "text": ""})
        self.assertIsNone(process.poll())


if __name__ == "__main__":
    unittest.main()
