"""Backup e restauração da memória do IA-Hub para fora do disco do sistema.

O banco é copiado com a API de backup do SQLite (consistente com o daemon ligado) e verificado.
Ficam de fora o que se recria sozinho (modelos de embedding, tmp, snapshots) e o token do daemon.
"""
import argparse
import hashlib
import json
import re
import shutil
import sqlite3
import sys
import time
from contextlib import closing
from pathlib import Path

from .client import ROOT, STATE

CONFIG = STATE / 'backup.json'
PREFIX = 'IA-Hub-backup-'
# unused-nodes: notas arquivadas por falta de uso. Sem elas o daemon novo julga os nós "perdidos", marca todos os registros como sujos
# e reprojeta tudo a cada ciclo com o lock global preso (health e hooks estouram o tempo).
TREES = ['Memoria', 'contexto/projetos', 'contexto/.memory/unused-nodes', 'regras', '.obsidian']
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


FTS_LINE = re.compile(r'text_search|fts5|inverted index', re.I)


def classify_integrity(lines):
    if lines == ['ok']:
        return 'ok'
    if lines and all(FTS_LINE.search(line) for line in lines):
        return 'fts_only'
    return '; '.join(lines[:3]) or 'sem resposta do integrity_check'


def integrity(db):
    """('ok' | 'fts_only' | <mensagem>, registros, vetores). 'fts_only': só o índice de busca textual está
    corrompido; ele é derivado dos registros e se reconstrói com `repair-fts`, então não impede backup."""
    with closing(sqlite3.connect(f'file:{Path(db).as_posix()}?mode=ro', uri=True)) as c:  # `with conn` não fecha: handle aberto bloqueia rename no Windows
        try:
            lines = [r[0] for r in c.execute('PRAGMA integrity_check')]
        except sqlite3.DatabaseError as exc:
            if not FTS_LINE.search(str(exc)):
                raise
            # SQLite 3.45+ pode abortar PRAGMA integrity_check ao abrir o índice FTS5 corrompido.
            # Verifica cada tabela real (não-FTS) individualmente antes de classificar como fts_only.
            tables = [r[0] for r in c.execute(
                "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'text_search%'"
            )]
            non_fts_errors = []
            for table in tables:
                safe_name = table.replace('"', '""')
                res = [r[0] for r in c.execute(f'PRAGMA integrity_check("{safe_name}")')]
                if res != ['ok']:
                    non_fts_errors.extend(res)
            lines = non_fts_errors if non_fts_errors else [str(exc)]
        records = c.execute('SELECT count(*) FROM records').fetchone()[0]
        vectors = c.execute("SELECT count(*) FROM records WHERE vector IS NOT NULL AND vector!=''").fetchone()[0]
    return classify_integrity(lines), records, vectors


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
        if verdict not in ('ok', 'fts_only'):
            raise RuntimeError('Banco copiado falhou na verificação de integridade: ' + verdict)
        for rel in TREES:
            if (root / rel).is_dir():
                shutil.copytree(root / rel, work / rel, ignore=IGNORE)
        for rel in FILES:
            if (root / rel).is_file():
                (work / rel).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(root / rel, work / rel)
        manifest = {'created': time.strftime('%Y-%m-%dT%H:%M:%S'), 'source': str(root), 'records': records,
                    'vectors': vectors, 'db_sha256': sha256(db_dst), 'format': 1, 'integrity': verdict,
                    'warnings': ['Índice de busca textual (FTS) corrompido no banco de origem; rode `entry.py repair-fts`.'] if verdict == 'fts_only' else [],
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
    if verdict not in ('ok', 'fts_only') or records != manifest['records'] or verdict != manifest.get('integrity', 'ok'):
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


def repair_fts(root=ROOT):
    """Reconstrói o índice de busca textual a partir dos registros (que não são tocados), com cópia de segurança antes."""
    db = Path(root) / 'contexto' / '.memory' / 'memory.sqlite3'
    if not db.is_file():
        raise SystemExit('Banco não encontrado: ' + str(db))
    before, records, _ = integrity(db)
    if before == 'ok':
        return {'repaired': False, 'reason': 'índice íntegro; nada a fazer', 'records': records}
    if before != 'fts_only':
        raise SystemExit('Há corrupção além do índice FTS (' + before + '). Não é seguro reconstruir sozinho: restaure um backup.')
    safety = db.with_name('memory.sqlite3.antes-reparo-fts-' + time.strftime('%Y%m%d-%H%M%S'))
    src = sqlite3.connect(f'file:{db.as_posix()}?mode=ro', uri=True)
    dst = sqlite3.connect(safety)
    with dst:
        src.backup(dst)
    src.close()
    dst.close()
    with closing(sqlite3.connect(db, timeout=60)) as c:
        try:
            c.execute("INSERT INTO text_search(text_search) VALUES('rebuild')")
        except sqlite3.DatabaseError:
            # SQLite 3.45+ pode falhar no construtor FTS5 antes do rebuild: recria e repopula a partir de records.
            row_ddl = c.execute("SELECT sql FROM sqlite_master WHERE type='table' AND name='text_search'").fetchone()
            ddl = row_ddl[0] if row_ddl and row_ddl[0] else (
                "CREATE VIRTUAL TABLE text_search USING fts5(id UNINDEXED,title,content,tags,tokenize='unicode61 remove_diacritics 2')"
            )
            try:
                c.execute('DROP TABLE IF EXISTS text_search')
            except sqlite3.DatabaseError:
                # Se o construtor FTS5 impedir até o DROP TABLE, remove só os metadados e tabelas-sombra do FTS5.
                c.execute('PRAGMA writable_schema = ON')
                try:
                    for shadow in ('text_search_data', 'text_search_idx', 'text_search_docsize', 'text_search_content', 'text_search_config'):
                        c.execute(f'DROP TABLE IF EXISTS "{shadow}"')
                    c.execute("DELETE FROM sqlite_master WHERE name = 'text_search' OR name LIKE 'text_search\\_%' ESCAPE '\\'")
                finally:
                    c.execute('PRAGMA writable_schema = OFF')
                c.commit()
                c.close()
                c_new = sqlite3.connect(db, timeout=60)
                try:
                    c_new.execute(ddl)
                    for row in c_new.execute('SELECT id, title, content, tags FROM records').fetchall():
                        try:
                            tags_text = ' '.join(json.loads(row[3] or '[]'))
                        except (ValueError, TypeError):
                            tags_text = str(row[3] or '')
                        c_new.execute('INSERT INTO text_search VALUES (?,?,?,?)', (row[0], row[1], row[2], tags_text))
                    c_new.commit()
                finally:
                    c_new.close()
                after, records_after, _ = integrity(db)
                if after != 'ok' or records_after != records:
                    raise SystemExit(f'Reparo não confirmado (integridade={after}, registros {records}->{records_after}). Cópia de segurança: {safety}')
                return {'repaired': True, 'records': records_after, 'safety_copy': str(safety)}
            c.execute(ddl)
            for row in c.execute('SELECT id, title, content, tags FROM records').fetchall():
                try:
                    tags_text = ' '.join(json.loads(row[3] or '[]'))
                except (ValueError, TypeError):
                    tags_text = str(row[3] or '')
                c.execute('INSERT INTO text_search VALUES (?,?,?,?)', (row[0], row[1], row[2], tags_text))
        c.commit()
    after, records_after, _ = integrity(db)
    if after != 'ok' or records_after != records:
        raise SystemExit(f'Reparo não confirmado (integridade={after}, registros {records}->{records_after}). Cópia de segurança: {safety}')
    return {'repaired': True, 'records': records_after, 'safety_copy': str(safety)}


def main(argv=None):
    parser = argparse.ArgumentParser(prog='entry.py backup|restore')
    sub = parser.add_subparsers(dest='action', required=True)
    b = sub.add_parser('backup')
    b.add_argument('--dest')
    b.add_argument('--keep', type=int)
    r = sub.add_parser('restore')
    r.add_argument('source')
    r.add_argument('--root')
    sub.add_parser('repair-fts')
    args = parser.parse_args(argv if argv is not None else sys.argv[1:])
    if args.action == 'backup':
        result = backup(args.dest, args.keep)
    elif args.action == 'restore':
        result = restore(args.source, args.root or ROOT)
    else:
        result = repair_fts()
    print(json.dumps(result, ensure_ascii=False, indent=2))
