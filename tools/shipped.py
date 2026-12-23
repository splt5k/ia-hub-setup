"""Acrescenta ao catálogo as versões atuais (e, com --history, as do git) das regras distribuídas.

Uso, depois de editar regras, agentes ou modelos:
    python tools/shipped.py
O catálogo só cresce: tirar um hash faria quem tem aquela versão parar de ser atualizado.
"""
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / 'src'
FOLDERS = ('regras', 'claude', 'modelos', 'opencode', 'chatgpt')
sys.path.insert(0, str(SRC / 'scripts'))
from setup_ui.shipped import CATALOG, digest, load  # noqa: E402


def current():
    for folder in FOLDERS:
        for path in sorted((SRC / folder).rglob('*')):
            if path.is_file():
                yield path.relative_to(SRC).as_posix(), path.read_bytes()


def git(*args):
    return subprocess.run(['git', '-C', str(ROOT), *args], capture_output=True, check=True).stdout


def history():
    """Inclui o leiaute antigo, sem o prefixo src/."""
    for commit in git('rev-list', '--all').decode().split():
        for line in git('ls-tree', '-r', commit).decode('utf-8').splitlines():
            meta, path = line.split('\t', 1)
            name = path.removeprefix('src/')
            if name.split('/')[0] in FOLDERS:
                yield name, meta.split()[2]


def main():
    known = {name: set(hashes) for name, hashes in load().items()} if CATALOG.exists() else {}
    if '--history' in sys.argv:
        blobs = {}
        for name, blob in history():
            if blob not in blobs:
                blobs[blob] = digest(git('cat-file', 'blob', blob))
            known.setdefault(name, set()).add(blobs[blob])
    for name, data in current():
        known.setdefault(name, set()).add(digest(data))
    text = json.dumps({name: sorted(known[name]) for name in sorted(known)}, indent=1) + '\n'
    CATALOG.write_bytes(text.encode('utf-8'))
    print(f'{CATALOG.name}: {len(known)} arquivos, {sum(map(len, known.values()))} versões.')


if __name__ == '__main__':
    main()
