#!/usr/bin/env python3
"""Fail CodeQL scans with high/critical findings or unusable scan evidence.

This checks generated SARIF locally, including existing and suppressed findings.
Uploading results remains useful for triage, but upload success does not satisfy
this gate. A missing expected analysis category also fails closed.
"""

import argparse
import json
import math
from pathlib import Path
import re
import sys


class ScanError(ValueError):
    pass


def object_value(value, label):
    if not isinstance(value, dict):
        raise ScanError(f'{label} must be an object')
    return value


def array_value(value, label):
    if not isinstance(value, list):
        raise ScanError(f'{label} must be an array')
    return value


def finding_context(result, run):
    """Keep the generated result location visible even if upload filters it."""
    locations = []
    for location in result.get('locations', []):
        physical = location.get('physicalLocation', {})
        artifact = physical.get('artifactLocation', {})
        uri = artifact.get('uri')
        index = artifact.get('index')
        artifacts = run.get('artifacts', [])
        if uri is None and type(index) is int and 0 <= index < len(artifacts):
            uri = artifacts[index].get('location', {}).get('uri')
        region = physical.get('region', {})
        locations.append({'uri': uri, 'uriBaseId': artifact.get('uriBaseId'),
                          'line': region.get('startLine'), 'column': region.get('startColumn')})
    # Encode newlines/control characters so scanner text remains one log line.
    return json.dumps({'locations': locations, 'message': result.get('message', {})},
                      ensure_ascii=True, sort_keys=True)


def exact_keys(value, keys, label):
    value = object_value(value, label)
    if set(value) != set(keys):
        raise ScanError(f'{label} has missing or unknown fields')
    return value


def relative_source_path(value):
    # Do not decode URIs, collapse traversal, or glob.
    if (not isinstance(value, str) or not value or
            not re.fullmatch(r'[A-Za-z0-9_./-]+', value) or
            any(part in ('', '.', '..') for part in value.split('/'))):
        raise ScanError('reviewed source location must be an exact relative path')
    return value


def artifact_uri(artifact, run):
    artifact = object_value(artifact, 'reviewed artifact')
    uri = artifact.get('uri')
    if 'index' in artifact:
        index = artifact['index']
        artifacts = array_value(run.get('artifacts', []), 'artifacts')
        if type(index) is not int or not 0 <= index < len(artifacts):
            raise ScanError('reviewed artifact index is invalid')
        indexed = object_value(object_value(artifacts[index], 'indexed artifact').get('location'), 'indexed artifact location')
        if uri is not None and uri != indexed.get('uri'):
            raise ScanError('reviewed artifact URI and index disagree')
        if ('uriBaseId' in artifact and 'uriBaseId' in indexed and
                artifact['uriBaseId'] != indexed['uriBaseId']):
            raise ScanError('reviewed artifact URI bases disagree')
        uri = indexed.get('uri')
        if indexed.get('uriBaseId') not in (None, '%SRCROOT%'):
            raise ScanError('reviewed artifact has an unsupported URI base')
    if artifact.get('uriBaseId') not in (None, '%SRCROOT%'):
        raise ScanError('reviewed artifact has an unsupported URI base')
    return uri


def duplicate_checked_object(pairs):
    value = {}
    for key, item in pairs:
        if key in value:
            raise ScanError(f'duplicate JSON field: {key}')
        value[key] = item
    return value


# The scan with a build reads the engine from a folder named after its revision
# and patch. The scan without one reads the same files under 'engine/'.
GENERATED_SOURCE = re.compile(r'vendor/whisper\.cpp/build-steno/patched-source/[0-9a-f]{40}-[0-9a-f]{64}/source/(.+)')
SCANS = ('/language:c-cpp', '/language:c-cpp-source')


def place(location, run, root):
    """The file, the whole line and the marked text that a location points at.

    A line number is not part of a finding's identity, so code above it may move.
    The text is read from the scanned files, never from the scanner's message.
    """
    physical = object_value(object_value(location, 'location').get('physicalLocation'), 'physicalLocation')
    path = relative_source_path(artifact_uri(physical.get('artifactLocation'), run))
    region = object_value(physical.get('region'), 'region')
    line, start, end = region.get('startLine'), region.get('startColumn'), region.get('endColumn')
    if any(type(value) is not int or value < 1 for value in (line, start, end)) or region.get('endLine', line) != line:
        raise ScanError('a reviewed location must be one range on one line')
    target = root
    for part in path.split('/'):
        target = target / part
        if target.is_symlink():
            raise ScanError(f'reviewed source cannot traverse a symlink: {path}')
    try:
        lines = target.read_bytes().decode('utf-8').split('\n')
    except (OSError, UnicodeDecodeError) as error:
        raise ScanError(f'cannot read scanned source: {path}') from error
    text = lines[line - 1][start - 1:end - 1] if line <= len(lines) else ''
    if not text.strip():
        raise ScanError(f'the scan points at no text: {path}:{line}')
    generated = GENERATED_SOURCE.fullmatch(path)
    found = {'file': f'engine/{generated.group(1)}' if generated else path, 'line': lines[line - 1].strip(), 'text': text}
    same = [number for number, other in enumerate(lines, 1) if other.strip() == found['line']]
    # The same line elsewhere in the file is another place, and it was not reviewed.
    return {**found, 'copy': f'{same.index(line) + 1} of {len(same)}'} if len(same) > 1 else found


def finding_identity(rule, result, run, root):
    """What must stay the same for a review to still apply: the rule, the code it
    points at, and every place its data comes from."""
    locations = array_value(result.get('locations'), 'reviewed locations')
    if len(locations) != 1:
        raise ScanError('a reviewed finding must have exactly one location')
    sources = []
    for flow in array_value(result.get('codeFlows', []), 'codeFlows'):
        for thread in array_value(object_value(flow, 'codeFlow').get('threadFlows'), 'threadFlows'):
            steps = array_value(object_value(thread, 'threadFlow').get('locations'), 'threadFlow locations')
            if not steps:
                raise ScanError('a trace has no steps')
            source = place(object_value(steps[0], 'step').get('location'), run, root)
            if source not in sources:
                sources.append(source)
    sources.sort(key=lambda source: [source.get(key, '') for key in ('file', 'line', 'text', 'copy')])
    return {'rule': rule, 'at': place(locations[0], run, root), 'from': sources}


def read_reviews(record):
    """The findings a person accepted, each with its reason and the scans that report it."""
    record = exact_keys(record, ('every_reason_depends_on', 'findings'), 'record of reviewed findings')
    shared = array_value(record['every_reason_depends_on'], 'every_reason_depends_on')
    if not shared:
        raise ScanError('the record must name the files that every reason depends on')
    entries = array_value(record['findings'], 'reviewed findings')
    for entry in entries:
        exact_keys(entry, ('id', 'scans', 'rule', 'at', 'from', 'reason', 'depends_on'), 'reviewed finding')
        for field in ('id', 'rule', 'reason'):
            if not isinstance(entry[field], str) or not entry[field].strip():
                raise ScanError(f'a reviewed finding requires {field}')
        for item in (entry['at'], *array_value(entry['from'], 'from')):
            exact_keys(item, ('file', 'line', 'text', *(['copy'] if 'copy' in object_value(item, 'reviewed place') else [])), 'reviewed place')
            if not all(isinstance(value, str) and value for value in item.values()):
                raise ScanError('a reviewed place needs a file, a line and a text')
            relative_source_path(item['file'])
        scans = array_value(entry['scans'], 'scans')
        if not scans or not set(scans) <= set(SCANS) or len(set(scans)) != len(scans):
            raise ScanError('a reviewed finding must name the scans that report it')
        for path in (*shared, *array_value(entry['depends_on'], 'depends_on')):
            relative_source_path(path.removesuffix('/') if isinstance(path, str) else path)
    for unique in ([entry['id'] for entry in entries], [identity_key(entry) for entry in entries]):
        if len(set(unique)) != len(unique):
            raise ScanError('two reviewed findings are the same')
    return entries


def identity_key(identity):
    return json.dumps({key: identity[key] for key in ('rule', 'at', 'from')}, sort_keys=True)


def apply_reviews(records, record, category, root, reviewed):
    """Remove the reviewed findings. Each must be there exactly once."""
    expected = {identity_key(entry): entry for entry in read_reviews(record) if category in entry['scans']}
    blocked, seen = [], set()
    for rule, _, result, run, text in records:
        try:
            identity = finding_identity(rule, result, run, root)
        except ScanError as error:
            blocked.append(f'{text} (cannot be compared with the reviewed findings: {error})')
            continue
        key = identity_key(identity)
        if key not in expected or key in seen:
            blocked.append(f'{text} identity {key}')
            continue
        seen.add(key)
        reviewed.append(f'Security gate reviewed finding: {expected[key]["id"]}: {text} reason: {expected[key]["reason"]}')
    blocked += [f'reviewed finding {entry["id"]} is gone or has changed, so its review no longer applies'
                for key, entry in expected.items() if key not in seen]
    return blocked


def inspect_sarif(document, category, records=None):
    document = object_value(document, 'SARIF document')
    if document.get('version') != '2.1.0':
        raise ScanError('expected SARIF version 2.1.0')
    runs = array_value(document.get('runs'), 'runs')
    if not runs:
        raise ScanError('SARIF contains no analysis runs')
    findings = []
    matched = False
    for run in runs:
        run = object_value(run, 'run')
        tool = object_value(run.get('tool'), 'tool')
        driver = object_value(tool.get('driver'), 'driver')
        if driver.get('name') not in ('CodeQL', 'CodeQL command-line toolchain'):
            raise ScanError('expected CodeQL scan evidence')
        automation = object_value(run.get('automationDetails'), 'automationDetails')
        identifier = automation.get('id')
        if not isinstance(identifier, str) or not (identifier == category or identifier.startswith(category + '/')):
            raise ScanError(f'analysis category does not match {category}: {identifier}')
        matched = True
        invocations = array_value(run.get('invocations'), 'invocations')
        if not invocations:
            raise ScanError('CodeQL did not say whether it finished')
        for invocation in invocations:
            invocation = object_value(invocation, 'invocation')
            if invocation.get('executionSuccessful') is not True:
                raise ScanError('CodeQL reported an unsuccessful invocation')
            for notification in invocation.get('toolExecutionNotifications', []):
                if object_value(notification, 'notification').get('level') == 'error':
                    message = notification.get('message')
                    text = message.get('text') if isinstance(message, dict) else None
                    raise ScanError(f'CodeQL reported an execution error: {json.dumps(str(text)[:2000])}')
        extensions = array_value(tool.get('extensions', []), 'tool.extensions')
        components = [driver] + extensions
        rule_maps = []
        for component in components:
            component = object_value(component, 'tool component')
            rule_map = {}
            for rule in array_value(component.get('rules', []), 'component.rules'):
                rule = object_value(rule, 'rule')
                identifier = rule.get('id')
                if not isinstance(identifier, str) or not identifier or identifier in rule_map:
                    raise ScanError('rule IDs must be nonempty and unique within a component')
                rule_map[identifier] = rule
            rule_maps.append(rule_map)
        if not any(rule_maps):
            raise ScanError('CodeQL evidence contains no query rules')
        results = array_value(run.get('results'), 'results')
        for result in results:
            result = object_value(result, 'result')
            descriptor = object_value(result.get('rule', {}), 'result.rule')
            component_ref = object_value(descriptor.get('toolComponent', {}), 'rule.toolComponent')
            component_index = 0
            if component_ref:
                extension_index = component_ref.get('index')
                if type(extension_index) is not int or extension_index < 0 or extension_index >= len(extensions):
                    raise ScanError('result refers to an invalid tool extension')
                component_index = extension_index + 1
                for field in ('name', 'guid'):
                    if field in component_ref and component_ref[field] != components[component_index].get(field):
                        raise ScanError('tool extension identity and index disagree')
            rules = components[component_index].get('rules', [])
            rule_map = rule_maps[component_index]
            identifier = descriptor.get('id', result.get('ruleId'))
            if 'id' in descriptor and 'ruleId' in result and descriptor['id'] != result['ruleId']:
                raise ScanError('result rule identities disagree')
            rule = rule_map.get(identifier) if isinstance(identifier, str) else None
            index = descriptor.get('index', result.get('ruleIndex'))
            if index is not None:
                if type(index) is not int or index < 0 or index >= len(rules):
                    raise ScanError('result refers to an invalid rule index')
                indexed = rules[index]
                if identifier is not None and indexed['id'] != identifier:
                    raise ScanError('result rule ID and index disagree')
                rule = indexed
                identifier = rule['id']
            if rule is None:
                raise ScanError('result has no resolvable rule')
            properties = object_value(rule.get('properties', {}), 'rule.properties')
            security = properties.get('security-severity')
            tags = array_value(properties.get('tags', []), 'rule tags')
            if security is None and 'security' in tags:
                raise ScanError(f'security rule {identifier} has no security severity')
            if security is not None:
                try:
                    severity = float(security)
                except (TypeError, ValueError) as error:
                    raise ScanError(f'invalid severity for {identifier}') from error
                if isinstance(security, bool) or not math.isfinite(severity) or not 0 <= severity <= 10:
                    raise ScanError(f'invalid severity for {identifier}')
                if severity >= 7:
                    text = f'{identifier}: security severity {severity:g} {finding_context(result, run)}'
                    findings.append(text)
                    if records is not None:
                        records.append((identifier, severity, result, run, text))
            else:
                default = object_value(rule.get('defaultConfiguration', {}), 'defaultConfiguration')
                level = result.get('level', default.get('level', 'warning'))
                if level not in ('none', 'note', 'warning', 'error'):
                    raise ScanError(f'invalid result level for {identifier}')
                if level == 'error':
                    text = f'{identifier}: error-level finding {finding_context(result, run)}'
                    findings.append(text)
                    if records is not None:
                        records.append((identifier, None, result, run, text))
    if not matched:
        raise ScanError(f'missing expected analysis category {category}')
    return findings


def check_directory(directory, category, reviews=None, source_root=None, reviewed=None):
    paths = sorted(directory.glob('*.sarif'))
    if not paths:
        raise ScanError(f'no SARIF files found in {directory}')
    findings = []
    records = []
    for path in paths:
        findings.extend(inspect_sarif(read_json(path, f'SARIF from {path.name}'), category, records))
    if reviews is None:
        return findings
    if category not in SCANS or source_root is None or reviewed is None:
        raise ScanError('reviewed findings need a C++ scan, its source root and visible output')
    return apply_reviews(records, read_json(reviews, 'record of reviewed findings'), category, source_root.resolve(), reviewed)


def read_json(path, label):
    try:
        return json.loads(path.read_text(), object_pairs_hook=duplicate_checked_object)
    except (OSError, ValueError) as error:
        raise ScanError(f'cannot read valid {label}') from error


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--directory', type=Path, required=True)
    parser.add_argument('--category', required=True)
    parser.add_argument('--reviewed-findings', type=Path)
    parser.add_argument('--source-root', type=Path)
    args = parser.parse_args()
    reviewed = []
    try:
        findings = check_directory(args.directory, args.category, args.reviewed_findings, args.source_root, reviewed)
    except (ScanError, OSError) as error:
        print(f'Security gate failed: {error}', file=sys.stderr)
        return 1
    for line in reviewed:
        print(line)
    if findings:
        for finding in findings:
            print(f'Security gate blocked: {finding}', file=sys.stderr)
        return 1
    if reviewed:
        print(f'Security severity gate passed for {args.category} with the {len(reviewed)} reviewed findings shown above.')
    else:
        print(f'Security severity gate passed for {args.category}. Review lower-severity findings in code scanning.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
