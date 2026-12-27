"""Run a test command, and end it when no test has finished for too long.

A test that waits for something that never comes would otherwise use up the whole
job and leave no name behind. This covers every test, new ones included, so no
suite needs a time limit of its own.
"""
import os
import re
import signal
import subprocess
import sys
import time

# Far longer than the slowest test takes on a busy GitHub Mac. This only has to
# tell a slow test from one that will never end.
QUIET_SECONDS = 600
# How long a command may take to stop by itself before it is killed.
STOP_SECONDS = 60

# Xcode puts an invisible space in front of some lines.
STARTED = re.compile(r'^\u200b?. Test (?!run started|case passing )(.+?) started\.$', re.M)
ENDED = re.compile(r'^\u200b?. Test (?!run with )(.+?)(?: with \d+ test cases?)? (?:passed|failed) after ', re.M)
# Other output is no sign of life: a test that never ends can keep printing.
PROGRESS = re.compile(rb'(?:^|\n)[^\n]{0,8} (?:Test|Suite) [^\n]*(?:started|passed|failed|skipped)')
SKIPPED = re.compile(r'^\u200b?. Test (.+?) skipped(?:\.|: .*)$', re.M)


def unfinished(log):
    """The tests that a log shows as started and never as finished."""
    ended = set(ENDED.findall(log)) | set(SKIPPED.findall(log))
    return sorted(set(STARTED.findall(log)) - ended)


def stop(process, seconds):
    # Only this command and what it started: it has a process group of its own.
    for number, patience in ((signal.SIGINT, seconds), (signal.SIGKILL, None)):
        try:
            os.killpg(process.pid, number)
        except ProcessLookupError:
            pass
        try:
            process.wait(patience)
            return
        except subprocess.TimeoutExpired:
            continue


def run(command, log_path, echo=False, environment=None, quiet=QUIET_SECONDS, stop_after=STOP_SECONDS):
    """Return the exit status, and an error for a run that had to be stopped."""
    log_path.parent.mkdir(parents=True, exist_ok=True)
    with log_path.open('wb') as log, log_path.open('rb') as written:
        process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT, env=environment, start_new_session=True)
        error, heard, line = None, time.monotonic(), b''
        try:
            while True:
                try:
                    process.wait(0.5)
                except subprocess.TimeoutExpired:
                    pass
                new = written.read()
                if new:
                    line += new
                    if PROGRESS.search(line):
                        heard = time.monotonic()
                    line = line[line.rfind(b'\n') + 1:]
                    if echo:
                        sys.stdout.buffer.write(new)
                        sys.stdout.buffer.flush()
                if process.returncode is not None:
                    break
                if error is None and time.monotonic() - heard > quiet:
                    names = unfinished(log_path.read_text(errors='replace'))
                    error = (f'stopped, because nothing finished for {quiet:g} seconds. '
                             + ('Still running: ' + ', '.join(names) if names else 'No test was running'))
                    stop(process, stop_after)
        finally:
            if process.poll() is None:
                stop(process, stop_after)
    return process.returncode, error
