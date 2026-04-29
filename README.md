# GitHub → Codeberg Migration Tool

![License](https://img.shields.io/badge/license-MIT-blue.svg)
![Shell](https://img.shields.io/badge/shell-bash-green.svg)
![Version](https://img.shields.io/badge/version-1.0.0-orange.svg)
![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20WSL%20%7C%20Git%20Bash-lightgrey.svg)

Ferramenta CLI para automatizar a migração completa de repositórios do **GitHub** para o **Codeberg**, preservando histórico, branches e tags via `git clone --mirror`.

---

## 📑 Índice

- [Funcionalidades](#-funcionalidades)
- [Pré-requisitos](#-pré-requisitos)
- [Instalação](#-instalação)
- [Configuração](#-configuração)
- [Uso](#-uso)
- [Estrutura do Projeto](#-estrutura-do-projeto)
- [Documentação Técnica](#-documentação-técnica)
- [Compatibilidade](#-compatibilidade)
- [Licença](#-licença)

---

## ✨ Funcionalidades

- **Mirror completo** — Preserva branches, tags e refs.
- **Criação automática** — Cria o repositório no Codeberg via API.
- **Modo dry-run** — Simula a migração sem realizar alterações.
- **Credenciais seguras** — Tokens via `.env` ou variáveis de ambiente.
- **Limpeza automática** — Diretórios temporários removidos ao final.
- **Logs coloridos** — Indicadores visuais `[OK]`, `[WARN]`, `[ERROR]`.

---

## 📋 Pré-requisitos

| Ferramenta | Versão Mínima | Finalidade |
|------------|---------------|------------|
| `git`      | 2.x           | Clone e push dos repositórios |
| `curl`     | 7.x           | Comunicação com a API do Codeberg |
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

```bash
./migrate.sh <usuario_github/repo> [usuario_codeberg/repo]

# Exemplos
./migrate.sh octocat/hello-world
./migrate.sh octocat/hello-world meu-usuario/hello-world
./migrate.sh --dry-run octocat/hello-world
```

### 🪟 Uso no Windows

O script é totalmente compatível com Windows e foi testado nos seguintes ambientes:

1.  **Git Bash:** (Recomendado) Abra o Git Bash, navegue até a pasta e execute `./migrate.sh`.
2.  **WSL (Windows Subsystem for Linux):** Funciona nativamente em distribuições como Ubuntu, Debian ou Fedora dentro do WSL.
3.  **PowerShell:** Não é compatível nativamente. Utilize o Git Bash ou WSL.

| Flag             | Descrição                           |
|------------------|-------------------------------------|
| `-h, --help`     | Exibe a mensagem de ajuda           |
| `-v, --version`  | Exibe a versão do script            |
| `--dry-run`      | Simula sem realizar push            |

---

## 📂 Estrutura do Projeto

```
github-to-codeberg/
├── migrate.sh          # Script principal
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

## 📄 Licença

Este projeto está licenciado sob a [Licença MIT](LICENSE).

---

<p align="center">Feito com ☕ para a comunidade open source.</p>
