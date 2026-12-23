"""Testes automatizados do instalador Windows/Linux, portable e UI de setup.

Rodar: python -m unittest discover -s tests -v
Nenhum teste altera a máquina real do usuário (tudo isolado em temp dir ou mocks).
"""
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[1]
SRC = REPO / 'src'
sys.path.insert(0, str(SRC / 'scripts'))


def _find_powershell():
    return shutil.which('powershell.exe') or shutil.which('powershell') or shutil.which('pwsh')


def _run_ps(script, env=None, timeout=30):
    shell = _find_powershell()
    return subprocess.run(
        [shell, '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', script],
        capture_output=True,
        text=True,
        encoding='utf-8',
        errors='replace',
        env=env,
        timeout=timeout,
    )


class PowerShellStaticChecks(unittest.TestCase):
    def _all_ps1(self):
        return sorted(list((SRC).rglob('*.ps1')) + list((REPO / 'tools' / 'templates').rglob('*.ps1')))

    def test_no_threadpool_event_handler_regression(self):
        forbidden = ('DataReceivedEventHandler', 'add_OutputDataReceived', 'add_ErrorDataReceived')
        for path in self._all_ps1():
            text = path.read_text(encoding='utf-8-sig')
            for token in forbidden:
                self.assertNotIn(token, text, f'{path}: contém {token}, que derruba o PowerShell 5.1 com exit code 2')

    @unittest.skipUnless(_find_powershell(), 'PowerShell ausente')
    def test_all_ps1_files_parse_cleanly(self):
        for path in self._all_ps1():
            cmd = (
                "$e=$null; $null=[System.Management.Automation.Language.Parser]::ParseFile("
                f"'{str(path).replace(chr(39), chr(39)*2)}',[ref]$null,[ref]$e); "
                "if($e.Count){$e | ForEach-Object { $_.Message }; exit 1}; exit 0"
            )
            r = _run_ps(cmd)
            self.assertEqual(r.returncode, 0, f'Erro de sintaxe em {path}:\n{r.stdout}\n{r.stderr}')


@unittest.skipUnless(os.name == 'nt' and _find_powershell(), 'Requer Windows + PowerShell')
class BootstrapPowerShellTests(unittest.TestCase):
    BOOTSTRAP = str(SRC / 'scripts' / 'bootstrap.ps1')

    def _run_bootstrap(self, body, timeout=30, env=None):
        prefix = f"$ErrorActionPreference='Stop'; . '{self.BOOTSTRAP}';\n"
        return _run_ps(prefix + body, env=env, timeout=timeout)

    def test_invoke_hub_process_captures_multiline_stdout_and_stderr(self):
        script = (
            "$code = Invoke-HubProcess 'cmd.exe' @('/c', 'echo linha1 & echo linha2 & echo erro1 1>&2 & echo erro2 1>&2') 15; "
            "Write-Host \"CODE=$code\""
        )
        r = self._run_bootstrap(script)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn('linha1', r.stdout)
        self.assertIn('linha2', r.stdout)
        self.assertIn('erro1', r.stdout)
        self.assertIn('erro2', r.stdout)
        self.assertIn('CODE=0', r.stdout)

    def test_invoke_hub_process_returns_nonzero_exit_code(self):
        r = self._run_bootstrap("$code = Invoke-HubProcess 'cmd.exe' @('/c', 'exit /b 42') 15; Write-Host \"CODE=$code\"")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn('CODE=42', r.stdout)

    def test_invoke_hub_process_timeout_kills_process_and_throws(self):
        script = (
            "try { $null = Invoke-HubProcess 'powershell.exe' @('-NoProfile','-Command','Start-Sleep -Seconds 30') 2; "
            "Write-Host 'NAO_TIMEOUT' } catch { Write-Host ('TIMEOUT_OK:' + $_.Exception.Message) }"
        )
        r = self._run_bootstrap(script, timeout=20)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn('TIMEOUT_OK:', r.stdout)
        self.assertNotIn('NAO_TIMEOUT', r.stdout)

    def test_invoke_hub_process_does_not_hang_when_grandchild_inherits_stdout(self):
        with tempfile.TemporaryDirectory() as td:
            pid_file = Path(td) / 'child.pid'
            py = sys.executable.replace("'", "''")
            pf = str(pid_file).replace("'", "''")
            child_script = (
                f"import subprocess, sys; "
                f"p = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(20)']); "
                f"open(r'{pid_file}', 'w').write(str(p.pid)); "
                f"print('PAI_OK', flush=True)"
            )
            script = (
                f"$code = Invoke-HubProcess '{py}' @('-c', \"{child_script}\") 15; "
                "Write-Host \"CODE=$code\""
            )
            try:
                r = self._run_bootstrap(script, timeout=15)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                self.assertIn('PAI_OK', r.stdout)
                self.assertIn('CODE=0', r.stdout)
            finally:
                if pid_file.exists():
                    try:
                        pid = int(pid_file.read_text(encoding='utf-8').strip())
                        subprocess.run(['taskkill.exe', '/PID', str(pid), '/T', '/F'], capture_output=True)
                    except Exception:
                        pass

    def test_invoke_hub_process_preserves_spaces_and_quotes_in_args(self):
        py = sys.executable.replace("'", "''")
        script = (
            f"$code = Invoke-HubProcess '{py}' @('-c', 'import sys; print(repr(sys.argv[1:]))', 'com espaco', 'a\"b') 15; "
            "Write-Host \"CODE=$code\""
        )
        r = self._run_bootstrap(script)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("['com espaco', 'a\"b']", r.stdout)
        self.assertIn('CODE=0', r.stdout)

    def test_find_hub_winget_survives_stderr_and_nonzero_exit(self):
        with tempfile.TemporaryDirectory() as td:
            fake = Path(td) / 'winget.cmd'
            fake.write_text('@echo off\r\necho falha simulada 1>&2\r\nexit /b 1\r\n', encoding='utf-8')
            fake_escaped = str(fake).replace("'", "''")
            script = (
                "function Update-HubPath {}; "
                f"function Get-Command {{ param($Name, $ErrorAction) if ($Name -eq 'winget.exe') {{ return [pscustomobject]@{{ Source = '{fake_escaped}' }} }} }}; "
                "$ok = Find-HubWinget; Write-Host \"OK=$ok\""
            )
            r = self._run_bootstrap(script)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertIn('OK=False', r.stdout)

    def test_ensure_hub_package_states_and_messages(self):
        script = (
            "$r1 = Ensure-HubPackage 'AppPresente' 'x' { $true } 'winget' { throw 'nao deveria rodar' }; "
            "$r2 = Ensure-HubPackage 'AppFalha' 'x' { $false } 'winget' { throw 'erro simulado' }; "
            "$script:inst = $false; "
            "$r3 = Ensure-HubPackage 'AppOk' 'x' { $script:inst } 'winget' { $script:inst = $true }; "
            "Write-Host ('JSON=' + (@($r1,$r2,$r3) | ConvertTo-Json -Compress))"
        )
        r = self._run_bootstrap(script)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn('AVISO: Falha ao instalar AppFalha (erro simulado). Continuando...', r.stdout)
        self.assertIn('OK: AppOk instalado.', r.stdout)
        json_line = [ln for ln in r.stdout.splitlines() if ln.startswith('JSON=')][0]
        data = json.loads(json_line[5:])
        self.assertEqual([d['state'] for d in data], ['present', 'failed', 'installed'])

    def test_install_hub_package_accepts_ok_codes_and_falls_back_without_scope_user(self):
        script = (
            "function Ensure-HubWinget {}; "
            "$global:calls = @(); "
            "function Invoke-HubProcess($exe, $argList, $timeoutSec) { "
            "  $global:calls += ($argList -join ' '); "
            "  if ($global:calls.Count -eq 1) { return -1978335216 }; "
            "  return $global:ret "
            "}; "
            "$global:ret = 0; Install-HubPackage 'Pkg.Test' 'winget'; "
            "if ($global:calls.Count -ne 2) { throw 'fallback nao executou' }; "
            "if ($global:calls[0] -notmatch '--scope user') { throw '1a tentativa sem scope user' }; "
            "if ($global:calls[1] -match '--scope user') { throw '2a tentativa com scope user' }; "
            "foreach ($c in @(0, -1978335189, -1978335187, 3010)) { "
            "  $global:calls = @('a'); $global:ret = $c; Install-HubPackage 'Pkg.Ok' 'winget' "
            "}; "
            "Write-Host 'ALL_OK'"
        )
        r = self._run_bootstrap(script)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn('ALL_OK', r.stdout)


class PortableAndWorkerEnvironmentTests(unittest.TestCase):
    def test_worker_environment_ignores_locked_temp_dir_on_exit(self):
        from setup_ui import portable
        with tempfile.TemporaryDirectory() as root_td:
            root = Path(root_td)
            created = []
            real_rmtree = shutil.rmtree

            def failing_rmtree(path, ignore_errors=False, *args, **kwargs):
                created.append(path)
                if not ignore_errors:
                    raise PermissionError(32, 'O arquivo já está sendo usado por outro processo', str(path))
                return real_rmtree(path, ignore_errors=True)

            with mock.patch.object(portable.shutil, 'rmtree', side_effect=failing_rmtree), \
                 mock.patch.object(portable.time, 'sleep', lambda *_: None):
                with portable.worker_environment(root) as env:
                    work = Path(env['IA_HUB_WORK_DIR'])
                    self.assertTrue((work / 'tmp').is_dir())
            self.assertTrue(created)

    def test_deploy_copies_preserves_personal_backs_up_and_retries(self):
        from setup_ui import portable
        with tempfile.TemporaryDirectory() as src_td, tempfile.TemporaryDirectory() as dst_td:
            src, dst = Path(src_td), Path(dst_td)
            files = {
                'install.ps1': 'novo install',
                'instalar.sh': '#!/bin/sh\necho ok\n',
                'scripts/memory/entry.py': '# entry\n',
                'scripts/setup_ui/web/index.html': '<html></html>',
                'regras/nucleo.md': 'regra padrao',
            }
            manifest = {'schema': 1, 'files': {}}
            for rel, content in files.items():
                p = src / rel
                p.parent.mkdir(parents=True, exist_ok=True)
                data = content.encode('utf-8')
                p.write_bytes(data)
                manifest['files'][rel] = hashlib.sha256(data).hexdigest()
            (src / 'payload-manifest.json').write_text(json.dumps(manifest), encoding='utf-8')

            # Estado pré-existente no destino: regra pessoal e install antigo
            (dst / 'regras').mkdir()
            (dst / 'regras' / 'nucleo.md').write_text('regra pessoal', encoding='utf-8')
            (dst / 'install.ps1').write_text('install antigo', encoding='utf-8')

            attempts = {'n': 0}
            real_copy2 = shutil.copy2

            def flaky_copy2(s, d, *args, **kwargs):
                attempts['n'] += 1
                if attempts['n'] == 1:
                    raise PermissionError('bloqueio transitorio')
                return real_copy2(s, d, *args, **kwargs)

            logs = []
            with mock.patch.object(portable.shutil, 'copy2', side_effect=flaky_copy2), \
                 mock.patch.object(portable.time, 'sleep', lambda *_: None):
                portable.deploy(src, dst, lambda lvl, msg: logs.append((lvl, msg)))

            self.assertEqual((dst / 'install.ps1').read_text(encoding='utf-8'), 'novo install')
            self.assertEqual((dst / 'regras' / 'nucleo.md').read_text(encoding='utf-8'), 'regra pessoal')
            backups = list((dst / 'contexto/.setup/backups').rglob('install.ps1'))
            self.assertEqual(len(backups), 1)
            self.assertEqual(backups[0].read_text(encoding='utf-8'), 'install antigo')
            self.assertGreaterEqual(attempts['n'], 2)


class ShippedRulesTests(unittest.TestCase):
    """Atualização precisa alcançar quem não editou as regras, sem tocar em quem editou."""
    OLD, NEW = b'regra antiga\n', b'regra nova\n'

    def _payload(self, root):
        files = {'install.ps1': b'x', 'instalar.sh': b'x', 'scripts/memory/entry.py': b'x',
                 'scripts/setup_ui/web/index.html': b'x', 'regras/nucleo.md': self.NEW}
        for rel, data in files.items():
            (root / rel).parent.mkdir(parents=True, exist_ok=True)
            (root / rel).write_bytes(data)
        hashes = {rel: hashlib.sha256(data).hexdigest() for rel, data in files.items()}
        (root / 'payload-manifest.json').write_text(json.dumps({'schema': 1, 'files': hashes}), encoding='utf-8')

    def _deploy(self, installed):
        from setup_ui import portable, shipped
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        src, dst = Path(temp.name, 'src'), Path(temp.name, 'dst')
        self._payload(src)
        (dst / 'regras').mkdir(parents=True)
        (dst / 'regras/nucleo.md').write_bytes(installed)
        known = {'regras/nucleo.md': [shipped.digest(self.OLD), shipped.digest(self.NEW)]}
        logs = []
        with mock.patch.object(shipped, 'load', lambda *_: known), \
             mock.patch('setup_ui.maintenance.stop_memory', lambda *_: None):
            portable.deploy(src, dst, lambda level, message: logs.append((level, message)))
        return dst, logs

    def test_untouched_old_rule_is_updated_with_backup(self):
        for installed in (self.OLD, b'\xef\xbb\xbfregra antiga\r\n'):
            dst, logs = self._deploy(installed)
            self.assertEqual((dst / 'regras/nucleo.md').read_bytes(), self.NEW)
            saved = list((dst / 'contexto/.setup/backups').rglob('nucleo.md'))
            self.assertEqual([p.read_bytes() for p in saved], [installed])
            self.assertNotIn('warning', [level for level, _ in logs])

    def test_customized_rule_is_kept_and_reported(self):
        dst, logs = self._deploy(b'minha regra\n')
        self.assertEqual((dst / 'regras/nucleo.md').read_bytes(), b'minha regra\n')
        self.assertEqual((dst / 'contexto/.setup/novas-regras/regras/nucleo.md').read_bytes(), self.NEW)
        self.assertIn('warning', [level for level, _ in logs])

    def test_current_rule_is_not_rewritten(self):
        dst, _ = self._deploy(b'regra nova\r\n')
        self.assertEqual((dst / 'regras/nucleo.md').read_bytes(), b'regra nova\r\n')
        self.assertFalse(list((dst / 'contexto/.setup').rglob('nucleo.md')))

    def test_linux_agents_update_only_when_untouched(self):
        from memory import linux
        from setup_ui import shipped
        with tempfile.TemporaryDirectory() as td:
            root, home = Path(td, 'hub'), Path(td, 'home')
            (root / 'regras').mkdir(parents=True)
            for name in ('nucleo', 'claude', 'codex', 'antigravity', 'opencode'):
                (root / f'regras/{name}.md').write_bytes(self.NEW)
            (root / 'claude/agents').mkdir(parents=True)
            (home / '.claude/agents').mkdir(parents=True)
            for name, installed in (('velho.md', self.OLD), ('meu.md', b'meu\n')):
                (root / 'claude/agents' / name).write_bytes(self.NEW)
                (home / '.claude/agents' / name).write_bytes(installed)
            known = {f'claude/agents/{n}': [shipped.digest(self.OLD)] for n in ('velho.md', 'meu.md')}
            with mock.patch.object(shipped, 'load', lambda *_: known):
                linux.sync_rules(root, home, lambda p, t: (p.parent.mkdir(parents=True, exist_ok=True),
                                                          p.write_bytes(t.encode('utf-8'))))
            self.assertEqual((home / '.claude/agents/velho.md').read_bytes(), self.NEW)
            self.assertEqual((home / '.claude/agents/meu.md').read_bytes(), b'meu\n')

    def test_every_distributed_rule_is_in_the_catalog(self):
        from setup_ui import shipped
        known = shipped.load()
        src = Path(__file__).resolve().parents[1] / 'src'
        missing = [p.relative_to(src).as_posix()
                   for folder in ('regras', 'claude', 'modelos', 'opencode', 'chatgpt')
                   for p in (src / folder).rglob('*')
                   if p.is_file() and not shipped.is_untouched(p.relative_to(src).as_posix(), p.read_bytes(), known)]
        self.assertEqual(missing, [], 'Rode python tools/shipped.py')


class SetupUiControllerTests(unittest.TestCase):
    def _make_controller(self, root):
        from setup_ui.actions import Controller
        with mock.patch('setup_ui.actions.discover', return_value={'root': str(root), 'foreign': False, 'installed': False, 'apps': [], 'system': {'os': 'Windows'}}):
            return Controller(root, preview=False)

    def test_consume_log_line_handles_bom_complete_spinners_and_levels(self):
        with tempfile.TemporaryDirectory() as td:
            c = self._make_controller(Path(td))
            c.job['steps'] = [{'id': 'clients', 'label': 'CLIs', 'status': 'pending'}]
            c._consume_log_line('\ufeffIA_HUB_EVENT:{"phase":"clients","status":"done"}\n')
            self.assertEqual(c.job['steps'][0]['status'], 'done')
            c._consume_log_line('IA_HUB_EVENT:{"phase":"complete","status":"partial"}\n')
            self.assertEqual(c._worker_completion, 'partial')
            before = len(c.job['logs'])
            c._consume_log_line('   -\\|/  ███   ')
            self.assertEqual(len(c.job['logs']), before)
            c._consume_log_line('AVISO: Falha ao instalar Obsidian. Continuando...')
            self.assertEqual(c.job['logs'][-1]['level'], 'warning')
            c._consume_log_line('OK: OpenCode CLI instalado.')
            self.assertEqual(c.job['logs'][-1]['level'], 'success')

    def _run_with_fake_worker(self, root, output_lines, exit_code):
        from setup_ui import actions
        c = self._make_controller(root)
        c.job['steps'] = [{'id': k, 'label': v, 'status': 'pending'} for k, v in actions.PHASES]
        c.job['status'] = 'running'

        class FakeWorker:
            def __init__(self, sink):
                sink.write('\n'.join(output_lines) + '\n')
                sink.flush()

            def poll(self):
                return exit_code

            def wait(self):
                return exit_code

        orig_open = Path.open

        def fake_popen(cmd, **kwargs):
            return FakeWorker(kwargs['stdout'])

        refreshed = {'root': str(root), 'foreign': False, 'installed': True, 'apps': [], 'system': {'os': 'Windows'}}
        with mock.patch.object(actions.subprocess, 'Popen', side_effect=fake_popen), \
             mock.patch.object(actions, 'discover', return_value=refreshed) as mock_discover:
            c._run('install', set())
            return c, mock_discover.call_count

    def test_exit_2_without_complete_partial_is_marked_failed_and_refreshes(self):
        with tempfile.TemporaryDirectory() as td:
            lines = ['IA_HUB_EVENT:{"phase":"clients","status":"running"}', 'Installing Obsidian ...']
            c, discover_calls = self._run_with_fake_worker(Path(td), lines, exit_code=2)
            self.assertEqual(c.job['status'], 'failed')
            self.assertEqual(c.job['exit_code'], 1)
            self.assertGreaterEqual(discover_calls, 2)
            self.assertTrue(any('inesperadamente' in l['message'] for l in c.job['logs']))

    def test_exit_2_with_complete_partial_lists_pending_components(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / 'contexto').mkdir(parents=True)
            (root / 'contexto' / 'bootstrap.json').write_text(json.dumps([
                {'name': 'Obsidian', 'state': 'failed', 'detail': 'winget exit 1'}
            ]), encoding='utf-8')
            lines = [
                'IA_HUB_EVENT:{"phase":"clients","status":"done"}',
                'IA_HUB_EVENT:{"phase":"validate","status":"done"}',
                'IA_HUB_EVENT:{"phase":"complete","status":"partial"}',
            ]
            c, _ = self._run_with_fake_worker(root, lines, exit_code=2)
            self.assertEqual(c.job['status'], 'partial')
            self.assertEqual(c.job['exit_code'], 2)
            self.assertTrue(any('Obsidian' in l['message'] and 'winget exit 1' in l['message'] for l in c.job['logs']))

    def test_successful_worker_completes_even_if_temp_cleanup_raises(self):
        from setup_ui import actions, portable
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            c = self._make_controller(root)
            c.payload = root  # força uso de worker_environment
            c.job['steps'] = [{'id': k, 'label': v, 'status': 'pending'} for k, v in actions.PHASES]
            c.job['status'] = 'running'

            class FakeWorker:
                def __init__(self, sink):
                    sink.write('IA_HUB_EVENT:{"phase":"complete","status":"ok"}\n')
                    sink.flush()

                def poll(self):
                    return 0

                def wait(self):
                    return 0

            real_rmtree = shutil.rmtree

            def locked_rmtree(path, ignore_errors=False, *args, **kwargs):
                if not ignore_errors:
                    raise PermissionError(32, 'em uso', str(path))
                return real_rmtree(path, ignore_errors=True)

            with mock.patch.object(portable, 'deploy', lambda *a, **kw: None), \
                 mock.patch.object(portable.shutil, 'rmtree', side_effect=locked_rmtree), \
                 mock.patch.object(portable.time, 'sleep', lambda *_: None), \
                 mock.patch.object(actions.subprocess, 'Popen', side_effect=lambda cmd, **kw: FakeWorker(kw['stdout'])), \
                 mock.patch.object(actions, 'discover', return_value={'root': str(root), 'foreign': False, 'installed': True, 'apps': [], 'system': {'os': 'Windows'}}):
                c._run('install', set())
            self.assertEqual(c.job['status'], 'completed')
            self.assertEqual(c.job['exit_code'], 0)


class MemoryInstallAndProfilesTests(unittest.TestCase):
    def test_profiles_uses_which_and_native_argv_for_cmd_wrapper(self):
        from memory import profiles
        with tempfile.TemporaryDirectory() as td:
            fake_result = subprocess.CompletedProcess(['codex'], 0, stdout='codex-cli 0.140.0\n', stderr='')
            with mock.patch.object(profiles.shutil, 'which', return_value='C:/npm/codex.cmd'), \
                 mock.patch.object(profiles.Executor, '_native_argv', return_value=['cmd.exe', '/c', 'C:/npm/codex.cmd']) as mock_argv, \
                 mock.patch.object(profiles.subprocess, 'run', return_value=fake_result) as mock_run:
                report = profiles.configure_profiles(td, lambda p, t: None)
            mock_argv.assert_called_once_with(['codex'], 'C:/npm/codex.cmd')
            mock_run.assert_called_once()
            self.assertEqual(report['version'], 'codex-cli 0.140.0')
            self.assertEqual(report['format'], 'files')

    def test_memory_install_scheduled_task_scopes_atlogon_to_user(self):
        text = (SRC / 'scripts' / 'memory' / 'install.py').read_text(encoding='utf-8')
        self.assertIn('New-ScheduledTaskTrigger -AtLogOn -User', text)


@unittest.skipUnless(os.name == 'nt', 'instalar.cmd é específico de Windows')
class PortableSelfTest(unittest.TestCase):
    def test_instalar_cmd_self_test(self):
        r = subprocess.run(
            ['cmd.exe', '/c', str(REPO / 'instalar.cmd'), '--self-test'],
            capture_output=True,
            text=True,
            encoding='utf-8',
            errors='replace',
            timeout=60,
        )
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn('Pacote integro', r.stdout)


if __name__ == '__main__':
    unittest.main()
