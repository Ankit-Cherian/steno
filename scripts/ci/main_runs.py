#!/usr/bin/env python3
"""What GitHub's Macs have proved about main.

GitHub's Macs do not hold up a merge, so three things must not be lost:
  - a job that no Mac ever started, or that was cut off by a lost Mac or by a
    person, is not a failure, and not a pass either;
  - a job that failed stays open, even after a second attempt passes, until
    .github/ci-failures.json says what caused it;
  - a release needs complete, recent, successful runs of the exact commit.

  main_runs.py status                    every run on main, and what is open
  main_runs.py release --sha COMMIT      exit 0 only if COMMIT may be released
"""
import argparse
import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys

RECORD = '.github/ci-failures.json'
MAX_AGE = datetime.timedelta(days=7)
# GitHub can run an old job again for 30 days.
RERUNS_END = datetime.timedelta(days=31)
NO_MAC = 'The job was not acquired by Runner of type hosted'
# What GitHub writes on a job that it or a person cut off. A job that ran into its
# time limit was cut off too, but that is a test that hangs.
CUT_OFF = re.compile(r'lost communication with the server|has received a shutdown signal|^The run was cancell?ed by @|^Canceling since a higher priority waiting request')
TIME_LIMIT = 'exceeded the maximum execution time'
NO_RESULT = ('no machine', 'interrupted')
# The job in each workflow that only reports on the others.
GATES = {'ci.yml': 'validate / CI Gate', 'security.yml': 'Security Gate'}
MACS = {
    'ci.yml': ('validate / Package and hosted tests (macos-15)', 'validate / Package and hosted tests (macos-26)',
               'validate / Runtime and distribution preview'),
    'security.yml': ('CodeQL (swift)', 'CodeQL (c-cpp)'),
}
LINUX = {
    'ci.yml': ('validate / Repository is public', 'validate / Workflow and release contracts'),
    'security.yml': ('Repository is public', 'CodeQL (Actions)', 'CodeQL (C++ source)'),
}
EVENTS = ('push', 'schedule', 'workflow_dispatch')


class EvidenceError(Exception):
    pass


def gh(path):
    result = subprocess.run(['gh', 'api', path], capture_output=True, text=True)
    if result.returncode != 0:
        raise EvidenceError(f'GitHub did not answer {path}: {result.stderr.strip()[:200]}')
    return json.loads(result.stdout)


def moment(text):
    return datetime.datetime.fromisoformat(text.replace('Z', '+00:00'))


def pages(fetch, path, key):
    found = []
    for page in range(1, 11):
        document = fetch(f'{path}{"&" if "?" in path else "?"}per_page=100&page={page}')
        found += document[key]
        if len(found) >= document['total_count']:
            return found
        if not document[key]:
            break
    raise EvidenceError(f'GitHub returned only {len(found)} of the results for {path}')


class Repository:
    def __init__(self, name, fetch=gh):
        if not re.fullmatch(r'[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+', name):
            raise EvidenceError('Invalid repository name')
        self.name, self.ask, self.answers = name, fetch, {}

    def fetch(self, path):
        # Each question is asked once, so one decision never mixes two moments.
        if path not in self.answers:
            self.answers[path] = self.ask(path)
        return self.answers[path]

    def main(self):
        return self.fetch(f'repos/{self.name}/git/ref/heads/main')['object']['sha']

    def visibility(self):
        return self.fetch(f'repos/{self.name}')['visibility']

    def runs(self, workflow, query, branch='main', events=EVENTS):
        """Runs of this repository's own branch, never of a fork's branch with the same name."""
        found = pages(self.fetch, f'repos/{self.name}/actions/workflows/{workflow}/runs?branch={branch}&{query}', 'workflow_runs')
        return [run for run in found if run['head_branch'] == branch and run['event'] in events
                and run['path'] == f'.github/workflows/{workflow}' and run['head_repository']['full_name'] == self.name]

    def attempts(self, run):
        """The jobs of each attempt. A job that a later attempt only copied is marked."""
        key = ('attempts', run['id'], run['run_attempt'])
        if key in self.answers:
            return self.answers[key]
        seen, result = {}, []
        for number in range(1, run['run_attempt'] + 1):
            jobs = pages(self.fetch, f'repos/{self.name}/actions/runs/{run["id"]}/attempts/{number}/jobs', 'jobs')
            for job in jobs:
                # A copy gets a new number but keeps its times and its machine.
                identity = (job['name'], job['started_at'], job['completed_at'], job['runner_id'])
                job['copy_of'] = seen.get(identity) if job['runner_id'] else None
                seen.setdefault(identity, job['id'])
            result.append(jobs)
        self.answers[key] = result
        return result

    def outcome(self, job):
        """passed, skipped, running, no machine, interrupted, or failed. Anything unfamiliar is failed."""
        if job['status'] != 'completed':
            return 'running'
        if job['conclusion'] in ('success', 'skipped'):
            return 'passed' if job['conclusion'] == 'success' else 'skipped'
        if job['conclusion'] in ('cancelled', 'failure') and not any(step.get('conclusion') == 'failure' for step in job['steps']):
            notes = [note['message'] for note in self.fetch(f'repos/{self.name}/check-runs/{job["id"]}/annotations')]
            if job['conclusion'] == 'cancelled' and not job['steps'] and not job['runner_id'] and any(note.startswith(NO_MAC) for note in notes):
                return 'no machine'
            if any(CUT_OFF.search(note) for note in notes) and not any(TIME_LIMIT in note for note in notes):
                return 'interrupted'
        return 'failed'

    def failures(self, workflow, run):
        """Every job that really failed, in any attempt. A gate counts only when nothing explains it.
        So does a run that ended badly without a failed job: it is listed under its own number."""
        found, jobs = [], []
        for jobs in self.attempts(run):
            outcomes = [(job, self.outcome(job)) for job in jobs if not job['copy_of']]
            explained = any(self.outcome(job) in ('failed', *NO_RESULT) for job in jobs if job['name'] != GATES[workflow])
            found += [{'run': run['id'], 'job': job['id'], 'name': job['name'], 'commit': run['head_sha'], 'completed': job['completed_at'],
                       'url': job['html_url']}
                      for job, outcome in outcomes if outcome == 'failed' and not (job['name'] == GATES[workflow] and explained)]
        # A run that was called off before any job existed neither failed nor passed.
        if (run['status'] == 'completed' and run['conclusion'] not in ('success', 'cancelled')
                and not any(self.outcome(job) in ('failed', *NO_RESULT) for job in jobs)):
            found.append({'run': run['id'], 'job': run['id'], 'name': f'{workflow} ended with {run["conclusion"]}', 'commit': run['head_sha'],
                          'completed': run['updated_at'], 'url': run['html_url']})
        return found


def read_record(text):
    """The reviewed causes: a start date, and one entry for each failed job."""
    record = json.loads(text)
    if set(record) != {'since', 'failures'} or not re.fullmatch(r'\d{4}-\d\d-\d\d', record['since']):
        raise EvidenceError(f'{RECORD} must hold a "since" date and "failures"')
    for entry in record['failures']:
        if (set(entry) != {'run', 'job', 'name', 'cause', 'fix'} or not all(type(entry[key]) is int for key in ('run', 'job'))
                or not all(isinstance(entry[key], str) and len(entry[key].strip()) >= 10 for key in ('name', 'cause', 'fix'))):
            raise EvidenceError(f'{RECORD}: each failure needs run, job, name, cause and fix: {entry}')
    jobs = [(entry['run'], entry['job']) for entry in record['failures']]
    if len(jobs) != len(set(jobs)):
        raise EvidenceError(f'{RECORD} names a job twice')
    return record


def open_failures(repository, record, apart_from=None):
    """Real failures on main since the record began that it does not explain."""
    explained = {(entry['run'], entry['job'], entry['name']) for entry in record['failures']}
    return [failure for workflow in GATES for run in repository.runs(workflow, f'created=%3E%3D{record["since"]}') if run['head_sha'] != apart_from
            for failure in repository.failures(workflow, run) if (failure['run'], failure['job'], failure['name']) not in explained]


def carried_over(old, new, today):
    """The new record, but still answering for all that the old one had to.

    The start may move on, so that the record does not grow for ever. It can't hide a
    failure: everything since the old start must be explained by then, and GitHub
    must no longer be able to run any of it again."""
    if new['since'] > old['since'] and new['since'] > (today - RERUNS_END).isoformat():
        raise EvidenceError(f'{RECORD}: "since" may only move to a day more than {RERUNS_END.days} days ago')
    kept = {(entry['run'], entry['job']) for entry in new['failures']}
    dropped = [entry for entry in old['failures'] if (entry['run'], entry['job']) not in kept]
    if dropped and new['since'] <= old['since']:
        raise EvidenceError(f'{RECORD} no longer explains job {dropped[0]["job"]}')
    return {'since': min(old['since'], new['since']), 'failures': new['failures'] + dropped}


def complete(repository, workflow, run):
    """When a run's oldest required job finished, if every one of them passed. Otherwise the reasons."""
    jobs = {}
    for job in repository.attempts(run)[-1]:
        if jobs.setdefault(job['name'], job) is not job:
            return None, [f'two jobs are named {job["name"]}']
    reasons = []
    if run['conclusion'] != 'success':
        reasons.append(f'the run ended with {run["conclusion"]}')
    names = (*MACS[workflow], *LINUX[workflow], GATES[workflow])
    for name in names:
        if name not in jobs:
            reasons.append(f'{name} is missing')
        elif repository.outcome(jobs[name]) != 'passed' or not jobs[name]['steps']:
            reasons.append(f'{name}: {repository.outcome(jobs[name])}')
    if reasons:
        return None, reasons
    return min(moment(jobs[name]['completed_at']) for name in names), []


def missing_proof(repository, workflow, runs, now, last_failure=None):
    """Why none of these runs of one commit proves it, or nothing."""
    reasons = [f'{workflow} never ran']
    for run in runs:
        finished, why = complete(repository, workflow, run)
        if finished is None:
            reasons = [f'{workflow}: {reason}' for reason in why]
        elif now - finished > MAX_AGE:
            reasons = [f'{workflow}: a job in it passed more than {MAX_AGE.days} days ago; start a new run']
        elif last_failure and finished <= last_failure:
            reasons = [f'{workflow}: not every job has passed since the last failure; start a new run']
        else:
            return []
    return reasons


def commit_problems(repository, runs, accepted, now):
    """Why the runs of one commit do not prove it, or nothing. `runs` holds all of them, by workflow."""
    running = [f'{workflow} is still running: {run["html_url"]}' for workflow in GATES for run in runs[workflow] if run['status'] != 'completed']
    if running:
        return running
    failures = {failure['job']: failure for workflow in GATES for run in runs[workflow] for failure in repository.failures(workflow, run)}
    problems = [f'job {job} was accepted, but it is not a failure of this commit' for job in sorted(accepted - set(failures))]
    problems += [f'job {job} failed: {failure["name"]}, {failure["url"]}' for job, failure in failures.items() if job not in accepted]
    last_failure = max((moment(failure['completed']) for failure in failures.values()), default=None)
    return problems + [reason for workflow in GATES for reason in missing_proof(repository, workflow, runs[workflow], now, last_failure)]


def release_problems(repository, sha, record, accepted, now):
    """Why this commit may not be released, or nothing."""
    def on_commit(each):
        return {workflow: each.runs(workflow, f'head_sha={sha}') for workflow in GATES}

    def state(runs):
        return {(run['id'], run['run_attempt'], run['status'], run['conclusion']) for found in runs.values() for run in found}
    problems = []
    if repository.visibility() != 'public':
        problems.append('the repository is not public')
    # The record inside a commit can't explain a failure of that same commit, and the
    # owner can't accept a failure of another one here.
    runs = on_commit(repository)
    problems += commit_problems(repository, runs, accepted, now)
    problems += [f'job {failure["job"]} failed on {failure["commit"][:7]} and nobody has said why: {failure["name"]}, {failure["url"]}'
                 for failure in open_failures(repository, record, apart_from=sha)]
    # Reading all of that takes a while. It must still be true at the end.
    latest = Repository(repository.name, repository.ask)
    if state(on_commit(latest)) != state(runs):
        problems.append('a run of this commit changed while it was read; check again')
    if latest.main() != sha:
        problems.append('main has moved on from this commit')
    return problems


def status(repository, record):
    for workflow in GATES:
        for run in repository.runs(workflow, f'created=%3E%3D{record["since"]}'):
            last = {job['name']: repository.outcome(job) for job in repository.attempts(run)[-1]}
            waiting = [name for name in MACS[workflow] if last.get(name) in ('running', *NO_RESULT)]
            print(f'{run["head_sha"][:7]}  {run["created_at"]}  {workflow:<13}{run["conclusion"] or run["status"]}'
                  + ''.join(f'\n    {last[name]}: {name}' for name in waiting))
    failures = open_failures(repository, record)
    for failure in failures:
        print(f'OPEN: run {failure["run"]}, job {failure["job"]}: {failure["name"]}\n    {failure["url"]}')
    print(f'{len(failures)} open failure(s).' if failures else 'No open failures.')
    return 1 if failures else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('command', choices=('status', 'release'))
    parser.add_argument('--repository', default=os.environ.get('GITHUB_REPOSITORY', 'Ankit-Cherian/steno'))
    parser.add_argument('--sha', default='')
    parser.add_argument('--accept', default='', help='numbers of failed jobs that the owner accepts, separated by commas')
    args = parser.parse_args()
    try:
        repository = Repository(args.repository)
        record = read_record((Path(__file__).resolve().parents[2] / RECORD).read_text())
        if args.command == 'status':
            return status(repository, record)
        if not re.fullmatch(r'[0-9a-f]{40}', args.sha) or not re.fullmatch(r'(?:[1-9][0-9]*(?:, ?[1-9][0-9]*)*)?', args.accept):
            raise EvidenceError('--sha takes a full commit, and --accept takes job numbers')
        accepted = {int(job) for job in re.findall(r'\d+', args.accept)}
        problems = release_problems(repository, args.sha, record, accepted, datetime.datetime.now(datetime.timezone.utc))
    except (EvidenceError, OSError, ValueError, KeyError, TypeError) as error:
        print(f'Error: the evidence could not be read, so nothing is proved: {error!r}', file=sys.stderr)
        return 1
    for problem in problems:
        print(f'Error: {problem}', file=sys.stderr)
    if problems:
        return 1
    print(f'Every required job passed on {args.sha} in the last {MAX_AGE.days} days, and no run is active.')
    for job in sorted(accepted):
        print(f'The owner accepted the failure of job {job}.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
