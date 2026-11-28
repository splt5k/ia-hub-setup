# Antigravity — específico

## Modelos
- Padrão: **Gemini 4 Hydrogen (`gemini-4-hydrogen-medium`)** no comando da sessão principal, decisões arquiteturais e código crítico.
- Subagentes (`invoke_subagent`): como o padrão é `inherit`, especificar `Model="flash"` ou `Model="flash_lite"` sempre que delegar varreduras amplas, buscas, leituras em lote ou tarefas simples/repetitivas.
- Preferir ferramentas nativas de busca/leitura (`read_file`, `rg`) a despejar arquivos inteiros no contexto.
