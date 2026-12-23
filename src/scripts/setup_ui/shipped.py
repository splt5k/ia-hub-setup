"""Distingue um arquivo que o usuário nunca editou (pode atualizar) de um personalizado.

shipped.json guarda o hash de toda versão já distribuída; é mantido por tools/shipped.py.
"""
import hashlib
import json
from pathlib import Path

CATALOG = Path(__file__).with_name('shipped.json')


def digest(data):
    """Ignora BOM e tipo de quebra de linha, que mudam sem o usuário editar o conteúdo."""
    return hashlib.sha256(data.removeprefix(b'\xef\xbb\xbf').replace(b'\r\n', b'\n')).hexdigest()


def load(catalog=CATALOG):
    return json.loads(catalog.read_text(encoding='utf-8'))


def is_untouched(name, data, known):
    return digest(data) in known.get(name, ())
