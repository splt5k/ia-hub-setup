# Antigravity — específico

## Modelos
- Padrão: **Gemini 4 Hydrogen (`gemini-4-hydrogen-medium`)** no comando da sessão principal, decisões arquiteturais e código crítico.
- Subagentes (`invoke_subagent`): como o padrão é `inherit`, especificar `Model="flash"` ou `Model="flash_lite"` sempre que delegar varreduras amplas, buscas, leituras em lote ou tarefas simples/repetitivas.
- Preferir ferramentas nativas de busca/leitura (`read_file`, `rg`) a despejar arquivos inteiros no contexto.

## Economia de cota (o modelo da sessão é escolhido na interface; esta regra não o troca)
- A cota do grupo Gemini (5 h e semanal) é consumida proporcionalmente ao custo dos tokens: modelo pesado com esforço `high` gasta muito mesmo em tarefa pequena.
- Em tarefa simples (ler, buscar, resumir, ajuste pontual, pergunta rápida), delegar a subagente com `Model="flash"` ou `Model="flash_lite"` e responder curto. Não gastar raciocínio longo à toa.
- Se a sessão estiver num modelo pesado (Neon, Hydrogen) ou com esforço `high` e a tarefa for simples, avisar o usuário em uma linha e sugerir trocar o modelo/esforço na interface. Fazer isso uma vez por sessão, sem insistir.
- Se o usuário disser que a cota Gemini está baixa, não iniciar trabalho longo no modelo pesado: propor o trabalho pesado no Claude Code (grupo de cota separado) ou em modelo mais leve.
- Reservar o modelo pesado com `high` para arquitetura, bug sem causa aparente e validação crítica.
