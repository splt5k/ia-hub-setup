const $ = id => document.getElementById(id);
const fragment = location.hash.slice(1);
if (fragment) { sessionStorage.setItem('ia-hub-session', fragment); history.replaceState(null, '', '/'); }
const token = fragment || sessionStorage.getItem('ia-hub-session') || '';
let state, alertFilter = false, lastLogSignature = '';
const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const phaseNames = [['diagnostic','Diagnóstico'],['runtime','Dependências'],['clients','CLIs'],['config','Configurações'],['memory','Memória'],['validate','Validação']];

async function api(path, body) {
  const response = await fetch('/api/' + path, {
    method: body ? 'POST' : 'GET',
    headers: { Authorization: 'Bearer ' + token, ...(body ? {'Content-Type': 'application/json'} : {}) },
    ...(body ? { body: JSON.stringify(body) } : {})
  });
  if (!response.ok) {
    const error = await response.json().catch(() => ({}));
    throw new Error(error.error || 'A operação não pôde ser concluída.');
  }
  return response;
}

function toast(message) {
  const el = $('toast');
  el.textContent = message;
  el.hidden = false;
  clearTimeout(el._t);
  el._t = setTimeout(() => { el.hidden = true; }, 4500);
}

function render() {
  const d = state.diagnostic || {}, h = d.health || {}, job = state.job || {}, running = job.status === 'running';
  const clis = (d.apps || []).filter(a => a.kind === 'cli');
  const presentClis = clis.filter(a => a.present);
  const integratedClis = presentClis.filter(a => a.integrated);

  $('preview-label').hidden = !state.preview;
  $('notice').hidden = !(state.preview || d.foreign);
  $('notice').textContent = state.preview
    ? 'Modo prévia: alterações estão bloqueadas.'
    : 'Instalação ativa detectada em outra pasta (' + d.root + ').';

  $('system-name').textContent = (d.system?.os || 'Sistema') + ' · ' + (d.system?.arch || '');
  const badge = $('installation-badge');
  badge.textContent = d.installed ? (h.records !== undefined ? 'Instalado e ativo' : 'Instalado · serviço offline') : 'Não instalado';
  badge.className = 'pill ' + (d.installed && h.records !== undefined ? 'ok' : d.installed ? 'warn' : '');

  $('metric-apps').textContent = `${presentClis.length} de ${clis.length} CLIs`;
  $('metric-integrated').textContent = presentClis.length ? `${integratedClis.length} / ${presentClis.length} ativos` : 'Nenhum CLI';
  $('metric-records').textContent = h.records !== undefined ? `${Number(h.records).toLocaleString('pt-BR')} registros` : 'Offline';
  $('metric-semantic').textContent = h.semantic_state === 'ready' ? 'Pronta' : h.semantic_state === 'loading' ? 'Carregando…' : 'Offline';
  $('root-path').textContent = d.root || '';

  $('cli-cards').innerHTML = clis.map(a => {
    const cls = a.integrated ? 'ok' : a.present ? 'warn' : 'muted';
    const status = a.integrated ? 'MCP ativo' : a.present ? 'Falta integrar' : 'Não instalado';
    return `<div class="chip ${cls}"><strong>${esc(a.name)}</strong><span>${status}</span></div>`;
  }).join('');

  $('desktop-apps').innerHTML = (d.apps || []).filter(a => a.kind === 'app').map(a =>
    `<span class="app-tag ${a.present ? 'on' : ''}">${a.present ? '✓' : '·'} ${esc(a.name)}</span>`
  ).join('');

  const blocked = running || state.preview || d.foreign;
  $('btn-analyze').disabled = running;
  $('btn-install').disabled = blocked;
  $('btn-repair').disabled = blocked;
  $('btn-exit').disabled = running;

  const phases = (job.steps && job.steps.length) ? job.steps : phaseNames.map(([id, label]) => ({ id, label, status: 'pending' }));
  const complete = phases.filter(p => p.status === 'done' || p.status === 'skipped').length;
  $('steps').innerHTML = phases.map(p =>
    `<li class="step ${esc(p.status)}"><span>${p.status === 'done' ? '✓' : p.status === 'running' ? '●' : p.status === 'failed' ? '!' : '·'}</span> ${esc(p.label)}</li>`
  ).join('');
  $('progress-bar').style.width = (job.steps && job.steps.length ? (100 * complete / phases.length) : 0) + '%';
  $('step-counter').textContent = (job.steps && job.steps.length) ? `${complete} / ${phases.length}` : '—';

  const titles = { idle: 'Pronto para começar', running: 'Executando operação…', completed: 'Tudo certo!', partial: 'Concluído com avisos', failed: 'Falha na operação' };
  const descs = {
    idle: 'Escolha uma ação acima e acompanhe o resultado no log abaixo.',
    running: 'Aguarde a conclusão das etapas no log.',
    completed: 'Ambiente verificado/configurado sem erros.',
    partial: 'Verifique os avisos no log abaixo.',
    failed: 'Consulte o erro no log abaixo e clique em Reparar.'
  };
  $('job-title').textContent = titles[job.status] || titles.idle;
  $('job-description').textContent = descs[job.status] || descs.idle;
  $('job-pill').textContent = ({ idle: 'EM ESPERA', running: 'EXECUTANDO', completed: 'CONCLUÍDO', partial: 'AVISOS', failed: 'ERRO' })[job.status] || 'EM ESPERA';
  $('job-pill').className = 'pill ' + (job.status === 'completed' ? 'ok' : job.status === 'failed' ? 'err' : job.status === 'running' || job.status === 'partial' ? 'warn' : '');

  renderLogs();
}

function renderLogs() {
  if (!state) return;
  const logs = state.job.logs || [], q = $('log-search').value.toLowerCase();
  $('log-count').textContent = logs.length;
  $('alert-count').textContent = logs.filter(l => l.level === 'warning' || l.level === 'error').length;
  const rows = logs.filter(l => (!alertFilter || ['warning', 'error'].includes(l.level)) && (!q || l.message.toLowerCase().includes(q)));
  const sig = JSON.stringify(rows);
  if (sig === lastLogSignature) return;
  lastLogSignature = sig;
  const el = $('logs'), nearBottom = el.scrollHeight - el.scrollTop - el.clientHeight < 40;
  el.innerHTML = rows.length
    ? rows.map(l => `<div class="log-row ${esc(l.level)}"><span class="t">${esc(l.time)}</span><span class="lvl">${({ success: 'OK', warning: 'AVISO', error: 'ERRO', info: 'INFO' })[l.level] || 'INFO'}</span><span class="msg">${esc(l.message)}</span></div>`).join('')
    : '<div class="empty">Nenhum evento registrado.</div>';
  if (nearBottom) el.scrollTop = el.scrollHeight;
}

async function runAction(action) {
  try {
    await api('action', { action, confirmed: true });
    await refresh();
  } catch (e) {
    toast(e.message);
  }
}

async function refresh() {
  try {
    state = await (await api('state')).json();
    render();
  } catch (e) {
    $('footer-status').textContent = 'Conexão encerrada';
  }
}

$('btn-analyze').onclick = () => runAction('verify');
$('btn-install').onclick = () => runAction('install');
$('btn-repair').onclick = () => runAction('repair');
$('btn-exit').onclick = async () => {
  try {
    await api('close', {});
    clearInterval(poll);
    $('footer-status').textContent = 'Painel encerrado · pode fechar esta aba';
    toast('Painel encerrado.');
    window.close();
  } catch (e) {
    toast(e.message);
  }
};

$('filter-all').onclick = () => { alertFilter = false; $('filter-all').classList.add('selected'); $('filter-alerts').classList.remove('selected'); renderLogs(); };
$('filter-alerts').onclick = () => { alertFilter = true; $('filter-alerts').classList.add('selected'); $('filter-all').classList.remove('selected'); renderLogs(); };
$('log-search').oninput = renderLogs;
$('export-txt').onclick = async () => {
  try {
    const res = await api('export.txt');
    const url = URL.createObjectURL(await res.blob());
    const a = document.createElement('a');
    a.href = url; a.download = 'ia-hub-' + new Date().toISOString().slice(0, 10) + '.txt'; a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  } catch (e) { toast(e.message); }
};

refresh();
const poll = setInterval(refresh, 900);
