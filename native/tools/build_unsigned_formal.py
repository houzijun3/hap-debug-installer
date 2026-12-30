"""Build or verify a local unsigned HAP without changing its product identity."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import zipfile

from license_catalog import verify_catalog
from verify_release_hap import verify_release
from verify_unsigned_hap import verify_unsigned

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verify-existing', action='store_true')
    args = parser.parse_args()
    app = json.loads((ROOT / 'AppScope/app.json5').read_text(encoding='utf-8'))['app']
    if app['bundleName'] != 'io.github.houzijun3.hapdebuginstaller':
        raise ValueError('Unexpected bundle')
    if not args.verify_existing:
        tools = Path(os.environ['DEVECO_STUDIO_HOME']) / 'tools'
        node = tools / 'node' / ('node.exe' if os.name == 'nt' else 'node')
        subprocess.run([node, tools / 'hvigor/bin/hvigorw.js', 'assembleHap', '-p', 'product=default',
                        '-p', 'buildMode=release', '--no-daemon'], cwd=ROOT, check=True)
    hap = ROOT / 'entry/build/default/outputs/default/entry-default-unsigned.hap'
    verify_unsigned(hap)
    result = verify_release(hap)
    with zipfile.ZipFile(hap) as archive:
        verify_catalog(archive)
        manifest = json.loads(archive.read('module.json'))
        if any(manifest['app'][key] != app[key] for key in ('bundleName', 'versionName', 'versionCode')):
            raise ValueError('Release identity mismatch')
        module = manifest['module']
        if set(module['deviceTypes']) != {'phone', 'tablet', '2in1'}:
            raise ValueError('Unexpected device types')
        if {a['name'] for a in module['abilities']} != {'EntryAbility', 'InstallAbility'}:
            raise ValueError('Unexpected abilities')
        # A qualified resource overrides the shared startup icon in dark mode.
        icons = {name for name in archive.namelist() if name.startswith('resources/') and
                 Path(name).stem in {'app_icon', 'start_window_icon'}}
        expected = {'resources/base/media/app_icon.svg', 'resources/base/media/start_window_icon.svg'}
        if icons != expected or any(archive.read(name) != (ROOT / 'entry/src/main' / name).read_bytes()
                                    for name in expected):
            raise ValueError('Unexpected launcher or startup icon override')
        if any(a.get('startWindowIcon') != '$media:start_window_icon' for a in module['abilities']):
            raise ValueError('Unexpected startup icon reference')
        workers = module.get('extensionAbilities', [])
        if len(workers) != 1 or workers[0]['name'] != 'UpdateWorker' or workers[0]['exported']:
            raise ValueError('Unexpected update worker')
        if {a['name'] for a in module['requestPermissions']} != {'ohos.permission.' + name for name in
                ('INTERNET','GET_NETWORK_INFO','KEEP_BACKGROUND_RUNNING','GET_BUNDLE_INFO')}:
            raise ValueError('Unexpected permissions')
        if any(name.lower().endswith(('.p12','.pem','.p7b','.key','.crt','.cer','.jks','.pfx','.env'))
               for name in archive.namelist()):
            raise ValueError('Private configuration in HAP')
    out = ROOT.parent / 'dist' / app['versionName']
    out.mkdir(exist_ok=True, parents=True)
    name = 'hap-debug-installer-' + app['versionName'] + '-unsigned.hap'
    shutil.copyfile(hap, out / name)
    (out / 'SHA256SUMS').write_bytes((result['sha256'] + '  ' + name + '\n').encode())
    shutil.copyfile(ROOT.parent / 'USAGE.md', out / 'USAGE.md')
    shutil.copyfile(ROOT.parent / 'INTEGRATION.md', out / 'INTEGRATION.md')
    print(out, result)


if __name__ == '__main__':
    main()
