# Documentação Técnica — `migrate.sh` v2.0.0

Documentação detalhada de cada função e componente do script de migração GitHub → Codeberg.

---

## 📑 Índice

- [Visão Geral](#visão-geral)
- [Fluxo de Execução](#fluxo-de-execução)
- [Constantes e Configuração](#constantes-e-configuração)
- [Funções de Logging](#funções-de-logging)
- [Funções Utilitárias](#funções-utilitárias)
- [Funções de Validação](#funções-de-validação)
- [Detecção de Privacidade](#detecção-de-privacidade)
- [Funções de Migração](#funções-de-migração)
- [Modo Batch e Loop de Resiliência](#modo-batch-e-loop-de-resiliência)
- [Função Principal](#função-principal)
- [Tratamento de Erros](#tratamento-de-erros)
- [Segurança](#segurança)
- [Ambientes e Compatibilidade](#ambientes-e-compatibilidade)

---

## Visão Geral

O `migrate.sh` é um script Bash que automatiza a migração de repositórios do GitHub para o Codeberg usando o fluxo de `git clone --mirror` + `git push --mirror`. Na versão 2.0.0, o script suporta migração em lote, sincronização automática de privacidade e resiliência a falhas individuais.

**Linha de execução:**
```
set -euo pipefail
```
- `set -e` — Encerra ao primeiro erro.
- `set -u` — Trata variáveis não definidas como erro.
- `set -o pipefail` — Propaga erros em pipelines.

> **Nota:** O `set -e` é temporariamente desabilitado (`set +e`) dentro do loop de migração para que falhas individuais não interrompam a fila.

---

## Fluxo de Execução

```
main()
  ├── Parse de argumentos (--file, --dry-run, repos posicionais)
  ├── Carregamento de repos via arquivo batch (se --file)
  ├── validate_dependencies()
  │     ├── check_dependency("git")
  │     └── check_dependency("curl")
  ├── load_env()
  │     └── Leitura do .env ou variáveis de ambiente
  ├── Banner com contagem da fila
  │
  ├── FOR cada repo na fila:
  │     ├── log_progress(N, M, repo)
  │     ├── migrate_single_repo()
  │     │     ├── validate_repo_path()
  │     │     ├── check_github_privacy() → is_private
  │     │     ├── create_temp_dir() (por repo)
  │     │     ├── clone_mirror()
  │     │     ├── ensure_codeberg_repo(is_private)
  │     │     ├── push_mirror()
  │     │     └── cleanup_repo()
  │     ├── Em caso de falha: log, incrementa contador, continua
  │     └── Em caso de sucesso: incrementa contador
  │
  └── Sumário final (total / sucesso / falhas)
```

---

## Constantes e Configuração

| Constante         | Valor                    | Descrição |
|-------------------|--------------------------|-----------| 
| `SCRIPT_NAME`     | Nome do script           | Extraído via `basename` |
| `SCRIPT_DIR`      | Diretório do script      | Caminho absoluto |
| `VERSION`         | `2.0.0`                  | Versão atual |
| `ENV_FILE`        | `${SCRIPT_DIR}/.env`     | Caminho do arquivo de credenciais |
| `TMP_DIR_PREFIX`  | `gh2cb_migrate_`         | Prefixo dos diretórios temporários |

**Contadores globais:**

| Variável | Descrição |
|----------|-----------|
| `TOTAL_COUNT` | Total de repositórios na fila |
| `SUCCESS_COUNT` | Repositórios migrados com sucesso |
| `FAIL_COUNT` | Repositórios que falharam |
| `WORK_DIR` | Diretório temporário do repositório atual |

**Códigos ANSI:** `RED`, `GREEN`, `YELLOW`, `BLUE`, `CYAN`, `MAGENTA`, `BOLD`, `RESET` — usados nas funções de logging para saída colorida no terminal.

---

## Funções de Logging

### `log_info()`
Exibe mensagem informativa com prefixo `[INFO]` em azul.

### `log_success()`
Exibe mensagem de sucesso com prefixo `[OK]` em verde.

### `log_warn()`
Exibe aviso com prefixo `[WARN]` em amarelo.

### `log_error()`
Exibe erro com prefixo `[ERROR]` em vermelho. Saída direcionada para `stderr`.

### `log_step()`
Exibe cabeçalho de etapa com `▶` em ciano e negrito. Usado para separar fases da migração.

### `log_progress(current, total, repo)` *(novo)*
Exibe uma barra de progresso visual com o repositório atual e o contador `N de M`. Usado no início de cada iteração do loop batch.

---

## Funções Utilitárias

### `usage()`
Exibe a mensagem de ajuda completa com sintaxe, argumentos, opções (incluindo `--file`), formato do arquivo batch e exemplos. Chamada com `--help` ou `-h`. Encerra com `exit 0`.

### `version()`
Exibe `nome v2.0.0` e encerra com `exit 0`.

---

## Funções de Validação

### `check_dependency(cmd)`
- **Parâmetro:** Nome do comando a verificar.
- **Comportamento:** Usa `command -v` para verificar se o comando existe no `PATH`.
- **Falha:** Exibe erro e encerra com `exit 1`.
- **Sucesso:** Exibe o caminho do executável encontrado.

### `validate_dependencies()`
Orquestra a verificação de todas as dependências chamando `check_dependency()` para `git` e `curl`.

### `load_env()`
1. Verifica se o arquivo `.env` existe.
2. Lê linha por linha, ignorando comentários (`#`) e linhas vazias.
3. Remove aspas simples e duplas dos valores.
4. Exporta como variáveis de ambiente.
5. Valida que `GITHUB_TOKEN` e `CODEBERG_TOKEN` estão definidos.

> **Nota:** Se o `.env` não existir, o script tenta usar variáveis já exportadas no shell.

### `validate_repo_path(repo_path, label)`
- **Regex:** `^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$`
- Valida que o argumento segue o formato `usuario/repositorio`.
- **Retorno:** `return 1` em caso de falha (não mais `exit 1`), permitindo que o loop continue.

---

## Detecção de Privacidade

### `check_github_privacy(github_repo)` *(novo)*

Consulta a API do GitHub para determinar se o repositório de origem é público ou privado.

**Lógica:**
1. Faz um `GET` na API REST do GitHub: `https://api.github.com/repos/<user>/<repo>`.
2. Extrai o valor do campo `"private"` da resposta JSON usando `grep`.
3. Se `"private": true` → retorna `"true"` via stdout.
4. Se `"private": false` → retorna `"false"` via stdout.
5. Se não conseguir determinar → exibe aviso e retorna `"false"` (padrão: público).

**Token necessário:** `GITHUB_TOKEN` com escopo `repo` (para ler repositórios privados).

**Uso:** O valor retornado é passado para `ensure_codeberg_repo()` para criar o repositório no Codeberg com a mesma configuração de privacidade.

---

## Funções de Migração

### `create_temp_dir()`
- Cria diretório temporário com `mktemp -d` usando o prefixo `gh2cb_migrate_`.
- Em modo batch, cada repositório recebe seu próprio diretório temporário.
- O diretório é armazenado na variável global `WORK_DIR`.

### `cleanup_repo()` *(novo)*
- Limpa **apenas** o diretório temporário do repositório atual (`WORK_DIR`).
- Chamada após cada migração (sucesso ou falha).
- Reseta a variável `WORK_DIR` para vazio após a remoção.
- **Diferença do v1:** No v1.0.0, o cleanup era global via trap `EXIT`. No v2.0.0, é chamado explicitamente por repositório para permitir a continuação do loop.

### `clone_mirror(github_repo)`
- **URL:** `https://${GITHUB_TOKEN}@github.com/${github_repo}.git`
- **Comando:** `git clone --mirror <url> ${WORK_DIR}/repo.git`
- O `--mirror` cria um bare clone com todas as refs (branches, tags, notes).
- **Retorno:** `return 1` em caso de falha (não mais `exit 1`).

### `ensure_codeberg_repo(codeberg_repo, is_private)` *(atualizado)*
1. **Verificação:** `GET /api/v1/repos/${codeberg_repo}` com token de autenticação.
2. **Se HTTP 200:** Repositório existe, prossegue.
3. **Se HTTP 404:** Tenta criar com `POST /api/v1/user/repos` enviando `{"name": "<repo>", "private": <is_private>}`.
4. **Se HTTP 201:** Criação bem-sucedida.
5. **Outros códigos:** Falha com `return 1`.

> **Mudança do v1:** O campo `"private"` do payload agora é dinâmico, baseado no valor retornado por `check_github_privacy()`. No v1.0.0, era sempre `false`.

### `push_mirror(codeberg_repo)`
- **URL:** `https://${CODEBERG_TOKEN}@codeberg.org/${codeberg_repo}.git`
- Altera o remote `origin` com `git remote set-url origin`.
- Executa `git push --mirror` para enviar todas as refs.
- **Retorno:** `return 1` em caso de falha.

### `migrate_single_repo(github_repo, codeberg_repo, dry_run)` *(novo)*

Orquestra a migração completa de um único repositório. É chamada uma vez por iteração do loop.

**Fluxo:**
1. Valida o formato dos caminhos (GitHub e Codeberg).
2. Consulta a privacidade via `check_github_privacy()`.
3. Se `dry_run` está ativo → exibe mensagem e retorna `0`.
4. Cria diretório temporário via `create_temp_dir()`.
5. Executa `clone_mirror()` → em falha, faz `cleanup_repo()` e retorna `1`.
6. Executa `ensure_codeberg_repo()` com o flag de privacidade → em falha, faz `cleanup_repo()` e retorna `1`.
7. Executa `push_mirror()` → em falha, faz `cleanup_repo()` e retorna `1`.
8. Faz `cleanup_repo()` e retorna `0`.

---

## Modo Batch e Loop de Resiliência

### Construção da Fila

A fila de repositórios é montada a partir de duas fontes possíveis:

1. **Argumentos posicionais:** `./migrate.sh repo1 repo2 repo3`
2. **Arquivo de texto:** `./migrate.sh --file repos.txt`

Ambas as fontes podem ser combinadas. As duas alimentam o array `repo_queue`.

### Formato do Arquivo Batch

```text
# Comentários são ignorados
usuario/repo

# Destino personalizado (separado por espaço)
usuario/repo outro-usuario/repo
```

- Linhas em branco e linhas que começam com `#` são ignoradas.
- Se a linha tiver apenas um argumento, o destino no Codeberg é o mesmo.
- Se a linha tiver dois argumentos (separados por espaço), o primeiro é o GitHub e o segundo é o Codeberg.

### Loop de Resiliência

```bash
for repo_entry in "${repo_queue[@]}"; do
    set +e                          # Desabilita exit-on-error
    migrate_single_repo "$github_repo" "$codeberg_repo" "$dry_run"
    local result=$?
    set -e                          # Reabilita exit-on-error

    if [[ $result -eq 0 ]]; then
        SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        failed_repos+=("$github_repo")
    fi
done
```

**Por que `set +e`/`set -e`?**
O script usa `set -e` globalmente para segurança. Dentro do loop, desabilitamos temporariamente para que um `return 1` de `migrate_single_repo()` não encerre o script inteiro. Após capturar o código de retorno, reabilitamos `set -e`.

**Cleanup por repositório:**
Cada iteração faz `cleanup_repo()` independentemente do resultado. Isso garante que o diretório temporário nunca acumule entre repositórios.

---

## Função Principal

### `main()`

1. **Parse de argumentos:**
   - `-h|--help` → `usage()`
   - `-v|--version` → `version()`
   - `--dry-run` → Define flag `dry_run=true`
   - `--file <path>` → Define `batch_file`
   - Argumentos posicionais: adicionados ao array `repo_queue`

2. **Carregamento do arquivo batch:** Se `--file` foi fornecido, lê o arquivo e adiciona cada linha válida ao `repo_queue`.

3. **Validação:** Verifica que ao menos um repositório foi fornecido.

4. **Banner:** Exibe cabeçalho visual com contagem de repositórios.

5. **Pré-voo:**
   - `validate_dependencies()`
   - `load_env()`

6. **Loop de migração:** Itera sobre `repo_queue`, chamando `migrate_single_repo()` para cada entrada.

7. **Sumário final:** Exibe banner de conclusão com contagem de Total / Sucesso / Falhas e lista de repositórios que falharam.

---

## Tratamento de Erros

| Cenário | Comportamento |
|---------|---------------|
| `git` não instalado | Erro + `exit 1` |
| `curl` não instalado | Erro + `exit 1` |
| `.env` não encontrado | Aviso + fallback para variáveis de ambiente |
| Token ausente | Erro + `exit 1` |
| Arquivo batch não encontrado | Erro + `exit 1` |
| Nenhum repositório fornecido | Erro + `exit 1` |
| Formato de repo inválido | Log erro + pula para o próximo |
| Falha no clone | Log erro + cleanup + pula para o próximo |
| Falha ao criar repo no Codeberg | Log erro + cleanup + pula para o próximo |
| Falha no push | Log erro + cleanup + pula para o próximo |
| Falha ao detectar privacidade | Aviso + assume público (fallback seguro) |

---

## Segurança

- **Tokens nunca aparecem no código-fonte.** São carregados de `.env` ou variáveis de ambiente.
- **`.env` está no `.gitignore`** — proteção contra commit acidental.
- **Tokens são usados inline nas URLs de clone/push** — isso é padrão do Git para autenticação HTTPS. As URLs não são logadas no terminal.
- **`set -euo pipefail`** — previne execução parcial em caso de falha.
- **Cleanup por repositório** — garante remoção do diretório temporário que contém o bare clone autenticado, mesmo em caso de falha.
