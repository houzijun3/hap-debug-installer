"""Build a reproducible, offline license reader from the target's locked dependencies."""
import argparse
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
RAW = ROOT / 'entry/src/main/resources/rawfile/licenses'
CATALOG = RAW / 'catalog.json'
ARCHIVE = ROOT / 'third_party/archive/licenses'
BIGINT = ROOT / 'third_party/num-bigint-dig'
APACHE = BIGINT / 'LICENSE-APACHE'
TARGET = 'aarch64-unknown-linux-ohos'


def packages():
    metadata = json.loads(subprocess.check_output([
        'cargo', 'metadata', '--manifest-path', ROOT / 'rust_signer/Cargo.toml',
        '--locked', '--offline', '--format-version', '1', '--filter-platform', TARGET
    ]))
    crates = {p['id']: p for p in metadata['packages']}
    graph = {n['id']: n for n in metadata['resolve']['nodes']}
    pending = [metadata['resolve']['root']]
    seen = set()
    while pending:
        key = pending.pop()
        if key in seen:
            continue
        seen.add(key)
        for dep in graph[key]['deps']:
            # Only follow target libraries, not tests, build dependencies or host macros.
            if any(k['kind'] is None for k in dep['dep_kinds']) and not any(
                    'proc-macro' in t['kind'] for t in crates[dep['pkg']]['targets']):
                pending.append(dep['pkg'])
    return sorted((crates[k] for k in seen), key=lambda p: (p['name'], p['version']))


def read(path):
    text = path.read_text(encoding='utf-8')
    if not text.strip():
        raise ValueError(f'Empty license: {path}')
    return text


def notices(pkg):
    folder = Path(pkg['manifest_path']).parent
    files = sorted((f for f in folder.iterdir() if f.is_file() and f.name.lower().startswith(
        ('license', 'licence', 'copyright', 'notice', 'copying', 'third_party_notices'))),
        key=lambda p: (p.name.lower().startswith('license-apache'), p.name))
    if not files:
        # These releases declare a choice in the README but ship no standalone
        # license. Include that declaration and the full Apache-2.0 option.
        if (pkg['name'], pkg['version']) not in {('cms', '0.2.3'), ('yasna', '0.5.2')}:
            raise ValueError(f"Missing notices: {pkg['name']} {pkg['version']}")
        declaration = read(folder / 'README.md').split('## License\n', 1)[1].split('\n##', 1)[0]
        if 'Apache' not in declaration or 'MIT' not in declaration:
            raise ValueError('License declaration changed')
        return [declaration.strip(), read(APACHE)]
    texts = [read(f) for f in files]
    if not any(len(text) > 500 for text in texts):
        raise ValueError(f"Incomplete notices: {pkg['name']}")
    return texts


def catalog():
    entries = []
    texts = {}

    def add(name, license_id, documents, version=''):
        indexes = [texts.setdefault(text, len(texts)) for text in documents]
        entries.append(dict(name=name, version=version, license=license_id, documents=indexes))

    crates = packages()
    by_name = {pkg['name']: pkg for pkg in crates}
    add('HAP调测安装器', 'AGPL-3.0-only', [read(ROOT.parent / 'LICENSE')])
    add('公开接口调用豁免', 'AGPL-3.0 §7', [read(ROOT.parent / 'ADDITIONAL-PERMISSIONS.md')])
    add('接入 SDK 与示例', 'MIT', [read(ROOT.parent / 'sdk/LICENSE')])
    add('QSStore', 'MIT', [read(ROOT.parent / 'LICENSE.QSStore')])
    add('Muka Rust HDC', 'MIT', [read(ROOT / 'hdc_transport/LICENSE.upstream')])
    signer = by_name['hapsigner']
    signer_docs = notices(signer)
    if read(ROOT / 'third_party/LICENSE.hapsigner') not in signer_docs:
        raise ValueError('Check vendored hapsigner license')
    add('hapsigner-rs', 'MIT', signer_docs + [read(APACHE)], signer['version'])
    add('libarchive', 'BSD', [read(ARCHIVE / 'libarchive-3.8.9-COPYING')], '3.8.9')
    add('bzip2', 'bzip2', [read(ARCHIVE / 'bzip2-1.0.8-LICENSE')], '1.0.8')
    add('liblzma (XZ Utils)', '0BSD', [read(ARCHIVE / 'xz-5.8.4-COPYING.0BSD'),
                                     read(ARCHIVE / 'xz-5.8.4-COPYING')], '5.8.4')
    add('Octicons', 'MIT', [read(RAW / 'octicons.txt')])
    add('Mesh Gradient Generator', 'MIT', [read(RAW / 'mesh-gradient-generator.txt')])
    for pkg in crates:
        name = pkg['name']
        if name in {'qingqi_signer_bridge', 'hdc-protocol', 'qingqi-hdc-transport', 'hapsigner'}:
            continue  # first-party bridge, HDC modules and signer covered above
        docs = notices(pkg)
        folder = Path(pkg['manifest_path']).parent
        if name == 'libusb1-sys':
            add('libusb', 'LGPL-2.1-or-later', [read(folder / 'libusb/COPYING')])
        if name == 'tracing-core':
            add('spin (tracing-core)', 'MIT', [read(folder / 'src/spin/LICENSE')])
        add(name, pkg['license'].replace('/', ' OR '), docs, pkg['version'])
    return {'entries': entries, 'texts': list(texts)}


def verify_catalog(archive):
    data = archive.read('resources/rawfile/licenses/catalog.json')
    if data != CATALOG.read_bytes() or json.loads(data) != catalog():
        raise ValueError('Stale license catalog. Run python tools/license_catalog.py --write and rebuild.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write', action='store_true')
    args = parser.parse_args()
    result = catalog()
    if args.write:
        CATALOG.write_bytes((json.dumps(result, ensure_ascii=False, indent=2) + '\n').encode())
    elif not CATALOG.exists() or json.loads(CATALOG.read_bytes()) != result:
        raise SystemExit('Stale license catalog. Run with --write.')
    print(f"{len(result['entries'])} entries, {len(result['texts'])} distinct notices")
