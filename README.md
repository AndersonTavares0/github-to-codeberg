# GitHub → Codeberg Migration Tool

![License](https://img.shields.io/badge/license-MIT-blue.svg)
![Shell](https://img.shields.io/badge/shell-bash-green.svg)
![Version](https://img.shields.io/badge/version-2.0.0-orange.svg)
![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20WSL%20%7C%20Git%20Bash-lightgrey.svg)
![Batch Support](https://img.shields.io/badge/batch-supported-brightgreen.svg)
![Privacy Sync](https://img.shields.io/badge/privacy-auto--sync-blueviolet.svg)

Ferramenta CLI para automatizar a migração completa de repositórios do **GitHub** para o **Codeberg**, preservando histórico, branches e tags via `git clone --mirror`. Suporta migração em lote e sincronização automática de privacidade.

---

## 📑 Índice

- [Funcionalidades](#-funcionalidades)
- [Pré-requisitos](#-pré-requisitos)
- [Instalação](#-instalação)
- [Configuração](#-configuração)
- [Uso](#-uso)
- [Modo Batch](#-modo-batch)
- [Estrutura do Projeto](#-estrutura-do-projeto)
- [Documentação Técnica](#-documentação-técnica)
- [Compatibilidade](#-compatibilidade)
- [Solução de Problemas](#️-solução-de-problemas-troubleshooting)
- [Créditos](#-créditos)
- [Licença](#-licença)

---

## ✨ Funcionalidades

- **Mirror completo** — Preserva branches, tags e refs.
- **Criação automática** — Cria o repositório no Codeberg via API.
- **Sincronização de privacidade** — Detecta se o repositório é privado no GitHub e replica a configuração no Codeberg automaticamente.
- **Modo batch** — Migra múltiplos repositórios de uma vez, via argumentos ou arquivo de lista.
- **Resiliência** — Falhas em um repositório não interrompem a fila; o script prossegue para o próximo.
- **Feedback de progresso** — Logs coloridos indicando o status atual (ex: "Processando 3 de 10...").
- **Modo dry-run** — Simula a migração sem realizar alterações.
- **Credenciais seguras** — Tokens via `.env` ou variáveis de ambiente.
- **Limpeza automática** — Diretórios temporários removidos ao final de cada repositório.
- **Logs coloridos** — Indicadores visuais `[OK]`, `[WARN]`, `[ERROR]`.

---

## 📋 Pré-requisitos

| Ferramenta | Versão Mínima | Finalidade |
|------------|---------------|------------|
| `git`      | 2.x           | Clone e push dos repositórios |
| `curl`     | 7.x           | Comunicação com as APIs do GitHub e Codeberg |
| `bash`     | 4.x           | Execução do script |

**Tokens necessários:**

- **GitHub PAT** — escopo `repo` → [gerar aqui](https://github.com/settings/tokens)
- **Codeberg PAT** → [gerar aqui](https://codeberg.org/user/settings/applications)

---

## 📦 Instalação

```bash
git clone https://github.com/seu-usuario/github-to-codeberg.git
cd github-to-codeberg
chmod +x migrate.sh
```

---

## ⚙️ Configuração

```bash
cp .env.example .env
nano .env
```

```env
GITHUB_TOKEN="ghp_seu_token_do_github"
CODEBERG_TOKEN="seu_token_do_codeberg"
```

> **⚠️** O `.env` está no `.gitignore` e **nunca** deve ser commitado.

---

## 🚀 Uso

### Migração Simples (um repositório)

```bash
./migrate.sh <usuario_github/repo>

# Exemplos
./migrate.sh octocat/hello-world
./migrate.sh --dry-run octocat/hello-world
```

### Múltiplos Repositórios (via argumentos)

```bash
./migrate.sh octocat/hello-world octocat/Spoon-Knife octocat/git-consortium
```

### 🪟 Uso no Windows

⚠️ **Atenção aos Erros Comuns:**
- **Quebras de Linha (CRLF vs LF):** Scripts Bash exigem obrigatoriamente quebras de linha no padrão **LF**. Se o Git no Windows estiver configurado para converter para **CRLF** (`core.autocrlf = true`), você receberá erros como `\r: command not found` ou falhas de sintaxe. Para corrigir, abra o arquivo `migrate.sh` em um editor de código (como VS Code) e altere a quebra de linha de CRLF para LF, ou use o comando `dos2unix migrate.sh` no Git Bash.
- **Permissão de Execução:** Certifique-se de dar permissão ao arquivo antes de rodar: `chmod +x migrate.sh`. Em alternativa, chame diretamente com `bash migrate.sh`.

Para rodar o script no Windows, você precisa de um ambiente que entenda Bash:

1.  **Git Bash (Recomendado):**
    * Instale o Git for Windows.
    * Clique com o botão direito na pasta do projeto -> "Git Bash Here".
    * Execute: `./migrate.sh <usuario/repo>`
2.  **WSL (Windows Subsystem for Linux):**
    * Funciona nativamente em distribuições como Ubuntu. 
    * **Dica:** Clone o projeto dentro do sistema de arquivos do WSL (ex: `~/`) e não no `/mnt/c/` para evitar problemas de permissão.
3.  **PowerShell / CMD:** Não rodam a sintaxe Bash nativamente. No entanto, se o Git estiver no seu PATH, você pode usar o terminal do PowerShell executando o interpretador explicitamente: `bash migrate.sh <usuario/repo>`.

| Flag             | Descrição                                    |
|------------------|----------------------------------------------|
| `-h, --help`     | Exibe a mensagem de ajuda                    |
| `-v, --version`  | Exibe a versão do script                     |
| `--dry-run`      | Simula sem realizar push                     |
| `--file <path>`  | Lê repositórios de um arquivo de texto       |

---

## 📦 Modo Batch

O modo batch permite migrar dezenas ou centenas de repositórios de uma vez, lendo de um arquivo de texto.

### Formato do Arquivo (`repos.txt`)

```text
# Repositórios para migrar
# Formato: usuario/repo (um por linha)

octocat/hello-world
octocat/Spoon-Knife
octocat/git-consortium

# Também aceita destino personalizado (separado por espaço):
octocat/linguist meu-usuario/linguist-fork
```

### Execução

```bash
# Migração em lote
./migrate.sh --file repos.txt

# Simulação em lote (dry-run)
./migrate.sh --dry-run --file repos.txt
```

### Comportamento

- Cada repositório é processado individualmente.
- Se um repositório **falhar**, o erro é registrado e o script passa para o próximo (não interrompe a fila).
- A privacidade de cada repositório é consultada **automaticamente** na API do GitHub antes de criar no Codeberg.
- Ao final, é exibido um **sumário** com a contagem de sucessos e falhas.

---

## 📂 Estrutura do Projeto

```
github-to-codeberg/
├── migrate.sh          # Script principal (v2.0.0)
├── .env.example        # Modelo de credenciais
├── .gitignore          # Regras de exclusão
├── README.md           # Documentação (PT-BR)
├── README.en.md        # Documentação (EN)
├── LICENSE             # Licença MIT
└── docs/
    ├── docs.md         # Docs técnica (PT-BR)
    └── docs.en.md      # Docs técnica (EN)
```

---

## 📖 Documentação Técnica

- **Português:** [docs/docs.md](docs/docs.md)
- **English:** [docs/docs.en.md](docs/docs.en.md)

---

## 🖥️ Compatibilidade

| Plataforma            | Status         |
|-----------------------|----------------|
| Linux (Fedora/Ubuntu) | ✅ Testado     |
| Windows (WSL)         | ✅ Testado     |
| Windows (Git Bash)    | ✅ Testado     |
| macOS                 | ✅ Compatível  |

---

## 🛠️ Solução de Problemas (Troubleshooting)

| Erro Comum | Causa Possível | Como Resolver |
|------------|----------------|---------------|
| `\r: command not found` | Finais de linha em CRLF (Windows). | Rode `dos2unix migrate.sh` ou mude para `LF` no VS Code. |
| `Permission denied` | Falta de permissão de execução. | Rode `chmod +x migrate.sh` ou execute via `bash migrate.sh`. |
| `HTTP 401 Unauthorized` | Tokens inválidos ou ausentes. | Verifique o arquivo `.env` e confirme se os tokens não expiraram. |
| Repositório não encontrado | Erro de digitação no nome do repo. | Verifique o formato `<usuario>/<repo>`. |
| O script não abre no PowerShell | PowerShell não entende `.sh`. | Rode chamando o interpretador: `bash migrate.sh usuario/repo`. |
| Falha em um repo não para o batch | Comportamento esperado. | O script continua para o próximo; veja o sumário final para detalhes. |

---

## 🤝 Créditos

Este projeto foi desenvolvido com o auxílio de **ferramentas de Inteligência Artificial** para otimização de código, revisão de boas práticas e estruturação da documentação técnica.

As decisões de arquitetura, funcionalidades e validações foram planejadas e supervisionadas pelo autor do projeto.

---

## 📄 Licença

Este projeto está licenciado sob a [Licença MIT](LICENSE).

---

<p align="center">Feito com ☕ para a comunidade open source.</p>
