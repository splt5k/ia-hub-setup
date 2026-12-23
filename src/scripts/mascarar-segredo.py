"""Mascara um segredo nos registros locais, sem mudar o tamanho dos arquivos.

O segredo entra por stdin (ou pelo prompt oculto, num terminal), nunca por argumento.
Por padrão só conta; grava apenas com --aplicar. O valor não é impresso.
Confira a contagem antes: senha curta ou comum coincide com texto legítimo, e a troca não tem volta.
"""
import argparse
import getpass
import json
import os
import sqlite3
import sys
from pathlib import Path

MINIMO = 4  # abaixo disso a troca destruiria texto comum


def variantes(segredo):
    """Texto puro e as formas com escape de JSON (simples e duplo), da maior para a menor."""
    formas = {segredo}
    for ascii_ in (True, False):
        uma = json.dumps(segredo, ensure_ascii=ascii_)[1:-1]
        formas |= {uma, json.dumps(uma, ensure_ascii=ascii_)[1:-1]}
    return sorted(formas, key=len, reverse=True)


def mascarar_arquivo(caminho, formas, aplicar):
    """Sobrescreve só os bytes encontrados, para não perder linhas anexadas durante a execução."""
    total = 0
    with open(caminho, 'r+b' if aplicar else 'rb') as f:
        dados = f.read()
        for forma in formas:
            alvo = forma.encode('utf-8')
            mascara = b'*' * len(alvo)
            pos = dados.find(alvo)
            while pos != -1:
                if aplicar:
                    f.seek(pos)
                    f.write(mascara)
                total += 1
                pos = dados.find(alvo, pos + len(alvo))
            dados = dados.replace(alvo, mascara)
    return total


def mascarar_banco(caminho, formas, aplicar):
    """Trata texto e blobs; em blobs (conversas do Antigravity) a troca mantém o tamanho."""
    total = 0
    modo = 'rw' if aplicar else 'ro'
    con = sqlite3.connect(f'{caminho.resolve().as_uri()}?mode={modo}', uri=True, timeout=30)
    try:
        if aplicar:
            con.execute('PRAGMA secure_delete=ON')
        tabelas = con.execute("SELECT name, sql FROM sqlite_master WHERE type='table'").fetchall()
        fts = [n for n, s in tabelas if (s or '').upper().startswith('CREATE VIRTUAL TABLE')]
        sombras = {f'{n}_{sufixo}' for n in fts for sufixo in ('data', 'idx', 'content', 'docsize', 'config')}
        with con:
            for tabela, sql in tabelas:
                if tabela in sombras:
                    continue
                sem_rowid = 'WITHOUT ROWID' in (sql or '').upper()
                for coluna in [c[1] for c in con.execute(f'PRAGMA table_info("{tabela}")')]:
                    for forma in formas:
                        for valor in (forma, forma.encode('utf-8')):
                            tipo = 'text' if isinstance(valor, str) else 'blob'
                            filtro = f'typeof("{coluna}")=\'{tipo}\' AND instr("{coluna}",?)>0'
                            if not aplicar:
                                total += con.execute(
                                    f'SELECT count(*) FROM "{tabela}" WHERE {filtro}', (valor,)).fetchone()[0]
                                continue
                            if sem_rowid:
                                if tipo == 'text':
                                    total += con.execute(
                                        f'UPDATE "{tabela}" SET "{coluna}"=replace("{coluna}",?,?) WHERE {filtro}',
                                        (valor, '*' * len(valor), valor)).rowcount
                                continue
                            mascara = '*' * len(valor) if tipo == 'text' else b'*' * len(valor)
                            linhas = con.execute(
                                f'SELECT rowid, "{coluna}" FROM "{tabela}" WHERE {filtro}', (valor,)).fetchall()
                            for rowid, atual in linhas:
                                con.execute(f'UPDATE "{tabela}" SET "{coluna}"=? WHERE rowid=?',
                                            (atual.replace(valor, mascara), rowid))
                                total += 1
            if total and aplicar:
                for tabela in fts:  # remove os termos antigos do índice
                    con.execute(f'INSERT INTO "{tabela}"("{tabela}") VALUES(\'optimize\')')
        if total and aplicar:
            con.execute('VACUUM')
            con.execute('PRAGMA wal_checkpoint(TRUNCATE)')
    finally:
        con.close()
    return total


def alvos(home, hub, appdata):
    yield from (home / '.claude' / 'projects').rglob('*.jsonl')
    yield from (home / '.claude' / 'projects').rglob('memory/*.md')
    yield from (home / '.claude' / 'projects').rglob('tool-results/*.txt')
    yield home / '.claude' / 'history.jsonl'
    yield home / '.codex' / 'history.jsonl'
    yield from (home / '.codex' / 'sessions').rglob('*.jsonl')
    for produto in (home / '.gemini').glob('antigravity*'):
        for tipo in ('jsonl', 'json', 'txt', 'log'):
            yield from (produto / 'brain').rglob(f'*.{tipo}')
    yield home / '.bash_history'
    yield appdata / 'Microsoft/Windows/PowerShell/PSReadLine/ConsoleHost_history.txt'
    for pasta in ('Memoria', 'contexto/projetos'):
        yield from (hub / pasta).rglob('*.md')


def bancos(home, hub):
    yield hub / 'contexto/.memory/memory.sqlite3'
    yield from (home / '.codex').glob('*.sqlite')
    for produto in (home / '.gemini').glob('antigravity*'):
        yield from (produto / 'conversations').glob('*.db')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--home', type=Path, default=Path.home())
    p.add_argument('--hub', type=Path, default=Path(__file__).resolve().parent.parent)
    p.add_argument('--appdata', type=Path, default=Path(os.environ.get('APPDATA', Path.home())))
    p.add_argument('--aplicar', action='store_true', help='grava as máscaras; sem isto só conta')
    a = p.parse_args()

    if sys.stdin.isatty():
        segredo = getpass.getpass('Segredo a mascarar: ')
    else:
        segredo = sys.stdin.buffer.read().decode('utf-8-sig').rstrip('\r\n')
    if len(segredo) < MINIMO or '\n' in segredo:
        sys.exit(f'Informe uma única linha com pelo menos {MINIMO} caracteres.')

    formas = variantes(segredo)
    ocorrencias, falhas = 0, []
    for arquivo in alvos(a.home, a.hub, a.appdata):
        if not arquivo.is_file():
            continue
        try:
            ocorrencias += mascarar_arquivo(arquivo, formas, a.aplicar)
        except OSError as erro:
            falhas.append(f'{arquivo}: {erro.strerror}')

    linhas = 0
    for banco in bancos(a.home, a.hub):
        if not banco.is_file():
            continue
        try:
            linhas += mascarar_banco(banco, formas, a.aplicar)
        except sqlite3.Error as erro:
            falhas.append(f'{banco}: {erro}')

    estado = 'mascaradas' if a.aplicar else 'encontradas (nada gravado; use --aplicar)'
    print(f'Ocorrências {estado}: {ocorrencias} em arquivos, {linhas} em bancos.')
    if falhas:
        print('Não foi possível tratar:', *falhas, sep='\n  ')
        sys.exit(1)


if __name__ == '__main__':
    main()
