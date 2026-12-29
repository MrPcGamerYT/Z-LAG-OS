"""Runner side of the VM test: publish progress and screenshots as check runs."""
import base64, io, json, os, socket, subprocess, time, urllib.request
from pathlib import Path
from PIL import Image

name = os.environ['VM_NAME']
base = Path(os.environ['VM_DIR'])
api = f"https://api.github.com/repos/{os.environ['GITHUB_REPOSITORY']}/check-runs"


def call(method, url, body):
    request = urllib.request.Request(url, json.dumps(body).encode(), method=method, headers={
        'Authorization': f"Bearer {os.environ['GH_TOKEN']}", 'Accept': 'application/vnd.github+json'})
    try:
        return json.load(urllib.request.urlopen(request, timeout=60))
    except OSError as error:
        print('check run:', error, flush=True)


def post(title, text):
    call('POST', api, {'name': title, 'head_sha': os.environ['GITHUB_SHA'], 'status': 'completed',
                       'conclusion': 'neutral', 'output': {'title': title, 'summary': 'VM test', 'text': text}})


def screen():
    try:
        with socket.socket(socket.AF_UNIX) as link:
            link.settimeout(30)
            link.connect(str(base / 'storage' / 'qmp.sock'))
            stream = link.makefile('rw')
            stream.readline()
            for command in ({'execute': 'qmp_capabilities'},
                            {'execute': 'screendump', 'arguments': {'filename': '/storage/screen.ppm'}}):
                stream.write(json.dumps(command) + '\n')
                stream.flush()
                while 'event' in json.loads(stream.readline()):
                    pass
        time.sleep(2)
        image = Image.open(base / 'storage' / 'screen.ppm').convert('RGB')
        image.thumbnail((640, 480))
        data = io.BytesIO()
        image.save(data, 'JPEG', quality=55)
        return base64.b64encode(data.getvalue()).decode()
    except (OSError, ValueError) as error:
        print('screen:', error, flush=True)
        return ''


def tail(path, lines):
    try:
        return '\n'.join(path.read_text(errors='replace').splitlines()[-lines:])
    except OSError:
        return ''


start = time.time()
beat = 0
progress = base / 'shared' / 'progress.log'
while time.time() - start < 320 * 60:
    time.sleep(240)
    beat += 1
    state = subprocess.run(['docker', 'inspect', '-f', '{{.State.Status}}', 'windows'], capture_output=True, text=True).stdout.strip()
    logs = subprocess.run(['docker', 'logs', '--tail', '8', 'windows'], capture_output=True, text=True)
    text = (f'minute {int((time.time() - start) / 60)}, container {state}\n{logs.stdout[-1500:]}{logs.stderr[-800:]}\n'
            f'---\n{tail(progress, 40)}')
    print(text, flush=True)
    picture = screen()
    post(f'vm|{name}|beat|{beat:03}', (text[-6000:] + '\n=====\n' + picture)[:65000])
    if '  DONE' in tail(progress, 5) or state != 'running':
        break

# Hand over every result file, in pieces.
for path in sorted((base / 'shared').glob('*')):
    if path.is_file() and path.suffix in ('.log', '.txt', '.jpg', '.csv', '.json'):
        raw = path.read_bytes()[-600_000:]
        encoded = base64.b64encode(raw).decode()
        for part in range(0, len(encoded), 60000):
            post(f'vmfile|{name}|{path.name}|{part // 60000}', encoded[part:part + 60000])
ok = '  DONE' in tail(progress, 5)
try:
    progress_text = (base / 'shared' / 'progress.log').read_text(errors='replace')
except OSError:
    progress_text = ''
# A completed VM is not enough: the security-specific policy check must have
# passed in both the keep and remove scenarios.
security_ok = 'CHECK securityNotificationPolicies = PASS' in progress_text
if not security_ok:
    print('security notification policy check missing or failed', flush=True)
dock_ok = ('CHECK dockIntegration = PASS' in progress_text and
           'CHECK dockUninstall = PASS' in progress_text)
if not dock_ok:
    print('dock installation/handoff/uninstall check missing or failed', flush=True)
# A VM is not debloat-verified until the post-playbook inventory and Start
# Menu capture both succeed. Remove scenarios must pass the complete requested
# package/marker gate on both Windows versions; keep scenarios still need the
# screenshot evidence.
screenshot_ok = 'CHECK startMenuScreenshot = CAPTURED' in progress_text
if not screenshot_ok:
    print('Start Menu screenshot check missing or failed', flush=True)
debloat_ok = True
if name in ('win10-remove', 'win11-remove'):
    debloat_ok = 'CHECK debloatRemoval = PASS' in progress_text
    if not debloat_ok:
        print(f'{name} complete debloat verification missing or failed', flush=True)
ok = ok and security_ok and dock_ok and screenshot_ok and debloat_ok
print('completed' if ok else 'did not complete', flush=True)
raise SystemExit(0 if ok else 1)
