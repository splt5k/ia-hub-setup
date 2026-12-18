"""Backup e restauração da memória do IA-Hub para fora do disco do sistema.

O banco é copiado com a API de backup do SQLite (consistente com o daemon ligado) e verificado.
Ficam de fora o que se recria sozinho (modelos de embedding, tmp, snapshots) e o token do daemon.
"""
import argparse
import hashlib
import json
import shutil
import sqlite3
import sys
import time
from contextlib import closing
from pathlib import Path

from .client import ROOT, STATE

CONFIG = STATE / 'backup.json'
PREFIX = 'IA-Hub-backup-'
TREES = ['Memoria', 'contexto/projetos', 'regras', '.obsidian']
FILES = ['contexto/perfil.md']
IGNORE = shutil.ignore_patterns('.tmp-*', '*.tmp-*', 'workspace.json')


def load_config():
    try:
        return json.loads(CONFIG.read_text(encoding='utf-8-sig'))  # tolera BOM (PowerShell 5.1 grava com BOM)
    except (OSError, ValueError):
        return {}


def save_config(cfg):
    STATE.mkdir(parents=True, exist_ok=True)
    CONFIG.write_text(json.dumps(cfg, ensure_ascii=False, indent=2), encoding='utf-8')


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def integrity(db):
    with closing(sqlite3.connect(f'file:{Path(db).as_posix()}?mode=ro', uri=True)) as c:  # `with conn` não fecha: handle aberto bloqueia rename no Windows
        verdict = c.execute('PRAGMA integrity_check').fetchone()[0]
        records = c.execute('SELECT count(*) FROM records').fetchone()[0]
        vectors = c.execute("SELECT count(*) FROM records WHERE vector IS NOT NULL AND vector!=''").fetchone()[0]
    return verdict, records, vectors


def inside(path, parent):
    try:
        Path(path).resolve().relative_to(Path(parent).resolve())
        return True
    except ValueError:
        return False


def backup(dest=None, keep=None, root=ROOT):
    root = Path(root)
    cfg = load_config()
    dest = dest or cfg.get('dest')
    if not dest:
        raise SystemExit('Informe o destino: backup --dest <pasta> (fica salvo para os próximos).')
    dest = Path(dest).resolve()
    if inside(dest, root):
        raise SystemExit('O destino não pode ficar dentro do IA-Hub: um backup no mesmo lugar não protege.')
    keep = int(keep or cfg.get('keep') or 14)
    dest.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime('%Y%m%d-%H%M%S')
    final = dest / (PREFIX + stamp)
    work = dest / ('.tmp-' + PREFIX + stamp)
    shutil.rmtree(work, ignore_errors=True)
    (work / 'contexto' / '.memory').mkdir(parents=True)
    db_src = root / 'contexto' / '.memory' / 'memory.sqlite3'
    db_dst = work / 'contexto' / '.memory' / 'memory.sqlite3'
    try:
        src = sqlite3.connect(f'file:{db_src.as_posix()}?mode=ro', uri=True)
        dst = sqlite3.connect(db_dst)
        with dst:
            src.backup(dst)
        src.close()
        dst.close()
        verdict, records, vectors = integrity(db_dst)
        if verdict != 'ok':
            raise RuntimeError('Banco copiado falhou na verificação de integridade: ' + verdict)
        for rel in TREES:
            if (root / rel).is_dir():
                shutil.copytree(root / rel, work / rel, ignore=IGNORE)
        for rel in FILES:
            if (root / rel).is_file():
                (work / rel).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(root / rel, work / rel)
        manifest = {'created': time.strftime('%Y-%m-%dT%H:%M:%S'), 'source': str(root), 'records': records,
                    'vectors': vectors, 'db_sha256': sha256(db_dst), 'format': 1,
                    'files': sum(1 for p in work.rglob('*') if p.is_file())}
        (work / 'manifest.json').write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding='utf-8')
        work.rename(final)
    except BaseException:
        shutil.rmtree(work, ignore_errors=True)
        raise
    old = sorted(p for p in dest.iterdir() if p.is_dir() and p.name.startswith(PREFIX))
    for p in old[:-keep]:
        shutil.rmtree(p, ignore_errors=True)
    save_config({**cfg, 'dest': str(dest), 'keep': keep, 'last': time.time(), 'last_path': str(final)})
    return {'path': str(final), **manifest}


def restore(source, root=ROOT):
    source, root = Path(source).resolve(), Path(root).resolve()
    manifest_path = source / 'manifest.json'
    if not manifest_path.is_file():
        raise SystemExit('Pasta de backup inválida: manifest.json ausente.')
    manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
    db_src = source / 'contexto' / '.memory' / 'memory.sqlite3'
    if sha256(db_src) != manifest['db_sha256']:
        raise SystemExit('Backup corrompido: hash do banco não confere com o manifest.')
    verdict, records, _ = integrity(db_src)
    if verdict != 'ok' or records != manifest['records']:
        raise SystemExit(f'Backup corrompido: integridade={verdict}, registros={records}.')
    if root == Path(ROOT).resolve():
        try:
            from .client import request
            request('health', autostart=False)
            raise SystemExit('O serviço do IA-Hub está rodando. Feche-o (tarefa/daemon) antes de restaurar sobre a instalação ativa.')
        except SystemExit:
            raise
        except Exception:
            pass  # serviço parado: seguro continuar
    state = root / 'contexto' / '.memory'
    state.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime('%Y%m%d-%H%M%S')
    target = state / 'memory.sqlite3'
    kept = None
    if target.exists():
        kept = f'memory.sqlite3.antes-da-restauracao-{stamp}'
        shutil.move(str(target), str(state / kept))
    for extra in ('memory.sqlite3-wal', 'memory.sqlite3-shm'):
        leftover = state / extra
        if leftover.exists():
            shutil.move(str(leftover), str(state / f'{extra}.antes-da-restauracao-{stamp}'))
    shutil.copy2(db_src, target)
    for rel in TREES:
        if (source / rel).is_dir():
            shutil.copytree(source / rel, root / rel, dirs_exist_ok=True)
    for rel in FILES:
        if (source / rel).is_file():
            (root / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source / rel, root / rel)
    return {'restored_to': str(root), 'records': records, 'previous_db_kept_as': kept}


def main(argv=None):
    parser = argparse.ArgumentParser(prog='entry.py backup|restore')
    sub = parser.add_subparsers(dest='action', required=True)
    b = sub.add_parser('backup')
    b.add_argument('--dest')
    b.add_argument('--keep', type=int)
    r = sub.add_parser('restore')
    r.add_argument('source')
    r.add_argument('--root')
    args = parser.parse_args(argv if argv is not None else sys.argv[1:])
    result = backup(args.dest, args.keep) if args.action == 'backup' else restore(args.source, args.root or ROOT)
    print(json.dumps(result, ensure_ascii=False, indent=2))
