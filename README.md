# Fuel

Uma abinha na lateral do Mac que mostra quanto ainda resta dos seus limites de IA. Passe o mouse e veja Claude, Antigravity, Copilot e Muse em um lugar só.

<img src="docs/painel.png" width="268" alt="Painel do Fuel com os limites restantes de cada serviço">

App nativo, cerca de 20 MB de memória. Não pede senha nem guarda login: usa os CLIs que já estão conectados no seu Mac.

## Instalar

Abra o seu agente (Claude Code, Antigravity, Copilot CLI ou outro que rode comandos no Mac) e peça:

> Instale o Fuel no meu Mac seguindo o README de https://github.com/bduarte10/fuel

Ele cuida do resto e só chama você para fazer login, se faltar algum.

## Usar

- **Passe o mouse** na aba, na borda direita da tela.
- **Clique com o botão direito** para atualizar, mudar de lado, abrir junto com o Mac ou sair.
- As cores mostram o que resta: verde a partir de 50%, amarelo abaixo de 50% e vermelho abaixo de 20%.

Os dados são atualizados a cada 10 minutos, ou ao abrir o painel se tiverem mais de 2.

---

## Instruções para o agente

Siga na ordem. Regras:

- Nunca peça, leia ou copie senhas e tokens. Quem faz login é a pessoa, no fluxo oficial de cada CLI.
- Não instale um CLI nem crie conta sem a pessoa confirmar que usa aquele serviço.
- O Fuel não tem tela de configuração. Tudo se resolve com os comandos abaixo.

### 1. Requisitos

macOS 13 ou mais novo e as Command Line Tools:

```bash
sw_vers -productVersion
xcode-select -p
```

Se o segundo comando falhar, rode `xcode-select --install` e espere a pessoa concluir a janela que abre.

### 2. Escolher os providers

Pergunte quais destes a pessoa usa: Claude, Antigravity, Copilot, Muse. Depois teste só os escolhidos.

| id | Teste | Funciona se | Se falhar |
|---|---|---|---|
| `claude` | `claude -p /usage --output-format json --no-session-persistence --strict-mcp-config --safe-mode < /dev/null` | `result` tem linhas como `Current session: 38% used` | [Instale](https://code.claude.com/docs/en/setup) e peça para a pessoa abrir `claude` e entrar com a assinatura. Chave de API não tem esses limites |
| `antigravity` | `agy usage --json` | `command.data.groups` tem itens | [Instale](https://antigravity.google/docs/cli/install) e peça para a pessoa abrir `agy` e entrar |
| `copilot` | `gh api /copilot_internal/user --jq .quota_snapshots` | Mostra `premium_interactions` | [Instale](https://cli.github.com) e peça para a pessoa rodar `gh auth login` com a conta que tem o Copilot |
| `muse` | `cat ~/Developer/muse-quota/quota.json` | Mostra `weekly_usage_percent` | Veja [Conectar o Muse](#conectar-o-muse) |

O Fuel não lê o PATH do shell. Ele procura cada CLI nestes lugares:

- `claude`: `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`
- `agy`: `~/.local/bin`, `/opt/homebrew/bin`
- `gh`: `/opt/homebrew/bin`, `/usr/local/bin`

Se `claude` ou `agy` estiver em outro lugar, crie um link:

```bash
mkdir -p ~/.local/bin && ln -s "$(command -v claude)" ~/.local/bin/claude
```

### 3. Instalar

```bash
git clone https://github.com/bduarte10/fuel.git ~/Developer/fuel
~/Developer/fuel/build.sh
```

O script compila e instala em `~/Applications/Fuel.app`.

### 4. Mostrar só os providers escolhidos

Troque a lista pelos ids do passo 2:

```bash
defaults write local.fuel providers -array claude copilot
```

Sem essa configuração, aparecem os quatro. Para voltar a isso, rode `defaults delete local.fuel providers`.

### 5. Abrir e conferir

```bash
pkill -x Fuel; open ~/Applications/Fuel.app; sleep 2; pgrep -x Fuel
```

O último comando precisa mostrar um número. Espere uns 20 segundos e peça para a pessoa passar o mouse na borda direita da tela, no meio da altura. Cada serviço escolhido deve mostrar porcentagens.

| Mensagem no painel | O que fazer |
|---|---|
| Comando não encontrado | O CLI está fora dos lugares do passo 2 |
| Sem resposta. Confira o login | Rode de novo o teste do passo 2 e refaça o login |
| Nenhum limite informado | A conta não tem plano com limite, ou o formato do CLI mudou |
| Resposta em formato inesperado | O formato mudou. Abra uma issue sem dados da conta |
| Arquivo do Muse não encontrado | Veja [Conectar o Muse](#conectar-o-muse) |
| Aguardando o Muse atualizar | O limite renovou e o Muse ainda não gravou o arquivo novo |

Para terminar, avise a pessoa que "Abrir ao iniciar o Mac" fica no botão direito da aba.

### Conectar o Muse

O Muse não tem CLI. Quem grava o uso é o próprio Muse, por uma tarefa programada no app dele para Mac. Peça para a pessoa colar isto no Muse:

> Crie uma tarefa programada que, de hora em hora, grave o meu uso atual no arquivo ~/Developer/muse-quota/quota.json do meu Mac, neste formato: {"weekly_usage_percent": 19, "weekly_limit_resets_at": "2027-01-03T09:08:00-03:00", "updated_at": "2026-12-29T13:40:00-03:00"}. Use os valores reais, datas em ISO 8601 com fuso e sem frações de segundo. Grave uma vez agora.

Depois repita o teste do passo 2. Se o arquivo ficar 2 horas ou mais sem atualizar, o painel mostra há quanto tempo.

### Atualizar

```bash
git -C ~/Developer/fuel pull && ~/Developer/fuel/build.sh && pkill -x Fuel; open ~/Applications/Fuel.app
```

### Remover

Se "Abrir ao iniciar o Mac" estiver ligado, desligue antes no botão direito da aba.

```bash
pkill -x Fuel; rm -rf ~/Applications/Fuel.app; defaults delete local.fuel
```

---

O Copilot é lido por um endereço interno do GitHub, sem documentação pública, e pode parar de funcionar sem aviso. O Fuel é um projeto independente, sem ligação com Anthropic, Google, GitHub ou Meta.
