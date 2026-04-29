# Documentação Técnica — `migrate.sh`

Documentação detalhada de cada função e componente do script de migração GitHub → Codeberg.

---

## 📑 Índice

- [Visão Geral](#visão-geral)
- [Fluxo de Execução](#fluxo-de-execução)
- [Constantes e Configuração](#constantes-e-configuração)
- [Funções de Logging](#funções-de-logging)
- [Funções Utilitárias](#funções-utilitárias)
- [Funções de Validação](#funções-de-validação)
- [Funções de Migração](#funções-de-migração)
- [Função Principal](#função-principal)
- [Tratamento de Erros](#tratamento-de-erros)
- [Segurança](#segurança)

---

## Visão Geral

O `migrate.sh` é um script Bash que automatiza a migração de repositórios do GitHub para o Codeberg usando o fluxo de `git clone --mirror` + `git push --mirror`. O script é modular, com funções separadas para cada responsabilidade.

**Linha de execução:**
```
set -euo pipefail
```
- `set -e` — Encerra ao primeiro erro.
- `set -u` — Trata variáveis não definidas como erro.
- `set -o pipefail` — Propaga erros em pipelines.

---

## Fluxo de Execução

```
main()
  ├── Parse de argumentos (flags e repositórios)
  ├── validate_dependencies()
  │     ├── check_dependency("git")
  │     └── check_dependency("curl")
  ├── load_env()
  │     └── Leitura do .env ou variáveis de ambiente
  ├── create_temp_dir()
  │     └── Registra trap cleanup()
  ├── clone_mirror()
  │     └── git clone --mirror (GitHub)
  ├── ensure_codeberg_repo()
  │     ├── Verifica existência via API
  │     └── Cria repositório se necessário
  ├── push_mirror()
  │     ├── git remote set-url origin (Codeberg)
  │     └── git push --mirror
  └── Sumário final
```

---

## Constantes e Configuração

| Constante         | Valor                    | Descrição |
|-------------------|--------------------------|-----------|
| `SCRIPT_NAME`     | Nome do script           | Extraído via `basename` |
| `SCRIPT_DIR`      | Diretório do script      | Caminho absoluto |
| `VERSION`         | `1.0.0`                  | Versão atual |
| `ENV_FILE`        | `${SCRIPT_DIR}/.env`     | Caminho do arquivo de credenciais |
| `TMP_DIR_PREFIX`  | `gh2cb_migrate_`         | Prefixo dos diretórios temporários |

**Códigos ANSI:** `RED`, `GREEN`, `YELLOW`, `BLUE`, `CYAN`, `BOLD`, `RESET` — usados nas funções de logging para saída colorida no terminal.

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

---

## Funções Utilitárias

### `usage()`
Exibe a mensagem de ajuda completa com sintaxe, argumentos, opções e exemplos. Chamada com `--help` ou `-h`. Encerra com `exit 0`.

### `version()`
Exibe `nome v1.0.0` e encerra com `exit 0`.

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
- Chamada para ambos os repositórios (GitHub e Codeberg).

---

## Funções de Migração

### `create_temp_dir()`
- Cria diretório temporário com `mktemp -d` usando o prefixo `gh2cb_migrate_`.
- Registra a função `cleanup()` como trap de `EXIT`.
- O trap garante limpeza mesmo em caso de erro.

### `cleanup()`
- Verifica se `WORK_DIR` existe e é um diretório.
- Remove recursivamente com `rm -rf`.
- Executada automaticamente pelo trap `EXIT`.

### `clone_mirror(github_repo)`
- **URL:** `https://${GITHUB_TOKEN}@github.com/${github_repo}.git`
- **Comando:** `git clone --mirror <url> ${WORK_DIR}/repo.git`
- O `--mirror` cria um bare clone com todas as refs (branches, tags, notes).
- Em caso de falha, sugere verificar existência do repo e permissões do token.

### `ensure_codeberg_repo(codeberg_repo)`
1. **Verificação:** `GET /api/v1/repos/${codeberg_repo}` com token de autenticação.
2. **Se HTTP 200:** Repositório existe, prossegue.
3. **Se HTTP 404:** Tenta criar com `POST /api/v1/user/repos` enviando `{"name": "<repo>", "private": false}`.
4. **Se HTTP 201:** Criação bem-sucedida.
5. **Outros códigos:** Falha com mensagem de erro.

### `push_mirror(codeberg_repo)`
- **URL:** `https://${CODEBERG_TOKEN}@codeberg.org/${codeberg_repo}.git`
- Altera o remote `origin` com `git remote set-url origin`.
- Executa `git push --mirror` para enviar todas as refs.

---

## Função Principal

### `main()`

1. **Parse de argumentos:**
   - `-h|--help` → `usage()`
   - `-v|--version` → `version()`
   - `--dry-run` → Define flag `dry_run=true`
   - Argumentos posicionais: `github_repo` e `codeberg_repo` (opcional)

2. **Validações:**
   - Verifica que `github_repo` foi fornecido.
   - Se `codeberg_repo` for omitido, usa o mesmo valor de `github_repo`.
   - Valida o formato de ambos com `validate_repo_path()`.

3. **Banner:** Exibe cabeçalho visual com informações da migração.

4. **Pré-voo:**
   - `validate_dependencies()`
   - `load_env()`

5. **Dry-run:** Se ativo, encerra após as verificações.

6. **Migração:**
   - `create_temp_dir()`
   - `clone_mirror()`
   - `ensure_codeberg_repo()`
   - `push_mirror()`

7. **Sumário:** Exibe banner de conclusão com URLs.

---

## Tratamento de Erros

| Cenário | Comportamento |
|---------|---------------|
| `git` não instalado | Erro + `exit 1` |
| `curl` não instalado | Erro + `exit 1` |
| `.env` não encontrado | Aviso + fallback para variáveis de ambiente |
| Token ausente | Erro + `exit 1` |
| Formato de repo inválido | Erro + `exit 1` |
| Falha no clone | Erro + sugestão + `exit 1` |
| Falha ao criar repo no Codeberg | Erro + `exit 1` |
| Falha no push | Erro + `exit 1` |
| Qualquer erro inesperado | `set -e` encerra + trap limpa temp |

---

## Segurança

- **Tokens nunca aparecem no código-fonte.** São carregados de `.env` ou variáveis de ambiente.
- **`.env` está no `.gitignore`** — proteção contra commit acidental.
- **Tokens são usados inline nas URLs de clone/push** — isso é padrão do Git para autenticação HTTPS. As URLs não são logadas no terminal.
- **`set -euo pipefail`** — previne execução parcial em caso de falha.
- **Trap `EXIT`** — garante limpeza do diretório temporário que contém o bare clone autenticado.

---

## Ambientes e Compatibilidade

O script foi projetado para ser altamente portátil entre sistemas Unix-like e ambientes Windows que emulam ou fornecem suporte a Bash.

### Execução no Windows

Para rodar o script no Windows de forma nativa e sem erros, é imprescindível utilizar um ambiente compatível e estar atento ao formato do arquivo.

⚠️ **Alertas Críticos:**
1. **Quebra de Linha (CRLF vs LF):** É o erro mais comum no Windows. Scripts Bash devem usar apenas o caractere **LF** (`\n`). Se o Git estiver configurado para `core.autocrlf = true`, ele converterá o arquivo para **CRLF** (`\r\n`), gerando erros de sintaxe (ex: `\r: command not found`). Use a ferramenta `dos2unix migrate.sh` (disponível no Git Bash) ou configure seu editor de código para salvar o arquivo com finais de linha `LF`.
2. **Permissão de Execução:** Garanta que o arquivo seja executável rodando `chmod +x migrate.sh` antes da primeira execução, ou execute com `bash migrate.sh`.

O script foi validado nos seguintes cenários:

1.  **Git Bash (Recomendado):**
    - Instale o [Git for Windows](https://gitforwindows.org/).
    - Clique com o botão direito na pasta do projeto e selecione "Git Bash Here".
    - Verifique as permissões e execute: `./migrate.sh usuario/repo`.

2.  **WSL (Windows Subsystem for Linux):**
    - Certifique-se de ter uma distribuição (ex: Ubuntu) instalada.
    - O script funciona de forma totalmente nativa.
    - **Dica de Performance:** Clone o projeto dentro do sistema de arquivos nativo do WSL (ex: `~/projetos/`) e **não** no disco montado do Windows (`/mnt/c/`). Isso evita lentidão e problemas de permissão.

3.  **Ambientes não suportados nativamente:**
    - **PowerShell** e **Prompt de Comando (CMD)** não conseguem interpretar a sintaxe Bash diretamente. Se tentar rodar `./migrate.sh` neles, ocorrerá erro.
    - **Contorno no PowerShell:** Você pode usar o terminal do PowerShell caso tenha o Git instalado, bastando invocar o interpretador de forma explícita: `bash migrate.sh usuario/repo`.

| Ambiente | Detalhes | Status |
|----------|----------|--------|
| **Linux** | Testado em Fedora, Ubuntu e Debian. Requer `bash >= 4.0`. | ✅ Testado |
| **Windows (Git Bash)** | Parte do *Git for Windows*. Ambiente recomendado para Windows. | ✅ Testado |
| **Windows (WSL)** | Windows Subsystem for Linux (v1 ou v2). Execução nativa. | ✅ Testado |
| **macOS** | Requer instalação de `bash` atualizado via Homebrew (o padrão é 3.x). | ✅ Compatível |
