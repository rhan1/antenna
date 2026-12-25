#!/bin/sh
# Runs an already-built app; never builds, installs, or accepts credentials.
# Usage: scripts/dev/live-region-gates.sh /path/to/Antenna.app quick|switches|soak
set -eu
exec python3 - "$@" <<'PY'
import copy, json, os, pathlib, re, statistics, subprocess, sys, tempfile, time, urllib.request, uuid

if len(sys.argv) != 3 or sys.argv[2] not in ('quick', 'switches', 'soak'):
    sys.exit('usage: live-region-gates.sh APP_PATH quick|switches|soak')
app = pathlib.Path(sys.argv[1]).resolve()
binary = app / 'Contents/MacOS/Antenna' if app.is_dir() else app
if not binary.is_file():
    sys.exit('app executable not found')
mode = sys.argv[2]
# Only the app opens this file. Its contents never enter this script or its arguments.
credentials_file = os.environ.get('ANTENNA_REGION_GATE_CREDENTIALS_FILE') or str(
    pathlib.Path.home() / 'Library/Application Support/Antenna/credentials.json')
# Optional isolated local-proxy configuration and catalog, containing no credentials.
fixture = os.environ.get('ANTENNA_REGION_GATE_FIXTURE')
custom_file = os.environ.get('ANTENNA_REGION_GATE_CUSTOM_FILE')
if fixture:
    fixture = pathlib.Path(fixture).resolve()
if custom_file or fixture:
    source = pathlib.Path(custom_file) if custom_file else fixture / 'region-settings.json'
    configuration = json.loads(source.read_text())
    def contains_credentials(value):
        if isinstance(value, dict):
            return any(key.lower() in ('username', 'password', 'credentials', 'authorization', 'proxy-authorization')
                or contains_credentials(item) for key, item in value.items())
        return isinstance(value, list) and any(contains_credentials(item) for item in value)
    if contains_credentials(configuration):
        sys.exit('custom configuration must not contain credentials')
    # Accept either Settings configuration or the CustomProxyProvider wire-row array.
    if isinstance(configuration, list):
        rows = []
        for row in configuration:
            cc = row['country'].upper()
            cc = 'GB' if cc == 'UK' else cc
            if row.get('credentialKey') not in (None, cc):
                sys.exit('custom credentialKey must be the normalized country')
            rows.append(dict(id=str(uuid.uuid4()), country=cc, host=row['host'],
                port=row.get('port', 443 if row.get('scheme') == 'https' else 8080),
                scheme=row.get('scheme', 'http'), usesCredentials=row.get('credentialKey') is not None))
        configuration = dict(provider='custom', routing=dict(activeProviderID='custom',
            defaultMode='whenBlocked', channelOverrides={}), customRows=rows,
            command=dict(connect='', restore='', timeout=20))
    if configuration.get('provider') != 'custom':
        sys.exit('local control must use Custom proxies')
else:
    configuration = {'provider': 'nord', 'routing': {'activeProviderID': 'nord',
        'defaultMode': 'whenBlocked', 'channelOverrides': {}}, 'customRows': [],
        'command': {'connect': '', 'restore': '', 'timeout': 20}}
control = bool(fixture or custom_file or os.environ.get('ANTENNA_REGION_GATE_CREDENTIALS_FILE'))
us_channel = 'CNNHeadlines.us@SD'
gb_channel = 'BBCNews.uk@UKHD'
direct_channel = 'bloomberg-us'

failed = False
def emit(gate, ok, **values):
    global failed
    ok = ok and not values.get('selfTestFailures')
    failed |= not ok
    print(json.dumps(dict(gate=gate, result='PASS' if ok else 'FAIL',
        control=control, **values), separators=(',', ':'), sort_keys=True), flush=True)

def country():
    try:
        with urllib.request.urlopen('https://ipinfo.io/country', timeout=8) as response:
            value = response.read(16).decode().strip()
        return value if re.fullmatch('[A-Z]{2}', value) else None
    except Exception:
        return None

def errors(values):
    # App errors may contain stream URLs; only numeric error codes leave this harness.
    return ['; '.join(re.findall(r'(?:CoreMediaErrorDomain|AVFoundationErrorDomain|NSURLErrorDomain|NSPOSIXErrorDomain|NSOSStatusErrorDomain) -?\d+', str(v)))
        or 'Playback failed (no numeric code)' for v in values]

with tempfile.TemporaryDirectory(prefix='antenna-region-gates-') as scratch:
    root = pathlib.Path(scratch)
    # Reuse only this script's isolated catalog cache across launches.
    cache = None
    def run(label, seconds, channel=None, off=False, extra=()):
        global cache
        directory = root / label
        directory.mkdir()
        config = copy.deepcopy(configuration)
        config['routing'].setdefault('channelOverrides', {}).update({
            gb_channel: 'always'})
        if off:
            config['provider'] = 'off'
            config['routing']['activeProviderID'] = None
            config['routing']['defaultMode'] = 'off'
        (directory / 'region-settings.json').write_text(json.dumps(config))
        if fixture:
            for filename in ('catalog.json', 'catalog-mpv.json'):
                (directory / filename).write_bytes((fixture / 'catalog.json').read_bytes())
        elif cache:
            for filename in ('catalog.json', 'catalog-mpv.json'):
                (directory / filename).write_bytes(cache)
        output = directory / 'result.json'
        args = [str(binary), '--self-test', str(seconds), '--muted', '--offscreen', '--frame', os.environ.get('ANTENNA_REGION_GATE_FRAME', '300,200,668,376'),
            '--data-dir', str(directory), '--defaults-suite', str(directory / 'defaults'), '--out', str(output),
            '--region-measure', '--credentials-file', credentials_file]
        if channel:
            args += ['--channel', channel]
        if fixture:
            fixture_catalog = fixture / ('off-catalog.json' if off and (fixture / 'off-catalog.json').exists() else 'catalog.json')
            args += ['--offline-catalog', '--region-fixture-catalog', str(fixture_catalog)]
        args += list(extra)
        start = time.monotonic()
        env = os.environ.copy()
        env['TMPDIR'] = str(directory)
        during = None
        process = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, env=env)
        next_heartbeat = start + 45
        try:
            while process.poll() is None:
                now = time.monotonic()
                if during is None and now - start >= (min(10, seconds / 2) if mode == 'switches' else seconds / 2):
                    during = country()
                if now >= next_heartbeat:
                    print('HEARTBEAT gate=' + label + ' elapsed=' + str(int(now - start)), file=sys.stderr, flush=True)
                    next_heartbeat = now + 45
                if now - start > seconds + 45:
                    process.terminate()
                    try: process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill(); process.wait()
                    return {'harnessError': 'App exceeded gate deadline'}, during
                time.sleep(0.25)
        finally:
            if process.poll() is None:
                process.terminate()
                try: process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill(); process.wait()
        # Exit 1 is the app's own verdict: its result still says what each gate measured.
        if process.returncode not in (0, 1) or not output.exists():
            return {'harnessError': 'App exited without a successful result', 'exitCode': process.returncode}, during
        try:
            result = json.loads(output.read_text())
        except Exception:
            return {'harnessError': 'App result is not valid JSON'}, during
        if process.returncode != 0 and not result.get('selfTestFailures'):
            return {'harnessError': 'App exited without a successful result', 'exitCode': process.returncode}, during
        for filename in ('catalog.json', 'catalog-mpv.json'):
            if not fixture and (directory / filename).exists():
                cache = (directory / filename).read_bytes()
                break
        return result, during

    before = country()
    observations = [before]
    def summary(d):
        keys = ('channel', 'route', 'routeCountry', 'routeSetupSeconds', 'playing', 'secondsAdvanced', 'muted',
            'relayRunning', 'relayBytes', 'relayRecoveries', 'unavailable', 'unavailableReason',
            'playerRestarted', 'channelNameMatched', 'measurementSeconds', 'totalSecondsAdvanced',
            'guideDockedAndPoppedOut', 'guideOpen',
            'stalls', 'stallSeconds', 'cpuSeconds', 'cpuPercent', 'meanRSSBytes', 'peakRSSBytes', 'harnessError',
            'selfTestFailures')
        result = {k: d[k] for k in keys if k in d}
        result['errors'] = errors(d.get('errors', []))
        return result
    def routed(d, cc, channel):
        return (d.get('route') == 'proxy' and d.get('routeCountry') in cc and d.get('playing') is True
            and d.get('muted') is True and d.get('channel') == channel)

    if mode == 'quick':
        gates = [('cnn-us', us_channel, 30, False, ()),
            ('bbc-gb', gb_channel, 30, False, ()),
            ('bloomberg-direct', direct_channel, 30, False, ()),
            ('provider-off', us_channel, 60, True, ()),
            ('guide-continuity', us_channel, 35, False, ('--open-guide', '--pop-out-at', '20'))]
        for label, channel, seconds, off, extra in gates:
            d, during = run(label, seconds, channel, off, extra + (('--expect-no-picture',) if off else ()))
            observations.append(during)
            if label == 'cnn-us': ok = routed(d, ('US',), us_channel) and d.get('secondsAdvanced', 0) >= 20
            elif label == 'bbc-gb': ok = routed(d, ('GB', 'UK'), gb_channel)
            elif label == 'bloomberg-direct': ok = d.get('route') == 'direct' and d.get('playing') is True and d.get('channel') == direct_channel
            elif off: ok = (d.get('channel') == us_channel and d.get('unavailable') is True and d.get('unavailableReason') == 'Not available in your region'
                and d.get('relayRunning') is False and d.get('relayBytes', 0) == 0)
            else: ok = routed(d, ('US',), us_channel) and d.get('playerRestarted') is False and d.get('guideOpen') is False and d.get('guideDockedAndPoppedOut') is True
            emit(label, ok, **summary(d))
    elif mode == 'switches':
        d, during = run('switches', 850, us_channel, extra=('--region-switches', '20'))
        observations.append(during or country())
        rows = d.get('switches', [])
        successes = 0
        timings = []
        for i, row in enumerate(rows):
            cc = 'US' if i % 2 == 0 else 'GB'
            ok = (row.get('playing') is True and row.get('route') == 'proxy' and row.get('routeCountry') == cc
                and row.get('retryCount', 0) <= 1)
            successes += ok
            if ok and isinstance(row.get('firstAdvancingFrameSeconds'), (int, float)):
                timings.append(row['firstAdvancingFrameSeconds'])
            safe = {k: row[k] for k in ('switch', 'country', 'route', 'routeCountry', 'playing', 'secondsAdvanced',
                'firstAdvancingFrameSeconds', 'routeSetupSeconds', 'relayBytes', 'retryCount') if k in row}
            emit('switch-' + str(i + 1), ok, **safe, errors=errors(row.get('errors', [])))
        # One failed switch is permitted by the aggregate requirement, also when it is the last one.
        failed = False
        d['selfTestFailures'] = [f for f in d.get('selfTestFailures', []) if f != 'no picture']
        emit('switches-total', len(rows) == 20 and successes >= 19 and d.get('muted') is True,
            attempts=len(rows), successes=successes, medianSeconds=statistics.median(timings) if timings else None,
            worstSeconds=max(timings) if timings else None, **summary(d))
    else:
        d, during = run('soak', 1800, us_channel)
        observations.append(during)
        emit('soak', routed(d, ('US',), us_channel) and d.get('totalSecondsAdvanced', 0) >= 1700, **summary(d))
    after = country()
    observations.append(after)
    emit('public-country', bool(before) and all(c == before for c in observations),
        before=before, during=observations[1:-1], after=after)
sys.exit(1 if failed else 0)
PY
