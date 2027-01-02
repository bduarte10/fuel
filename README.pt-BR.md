<div align="center">

<img src="docs/icone.png" width="96" alt="Ícone do Fuel">

# Fuel

**Seus limites de IA no notch do Mac.**

Veja quanto ainda resta no Claude, no Copilot e nos outros antes de ficar sem.

<img src="docs/fuel.webp" width="100%" alt="O notch mostra o ícone e a % restante ao abrir o Claude, o Antigravity e o Copilot; o clique abre o painel com todos os limites; a aba lateral mostra os mesmos dados">

Grátis · Código aberto · macOS 13 ou mais novo

[English](README.md) · **Português**

</div>

- **Aparece na hora certa.** Você abre um app de IA e o notch mostra quanto resta. Segundos depois, some sozinho.
- **Tudo em um clique.** O painel traz cada limite e quando ele renova.
- **No notch ou na lateral.** Se o seu Mac não tem notch, o Fuel vira uma aba discreta na borda da tela.
- **Leve e sem senha.** O app tem menos de 1 MB, usa cerca de 25 MB de memória e aproveita o login que já está no seu Mac.

Claude, Codex, Antigravity, Copilot, Muse, Muse Code, Grok e MiniMax já vêm prontos. Usa outro? O seu agente [adiciona](#adicionar-outro-serviço) na instalação.

Muse Code, Grok e MiniMax são novos e ainda não foram testados com uma conta real. Se algum número parecer errado, [abra uma issue](https://github.com/bduarte10/fuel/issues).

## Instalar

Abra o seu agente (Claude Code, Antigravity, Copilot CLI ou outro que rode comandos no Mac) e peça:

> Instale o Fuel no meu Mac seguindo o README de https://github.com/bduarte10/fuel

Ele cuida do resto e só chama você para fazer login, se faltar algum.

## Usar

| | |
|---|---|
| **Passe o mouse** | Mostra a % restante, no notch ou na aba |
| **Clique** | Abre o painel completo |
| **Clique com o botão direito** | Atualiza, alterna entre **Dynamic Island** e **Aba lateral**, muda de lado ou de monitor, centraliza na vertical, abre junto com o Mac ou sai |
| **Arraste a aba** | Sobe, desce, troca de lado ou de monitor |

Em Macs com notch, o padrão é a Dynamic Island; nos outros, a aba lateral. Em tela sem notch, a ilha vira uma pílula discreta no topo.

Só aparecem as IAs abertas no momento, no app ou no terminal. Se nenhuma estiver aberta, aparecem todas. O MiniMax é usado dentro de outras ferramentas, então aparece sempre, a não ser que o app dele esteja instalado.

As cores mostram o que resta: verde a partir de 50%, amarelo abaixo de 50% e vermelho abaixo de 20%. Para não pesar, a ilha consulta só a IA que você está usando: ao focar o app e a cada 10 minutos. As outras são lidas quando você abre o painel. A aba lateral, que fica sempre à vista, lê todas as abertas a cada 10 minutos. Com a tela apagada, nada é consultado.

Pelo terminal, `defaults write local.fuel mode island` ativa a Dynamic Island e `edge` volta para a aba. Depois, reinicie o app.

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

### 2. Escolher os serviços

Pergunte quais serviços de IA com limite de uso a pessoa tem. Não suponha que sejam os da imagem acima: ela pode usar só um deles, ou nenhum.

Estes já vêm prontos. Teste só os que ela citou. Para qualquer outro, veja [Adicionar outro serviço](#adicionar-outro-serviço).

| id | Teste | Funciona se | Se falhar |
|---|---|---|---|
| `claude` | `claude -p /usage --output-format json --no-session-persistence --strict-mcp-config --safe-mode < /dev/null` | `result` tem linhas como `Current session: 38% used` | [Instale](https://code.claude.com/docs/en/setup) e peça para a pessoa abrir `claude` e entrar com a assinatura. Chave de API não tem esses limites |
| `codex` | `codex login status` | Mostra `Logged in using ChatGPT` | [Instale](https://learn.chatgpt.com/docs/codex/cli) e peça para a pessoa rodar `codex login` e entrar com a conta do ChatGPT. Chave de API não tem esses limites |
| `antigravity` | `agy usage --json` | `command.data.groups` tem itens | [Instale](https://antigravity.google/docs/cli/install) e peça para a pessoa abrir `agy` e entrar |
| `copilot` | `gh api /copilot_internal/user --jq .quota_snapshots` | Mostra `premium_interactions` | [Instale](https://cli.github.com) e peça para a pessoa rodar `gh auth login` com a conta que tem o Copilot |
| `muse` | `cat ~/Developer/muse-quota/quota.json` | Mostra `weekly_usage_percent` | Veja [Conectar o Muse](#conectar-o-muse) |
| `muse-code` | `muse --help` e, só se ele listar o comando `usage`, `muse usage --json` | `allowance` tem `window` ou `weekly` | Instale com `brew install --cask muse-code`, ou atualize para a 1.4.13 ou mais nova, e peça para a pessoa rodar `muse login`. Não rode `muse usage` em versões antigas: elas podem enviar isso ao modelo como pergunta |
| `grok` | `grok usage --json` | `status` é `ok` e `usedPercent` aparece | Precisa da versão 2. [Instale](https://docs.grok.com/build/whats-new) ou rode `grok update --channel unified`, e peça para a pessoa rodar `grok login` |
| `minimax` | `mmx quota show --output json` | `model_remains` tem itens | [Instale](https://github.com/MiniMax-AI/cli) e peça para a pessoa rodar `mmx auth login` e escolher OAuth. Chave de API avulsa não tem esses limites |

No `muse-code`, no `grok` e no `minimax`, que ainda não foram testados com uma conta real, compare também os números com os que o serviço mostra para a pessoa.

O Fuel não herda o PATH nem as variáveis do seu shell. Rode cada teste no mesmo ambiente dele, com este começo:

```bash
env -i HOME="$HOME" USER="$USER" PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" gh api /copilot_internal/user --jq .quota_snapshots
```

Se o teste só passar fora desse ambiente, o CLI está em outra pasta. Crie um link:

```bash
mkdir -p ~/.local/bin && ln -s "$(/usr/bin/which claude)" ~/.local/bin/claude
```

Se ainda falhar por falta do `node`, como em instalações pelo nvm, crie um link para ele do mesmo jeito.

### 3. Instalar

```bash
git clone https://github.com/bduarte10/fuel.git ~/Developer/fuel
~/Developer/fuel/build.sh
```

O script compila e instala em `~/Applications/Fuel.app`.

### 4. Mostrar só os serviços escolhidos

Troque a lista pelos ids do passo 2, incluindo os que você adicionou:

```bash
defaults write local.fuel providers -array claude copilot
```

Não pule este passo: sem ele, os serviços prontos podem aparecer mesmo que a pessoa não use. Muse Code, Grok e MiniMax são a exceção: só aparecem se o CLI estiver instalado. Para desfazer, rode `defaults delete local.fuel providers`.

### 5. Abrir e conferir

```bash
pkill -x Fuel; env -i /usr/bin/open ~/Applications/Fuel.app; sleep 2; pgrep -x Fuel
```

O último comando precisa mostrar um número. Espere uns 20 segundos e peça para a pessoa clicar no notch ou, em Macs sem notch, na aba da borda direita da tela, no meio da altura. Só aparecem os serviços abertos, no app ou no terminal, então abra antes cada um dos escolhidos. Cada um deve mostrar porcentagens.

| Mensagem no painel | O que fazer |
|---|---|
| Comando não encontrado | O CLI ou o `node` está fora das pastas do passo 2, ou falta `chmod +x` no script adicionado |
| Sem resposta. Confira o login | Rode de novo o teste do serviço e refaça o login |
| Nenhum limite informado | A conta não tem plano com limite, ou o formato do CLI mudou |
| Resposta em formato inesperado | O formato mudou. Abra uma issue sem dados da conta |
| Arquivo do Muse não encontrado | Veja [Conectar o Muse](#conectar-o-muse) |
| Atualize o Muse Code | Atualize o CLI `muse` para a 1.4.13 ou mais nova |
| Aguardando o Muse atualizar, ou o serviço | O limite renovou e a fonte ainda traz o número antigo |

Para terminar, avise a pessoa que "Abrir ao iniciar o Mac" fica no botão direito da aba ou da ilha.

### Adicionar outro serviço

Cada arquivo executável em `~/.config/fuel` vira um serviço no painel. O nome do arquivo é o nome que aparece, e o id é esse nome em minúsculas. Se houver um app com o mesmo nome em `/Applications`, o ícone dele é usado e o serviço só aparece com ele aberto.

Com uns seis serviços o painel pode passar da altura da tela, então adicione só os que a pessoa acompanha.

1. Construa a conexão a partir de uma destas fontes, nesta ordem: um comando do CLI oficial, um arquivo que o app já grava no Mac, ou uma tarefa programada no próprio app que grave o uso em um arquivo, como no [Muse](#conectar-o-muse). Não use cookies, tokens nem a sessão do navegador. Se nenhuma servir, diga à pessoa que esse serviço não dá para mostrar, e não invente números.
2. Crie a pasta (`mkdir -p ~/.config/fuel`) e nela um script com o nome do serviço. A primeira linha é `#!/bin/zsh`, ou a do interpretador que usar. Ele precisa terminar em até 45 segundos, sair com código 0 e escrever só este JSON:

```json
{"quotas": [{"label": "Semana", "remaining": 72, "resets_at": "2027-01-03T09:00:00-03:00"}]}
```

- `label`: nome curto do limite. Até 4 ou 5 por serviço.
- `remaining`: quanto **resta**, de 0 a 100. Se a fonte informa o que foi usado, faça 100 menos o valor.
- `resets_at`: quando renova, em ISO 8601 com fuso e sem frações de segundo. Opcional.

Se a fonte for um arquivo, saia com código 1 quando ele tiver mais de 2 horas. Assim o painel não mostra um número velho como atual.

3. Dê permissão e teste no mesmo ambiente em que o Fuel vai rodar:

```bash
chmod +x ~/.config/fuel/NomeDoServico
env -i HOME="$HOME" USER="$USER" PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" ~/.config/fuel/NomeDoServico < /dev/null
```

4. Compare os números com os que o serviço mostra para a pessoa. Depois siga para [Mostrar só os serviços escolhidos](#4-mostrar-só-os-serviços-escolhidos), incluindo o id novo.

### Conectar o Muse

Este é o app Muse, não o Muse Code. Ele não tem CLI. Quem grava o uso é o próprio Muse, por uma tarefa programada no app dele para Mac. Peça para a pessoa colar isto no Muse:

> Crie uma tarefa programada que, de hora em hora, grave o meu uso atual no arquivo ~/Developer/muse-quota/quota.json do meu Mac, neste formato: {"weekly_usage_percent": 19, "weekly_limit_resets_at": "2027-01-03T09:08:00-03:00", "updated_at": "2026-12-29T13:40:00-03:00"}. Use os valores reais, datas em ISO 8601 com fuso e sem frações de segundo. Grave uma vez agora.

Depois repita o teste do passo 2. Se o arquivo ficar 2 horas ou mais sem atualizar, o painel mostra há quanto tempo.

### Atualizar

```bash
git -C ~/Developer/fuel pull && ~/Developer/fuel/build.sh && pkill -x Fuel; env -i /usr/bin/open ~/Applications/Fuel.app
```

### Remover

Se "Abrir ao iniciar o Mac" estiver ligado, desligue antes no botão direito da aba ou da ilha.

```bash
pkill -x Fuel; rm -rf ~/Applications/Fuel.app; defaults delete local.fuel
```

Os serviços adicionados ficam em `~/.config/fuel`. Apague essa pasta também, se não for usar de novo.

---

O Copilot é lido por um endereço interno do GitHub, sem documentação pública, e pode parar de funcionar sem aviso. O Fuel é um projeto independente, sem ligação com Anthropic, OpenAI, Google, GitHub, Meta, SpaceXSI ou MiniMax.
