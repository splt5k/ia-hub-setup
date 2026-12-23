"""Dynamic model discovery for Claude, Codex and Antigravity with safe fallbacks."""
import json
import re
import shutil
import subprocess
from pathlib import Path

DEFAULT_CLAUDE = [('haiku', 'low'), ('sonnet', 'medium'), ('sonnet', 'high')]
DEFAULT_CODEX_SOL = 'gpt-6.2-sol'
DEFAULT_CODEX_ASTRA = 'gpt-6.2-astra'
DEFAULT_AGY_FLASH = ('gemini-3.8-flash-low', 'gemini-3.8-flash-medium', 'gemini-3.8-flash-high')
DEFAULT_AGY_MAIN = 'gemini-helium-medium'


def resolve_claude_models():
    """Claude Code accepts versionless aliases (haiku, sonnet, opus)."""
    return {
        'tiers': list(DEFAULT_CLAUDE),
        'default': 'sonnet',
        'advisor': 'opus',
        'subagent': 'haiku',
    }


def resolve_codex_models(home=None):
    """Read ~/.codex/models_cache.json ordered by priority to avoid hardcoded versions."""
    cache = Path(home or Path.home()) / '.codex' / 'models_cache.json'
    sol = DEFAULT_CODEX_SOL
    astra = DEFAULT_CODEX_ASTRA
    if cache.exists():
        try:
            data = json.loads(cache.read_text(encoding='utf-8-sig'))
            visible = [
                m for m in data.get('models', [])
                if isinstance(m, dict) and m.get('slug') and m.get('visibility', 'list') == 'list'
            ]
            visible.sort(key=lambda m: m.get('priority', 9999))
            sol = next((m['slug'] for m in visible if '-sol' in m['slug']), sol)
            astra = next((m['slug'] for m in visible if '-astra' in m['slug']), astra)
        except (OSError, ValueError, TypeError):
            pass
    return {
        'default': sol,
        'heavy': astra,
        'tiers': [(sol, 'low'), (sol, 'medium'), (astra, 'high')],
        'profiles': {
            'rapido': {'model': sol, 'model_reasoning_effort': 'low'},
            'pesado': {'model': astra, 'model_reasoning_effort': 'high'},
        },
    }


def parse_agy_models_output(text):
    """Parse `agy models` tab/whitespace output into model slugs."""
    slugs = []
    for line in str(text).splitlines():
        line = line.strip()
        if not line or line.lower().startswith('fetching '):
            continue
        slug = re.split(r'\s+', line, maxsplit=1)[0]
        if re.fullmatch(r'[a-z0-9][a-z0-9._-]+', slug):
            slugs.append(slug)
    return slugs


def resolve_agy_models(agy_exe=None, discover=True):
    """Discover Antigravity models via `agy models` when available, else use fallbacks."""
    slugs = []
    if discover:
        exe = agy_exe or shutil.which('agy')
        if exe:
            try:
                res = subprocess.run([exe, 'models'], capture_output=True, text=True, timeout=6)
                if res.returncode == 0:
                    slugs = parse_agy_models_output(res.stdout)
            except (OSError, subprocess.SubprocessError):
                pass
    main = next((s for s in slugs if 'helium' in s and s.endswith('-medium')), None)
    if not main:
        main = next((s for s in slugs if 'helium' in s), None)
    if not main:
        main = next((s for s in slugs if 'hydrogen' in s and s.endswith('-medium')), None)
    if not main:
        main = next((s for s in slugs if 'hydrogen' in s), DEFAULT_AGY_MAIN)
    flash_low = next((s for s in slugs if 'flash' in s and s.endswith('-low')), DEFAULT_AGY_FLASH[0])
    flash_med = next((s for s in slugs if 'flash' in s and s.endswith('-medium')), DEFAULT_AGY_FLASH[1])
    return {
        'default': main,
        'tiers': [(flash_low, 'low'), (flash_med, 'medium'), (main, 'high')],
    }


def resolve_all(home=None, discover_agy=False):
    """Return resolved models for all managed clients."""
    claude = resolve_claude_models()
    codex = resolve_codex_models(home)
    agy = resolve_agy_models(discover=discover_agy)
    return {
        'claude': claude,
        'codex': codex,
        'agy': agy,
    }
