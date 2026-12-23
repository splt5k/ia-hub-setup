# Codex (ChatGPT) — específico

## Perfis e Modelos
- Padrão: `gpt-6.2-sol`, raciocínio médio (equilíbrio ideal de velocidade, qualidade e economia).
- Tarefas simples e rápidas: `gpt-6.2-sol`, raciocínio baixo (perfil `rapido`).
- Arquitetura, planejamento pesado e bugs difíceis: `gpt-6-astra`, raciocínio alto (perfil `pesado`).
- Supervisão / Modo Advisor: antes de finalizar tarefa complexa ou mudança arquitetural, conferir os chamadores afetados, rodar build/testes e comparar com as decisões registradas na memória do IA-Hub.
