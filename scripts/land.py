#!/usr/bin/env python3
"""Test a change on this Mac, and merge it without waiting for one of GitHub's.

  scripts/land.py test            test the current commit in a clean copy
  scripts/land.py post PR         tell GitHub that this exact commit passed here
  scripts/land.py merge PR        merge it, once GitHub's own checks passed too
  scripts/land.py status          what GitHub's Macs say about main
  scripts/land.py restart         ask again for the Macs that main never got

For a pull request that you would not run on your own Mac, read it, then run it
on GitHub's Macs and post their result:

  scripts/land.py hosted PR             start both workflows on its commit
  scripts/land.py post PR --from-github

`post`, `merge`, `restart` and `hosted` change something on GitHub, with your own
login. The result is your statement that you ran the tests. Nobody else checks it,
and GitHub's own merge button asks less than `merge` does. So a release never
relies on either: it needs GitHub's own runs.
"""
import argparse
import contextlib
import datetime
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CONTEXT = 'mac-tests'
PARTIAL = datetime.timedelta(days=1)
FINDINGS = 'scripts/ci/reviewed-findings.json'
SCOPES = ('documents', 'app', 'engine')
STEPS = {
    'documents': ['quick checks'],
    'app': ['quick checks', 'older Xcode', 'build', 'package tests', 'prompt verification policy', 'window recovery policy', 'app tests'],
}
STEPS['engine'] = STEPS['app'] + ['engine tests, graphics processor', 'engine tests, processor only', 'public benchmark',
                                  'recorded speech check']


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


RUNS = load('main_runs', ROOT / 'scripts/ci/main_runs.py')
SCOPE = load('change_scope', ROOT / 'scripts/ci/change-scope.py')


class Refused(Exception):
    pass


def git(*arguments):
    return subprocess.run(['git', *arguments], check=True, capture_output=True, text=True).stdout.strip()


def github(path, method='GET', **fields):
    command = ['gh', 'api', path, '--method', method]
    for name, value in fields.items():
        command += ['-f', f'{name}={value}']
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        raise Refused(f'GitHub refused {method} {path}: {result.stderr.strip()[:300]}')
    return json.loads(result.stdout) if result.stdout.strip() else {}


def require(condition, message):
    if not condition:
        raise Refused(message)


def private_address(address):
    """Whether a commit made with this address would publish it."""
    name, _, domain = address.strip().rpartition('@')
    return not name or '@' in name or (domain.lower() != 'users.noreply.github.com' and address.strip().lower() != 'noreply@github.com')


def contains(commit, ancestor):
    return subprocess.run(['git', 'merge-base', '--is-ancestor', ancestor, commit], capture_output=True).returncode == 0


class Land:
    def __init__(self, repository, api=github, temporary='/private/tmp'):
        self.name, self.api = repository, api
        self.owner = repository.split('/')[0]
        self.common = Path(git('rev-parse', '--path-format=absolute', '--git-common-dir'))
        self.store = self.common / 'steno-checks'
        # Test hosts can fail to launch from protected folders such as Desktop.
        self.work = Path(temporary) / f'steno-land-{hashlib.sha256(str(self.common).encode()).hexdigest()[:12]}'
        self.runs = RUNS.Repository(repository, lambda path: api(path))

    # The state of GitHub

    def main(self):
        return self.api(f'repos/{self.name}/git/ref/heads/main')['object']['sha']

    def fetch(self, *commits):
        """Bring commits here without moving any branch."""
        for commit in commits:
            if subprocess.run(['git', 'cat-file', '-e', f'{commit}^{{commit}}'], capture_output=True).returncode != 0:
                git('fetch', '--quiet', '--no-tags', '--no-write-fetch-head', 'origin', commit)

    def latest_status(self, commit):
        found = [status for status in self.api(f'repos/{self.name}/commits/{commit}/statuses?per_page=100') if status['context'] == CONTEXT]
        return found[0] if found else None

    def set_status(self, commit, state, description):
        description = description[:140]
        self.api(f'repos/{self.name}/statuses/{commit}', 'POST', state=state, context=CONTEXT, description=description)
        latest = self.latest_status(commit)
        require(latest and latest['state'] == state and latest['description'] == description,
                f'GitHub does not show the {state} result that was just posted')

    def require_no_open_failure(self, commit, base):
        """Also takes back a result from here, so that GitHub does not offer the merge either."""
        record = RUNS.read_record(git('show', f'{commit}:{RUNS.RECORD}'))
        if git('ls-tree', '--name-only', base, RUNS.RECORD):
            record = RUNS.carried_over(RUNS.read_record(git('show', f'{base}:{RUNS.RECORD}')), record, datetime.date.today())
        failures = RUNS.open_failures(self.runs, record)
        if failures:
            self.take_back(commit, 'A job failed on main. Run: scripts/land.py status')
        require(not failures, 'a job failed on main and nobody has said why:\n' + '\n'.join(
            f'  run {failure["run"]}, job {failure["job"]}: {failure["name"]}\n    {failure["url"]}' for failure in failures)
            + f'\nFind the cause, fix it, and add it to {RUNS.RECORD} in the same change.')

    def pull_request(self, number):
        """The pull request's commit, the main it goes into, and whether the owner wrote it."""
        pull = self.api(f'repos/{self.name}/pulls/{number}')
        require(pull['state'] == 'open' and not pull['draft'], f'pull request {number} is not open and ready')
        require(pull['base']['ref'] == 'main', f'pull request {number} does not go into main')
        commit, base = pull['head']['sha'], self.main()
        self.fetch(base, commit)
        require(contains(commit, base), 'main has moved. Bring the branch up to date and test it again')
        own = pull['user']['login'] == self.owner and (pull['head']['repo'] or {}).get('full_name') == self.name
        return commit, base, own

    # Results on this Mac

    @contextlib.contextmanager
    def only_one(self):
        self.store.mkdir(exist_ok=True)
        with (self.store / 'lock').open('w') as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Refused('another land.py is working on this repository') from None
            yield

    def receipt_path(self, commit):
        return self.store / f'{commit}.json'

    @staticmethod
    def require_valid(result, commit, base):
        """The same rules when a result is saved and each time it is used."""
        require(result['commit'] == commit and result['clean'] is True, 'the result is for something else')
        require(result['base'] == base, 'main has moved since this commit was tested. Test it again')
        needed = SCOPE.classify(base, commit)[0]
        require(SCOPES.index(result['scope']) >= SCOPES.index(needed), f'this change needs the {needed} checks')
        require(result['not_run'] == [], f'not everything ran, so this does not count: {"; ".join(result["not_run"])}')
        require([step['name'] for step in result['steps']] == STEPS[result['scope']], 'the result does not list every step')
        require(result['settings_changed'] is False,
                "Steno's settings changed while the tests ran. If you changed them, test again. If not, a test did: find out which")

    def receipt(self, commit, base):
        try:
            receipt = json.loads(self.receipt_path(commit).read_text())
        except FileNotFoundError:
            raise Refused(f'{commit[:7]} has not passed on this Mac. Check it out and run: scripts/land.py test') from None
        self.require_valid(receipt, commit, base)
        return receipt

    def take_back(self, commit, reason):
        latest = self.latest_status(commit)
        if latest and latest['state'] == 'success':
            self.set_status(commit, 'pending', reason)

    @contextlib.contextmanager
    def clean_copy(self, commit, base):
        """A new folder with the commit in it and nothing else, and an empty one for what is built.
        Nothing left by an earlier test, which Git may not even show, can help this one pass."""
        self.work.mkdir(mode=0o700, exist_ok=True)
        require(self.work.stat().st_uid == os.getuid() and not self.work.is_symlink(), f'{self.work} belongs to someone else')
        with tempfile.TemporaryDirectory(prefix='test-', dir=self.work, ignore_cleanup_errors=True) as folder:
            source = Path(folder) / 'source'
            git('clone', '--quiet', '--shared', '--no-checkout', str(self.common), str(source))
            git('-C', str(source), 'checkout', '--quiet', '--detach', commit)
            git('-C', str(source), 'update-ref', 'refs/remotes/origin/main', base)
            yield source, Path(folder) / 'check'

    # Commands

    def test(self, scope=None):
        commit, base = git('rev-parse', 'HEAD'), self.main()
        require(not git('status', '--porcelain'), 'commit everything first: only a commit can be tested')
        self.fetch(base)
        require(contains(commit, base), 'main has moved. Bring the branch up to date first')
        require(commit != base, 'this commit is already on main')
        self.require_no_private_address(commit, base)
        self.require_no_open_failure(commit, base)
        scope = max(SCOPE.classify(base, commit)[0], scope or 'documents', key=SCOPES.index)
        # An older result must not outlive the start of a new test.
        self.receipt_path(commit).unlink(missing_ok=True)
        self.take_back(commit, 'Being tested again')
        started = datetime.datetime.now()
        environment = dict(os.environ)
        for variable, folder in (('STENO_WHISPER_ROOT', 'vendor/whisper.cpp'), ('STENO_RECORDINGS', 'research/benchmarks/fixtures/audio')):
            if (self.common.parent / folder).is_dir():
                environment.setdefault(variable, str(self.common.parent / folder))
        with self.clean_copy(commit, base) as (source, check):
            print(f'Testing {commit[:7]} in {source}', flush=True)
            output = check.with_name('result.json')
            finished = subprocess.run(['bash', 'scripts/check.sh', '--scope', scope, '--result', str(output)], cwd=source,
                                      env={**environment, 'STENO_CHECK_DIRECTORY': str(check)})
            if finished.returncode != 0 or not output.is_file():
                logs = Path(tempfile.mkdtemp(prefix=f'logs-{commit[:7]}-', dir=self.work))
                for run in check.glob('run.*'):
                    run.rename(logs / run.name)
                raise Refused(f'{commit[:7]} did not pass. Logs: {logs}')
            result = json.loads(output.read_text())
        seconds = round((datetime.datetime.now() - started).total_seconds())
        receipt = {**result, 'base': base, 'finished': datetime.datetime.now().astimezone().isoformat(timespec='seconds'), 'total_seconds': seconds}
        self.require_valid(receipt, commit, base)
        self.save(self.receipt_path(commit), receipt)
        print(f'{commit[:7]} passed. Push it, open a pull request, then run: scripts/land.py post NUMBER')

    @staticmethod
    def save(path, document):
        temporary = path.with_suffix('.new')
        temporary.write_text(json.dumps(document, indent=2) + '\n')
        temporary.replace(path)

    @staticmethod
    def require_no_private_address(commit, base):
        addresses = git('log', '--format=%ae%n%ce', f'{base}..{commit}').split('\n')
        require(not any(map(private_address, addresses)),
                'these commits would publish an email address. Make them again with your GitHub no-reply address')

    def post(self, number, from_github=False, still_true=''):
        commit, base, own = self.pull_request(number)
        require(own or from_github, "this is someone else's change. Don't run it on your Mac: read it, then use `hosted` and `post --from-github`")
        require(not (own and from_github), 'this is your own change. Test it on this Mac: only that covers the speech engine')
        self.require_no_open_failure(commit, base)
        answer = self.require_findings_answer(commit, base, still_true)
        if own:
            self.require_no_private_address(commit, base)
            receipt = self.receipt(commit, base)
            seconds = receipt['total_seconds']
            description = f'{receipt["scope"]} checks passed in {seconds // 60} min {seconds % 60} s, macOS {receipt["macos"]}, {receipt["xcode"]}'
        else:
            self.require_hosted_result(commit, base)
            description = "Passed on GitHub's Macs, started by hand after review"
        # The merge puts the answer in its message.
        self.save(self.answer_path(commit), {'commit': commit, 'base': base, 'answer': answer})
        self.set_status(commit, 'success', description)
        print(f'Posted for {commit[:7]}: {description}')

    @staticmethod
    def hosted_branch(commit):
        return f'hosted/{commit[:12]}'

    @staticmethod
    def require_hosted_can_check(commit, base):
        """The recordings exist only on this Mac, so GitHub can't vouch for a change to the engine.
        And a change must not bring its own checks: a run started by hand uses the workflows in the change."""
        blocked = [path for path, scope in SCOPE.classify(base, commit)[1]
                   if scope == 'engine' or (path.startswith(('.github/', 'scripts/')) and not path.endswith('.md'))]
        require(not blocked, "GitHub's Macs can't check all of this. Make the change again on your own branch and test it here: "
                + ', '.join(sorted(set(blocked))))

    def hosted_runs(self, commit):
        return {workflow: self.runs.runs(workflow, f'head_sha={commit}', branch=self.hosted_branch(commit), events=('workflow_dispatch',))
                for workflow in RUNS.GATES}

    def require_hosted_result(self, commit, base):
        self.require_hosted_can_check(commit, base)
        problems = RUNS.commit_problems(self.runs, self.hosted_runs(commit), set(), datetime.datetime.now(datetime.timezone.utc))
        require(not problems, f"GitHub's Macs have not passed {commit[:7]}. Start them with: scripts/land.py hosted\n  " + '\n  '.join(problems))

    def require_public(self):
        require(self.runs.visibility() == 'public', "the repository is not public, so GitHub's Macs would cost money")

    def hosted(self, number, ask=input):
        commit, base, own = self.pull_request(number)
        require(not own, 'this is your own change. Test it on this Mac')
        self.require_hosted_can_check(commit, base)
        self.require_public()
        print(git('diff', '--stat', base, commit))
        answer = ask(f"Have you read every line of this change? Type {commit[:7]} to run it on GitHub's Macs: ")
        require(answer.strip() == commit[:7], 'nothing was started')
        branch = self.hosted_branch(commit)
        # A second try must be possible when only a part of this worked.
        if not any(ref['ref'] == f'refs/heads/{branch}' and ref['object']['sha'] == commit
                   for ref in self.api(f'repos/{self.name}/git/matching-refs/heads/{branch}')):
            self.api(f'repos/{self.name}/git/refs', 'POST', ref=f'refs/heads/{branch}', sha=commit)
        for workflow, runs in self.hosted_runs(commit).items():
            if self.needs_a_run(workflow, runs):
                self.start(workflow, branch)
        print(f'Checked on the branch {branch}. When both are done: scripts/land.py post {number} --from-github. Then delete that branch.')

    def start(self, workflow, branch):
        self.api(f'repos/{self.name}/actions/workflows/{workflow}/dispatches', 'POST', ref=branch)
        print(f'{workflow}: started a new run')

    def needs_a_run(self, workflow, runs):
        """Whether to ask for a run of a commit: not while one is active, after one passed, or before a failure is understood."""
        now = datetime.datetime.now(datetime.timezone.utc)
        active = [run['html_url'] for run in runs if run['status'] != 'completed']
        failed = [failure['name'] for run in runs for failure in self.runs.failures(workflow, run)]
        if active:
            print(f'{workflow}: still running: {active[0]}')
        elif not RUNS.missing_proof(self.runs, workflow, runs, now):
            print(f'{workflow}: already passed')
        elif failed:
            print(f'{workflow}: not started again, because {", ".join(failed)} really failed. Find out why first. '
                  f'To run it again anyway, start {workflow} by hand under Actions.')
        else:
            return True
        return False

    @staticmethod
    def findings_to_reconsider(commit, base):
        """Accepted scan findings whose reason depends on a file that this change touches."""
        # Without -z Git quotes a name such as résumé.h, which then matches nothing.
        changed = set(SCOPE.names(SCOPE.git('diff', '--name-only', '--no-renames', '-z', base, commit, '--')))
        found = {}
        for revision in (base, commit):
            record = json.loads(git('show', f'{revision}:{FINDINGS}'))
            for finding in record['findings']:
                files = (*record.get('every_reason_depends_on', ()), *finding.get('depends_on', ()), FINDINGS)
                # A name that ends in a slash stands for everything in that folder.
                touched = {path for path in changed if any(path.startswith(file) if file.endswith('/') else path == file for file in files)}
                if touched:
                    found[finding['id']] = (finding.get('reason', ''), sorted(touched))
        return found

    def answer_path(self, commit):
        return self.store / f'{commit}.findings.json'

    def require_findings_answer(self, commit, base, still_true):
        reconsider = self.findings_to_reconsider(commit, base)
        require(not reconsider or len(still_true.strip()) >= 20, 'this change touches files that accepted security findings depend on:\n' + '\n'.join(
            f'  {name} ({", ".join(files)})\n    {reason}' for name, (reason, files) in reconsider.items())
            + '\nRead each reason against this change. If all still hold, say why with --findings-still-hold "...". It goes into the merge commit.')
        return still_true.strip() if reconsider else ''

    def merge(self, number):
        commit, base, own = self.pull_request(number)
        self.require_no_open_failure(commit, base)
        latest = self.latest_status(commit)
        require(latest and latest['state'] == 'success' and self.answer_path(commit).is_file(),
                f'{commit[:7]} has no passing {CONTEXT} result from here')
        saved = json.loads(self.answer_path(commit).read_text())
        require(saved['commit'] == commit and saved['base'] == base, 'main has moved since this was posted. Post it again')
        answer = self.require_findings_answer(commit, base, saved['answer'])
        if own:
            self.receipt(commit, base)
        else:
            self.require_hosted_result(commit, base)
        for gate in RUNS.GATES.values():
            checks = self.api(f'repos/{self.name}/commits/{commit}/check-runs?check_name={gate.replace(" ", "%20")}&filter=latest')['check_runs']
            require(checks and all(check['conclusion'] == 'success' and check['app']['slug'] == 'github-actions' for check in checks),
                    f'{gate} has not passed')
        print(git('log', '--oneline', f'{base}..{commit}'))
        body = ['--body', f'Accepted security findings checked again: {answer}'] if answer else []
        # Nobody can approve their own pull request, so the owner is the one exception to the
        # review rule, and gh uses it only when asked. The three checks have no exception.
        exception = ['--admin'] if own else []
        subprocess.run(['gh', 'pr', 'merge', str(number), '--repo', self.name, '--merge', *exception, '--match-head-commit', commit, *body], check=True)
        print("Merged. GitHub's Macs now test main. Look at them later with: scripts/land.py status")

    def restart(self):
        """Ask for what main still lacks: at most one run of each workflow."""
        self.require_public()
        for workflow in RUNS.GATES:
            runs = self.runs.runs(workflow, f'head_sha={self.main()}')
            if not self.needs_a_run(workflow, runs):
                continue
            newest = max(runs, key=lambda run: run['id'], default=None)
            age = datetime.datetime.now(datetime.timezone.utc) - RUNS.moment(newest['created_at']) if newest else None
            # A second attempt keeps the jobs that passed, and with them their age.
            if newest and age < PARTIAL and any(self.runs.outcome(job) in RUNS.NO_RESULT for job in self.runs.attempts(newest)[-1]):
                self.api(f'repos/{self.name}/actions/runs/{newest["id"]}/rerun-failed-jobs', 'POST')
                print(f'{workflow}: asked again for the jobs without a result')
            else:
                self.start(workflow, 'main')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('command', choices=('test', 'post', 'merge', 'status', 'restart', 'hosted'))
    parser.add_argument('number', nargs='?', type=int, help='a pull request')
    parser.add_argument('--from-github', action='store_true')
    parser.add_argument('--scope', choices=SCOPES, help='with test: check at least this much')
    parser.add_argument('--findings-still-hold', default='', metavar='WHY', help='with post: why the accepted security findings are still acceptable')
    args = parser.parse_args()
    if (args.number is not None) != (args.command in ('post', 'merge', 'hosted')):
        parser.error(f'{args.command} {"needs" if args.number is None else "does not take"} a pull request number')
    try:
        os.chdir(ROOT)
        repository = re.search(r'github\.com[:/]([\w.-]+/[\w.-]+?)(?:\.git)?$', git('remote', 'get-url', 'origin'))
        require(repository, 'origin is not a GitHub repository')
        land = Land(repository[1])
        if args.command == 'status':
            return RUNS.status(land.runs, RUNS.read_record((ROOT / RUNS.RECORD).read_text()))
        with land.only_one():
            if args.command == 'test':
                land.test(args.scope)
            elif args.command == 'post':
                land.post(args.number, args.from_github, args.findings_still_hold)
            elif args.command == 'restart':
                land.restart()
            elif args.command == 'merge':
                land.merge(args.number)
            else:
                land.hosted(args.number)
    except subprocess.CalledProcessError as error:
        print(f'Error: {" ".join(map(str, error.cmd[:4]))} failed: {(error.stderr or "").strip()}', file=sys.stderr)
        return 1
    except (Refused, RUNS.EvidenceError, KeyError, TypeError, ValueError, OSError) as error:
        print(f'Error: {error if isinstance(error, (Refused, RUNS.EvidenceError)) else repr(error)}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
