<div align="center">

<img src="docs/icone.png" width="96" alt="Fuel icon">

# Fuel

**Your AI limits in your Mac's notch.**

See how much you have left on Claude, Copilot and the others before you run out.

<img src="docs/fuel-en.webp" width="100%" alt="The notch shows the icon and the % left when Claude, Antigravity and Copilot are opened; a click opens the panel with every limit; the side tab shows the same data">

Free · Open source · macOS 13 or later

**English** · [Português](README.pt-BR.md)

</div>

- **Shows up at the right time.** Open an AI app and the notch shows how much is left. A few seconds later, it hides on its own.
- **Everything in one click.** The panel lists each limit and when it resets.
- **In the notch or on the side.** If your Mac has no notch, Fuel becomes a small tab on the edge of the screen.
- **Light, with no password.** The app is under 1 MB, uses about 25 MB of memory and relies on the logins already on your Mac.

Claude, Codex, Antigravity, Copilot, Muse, Muse Code, Grok and MiniMax work out of the box. Use something else? Your agent can [add it](#add-another-service) during the install.

Muse Code, Grok and MiniMax are new and have not been tested with a real account yet. If a number looks wrong, [open an issue](https://github.com/bduarte10/fuel/issues).

## Install

Open your agent (Claude Code, Antigravity, Copilot CLI or any other that can run commands on your Mac) and ask:

> Install Fuel on my Mac following the README at https://github.com/bduarte10/fuel

It handles the rest and only calls you if a login is missing.

## Use

| | |
|---|---|
| **Hover** | Shows the % left, in the notch or on the tab |
| **Click** | Opens the full panel |
| **Right-click** | Refresh, switch between **Dynamic Island** and **Side tab**, change side or display, center vertically, open at login or quit |
| **Drag the tab** | Move it up, down, to the other side or to another display |

On Macs with a notch, the default is Dynamic Island; on the others, the side tab. On a display without a notch, the island becomes a small pill at the top.

Only the AIs that are open right now appear, whether in the app or in the terminal. If none is open, they all appear. MiniMax is used from inside other tools, so it always appears, unless its app is installed.

The colors show what is left: green from 50%, yellow below 50% and red below 20%. To stay light, the island only checks the AI you are using: when you focus the app and every 10 minutes. The others are read when you open the panel. The side tab, which is always visible, reads every open AI every 10 minutes. With the display off, nothing is checked.

The interface is in Portuguese if that is your Mac's first language, and in English otherwise.

From the terminal, `defaults write local.fuel mode island` turns on Dynamic Island and `edge` goes back to the tab. Restart the app afterwards.

---

## Instructions for the agent

Follow them in order. Rules:

- Never ask for, read or copy passwords or tokens. The person logs in, through each CLI's official flow.
- Do not install a CLI or create an account unless the person confirms they use that service.
- Fuel has no settings screen. Everything is done with the commands below.

### 1. Requirements

macOS 13 or later and the Command Line Tools:

```bash
sw_vers -productVersion
xcode-select -p
```

If the second command fails, run `xcode-select --install` and wait for the person to finish in the window that opens.

### 2. Choose the services

Ask which AI services with usage limits the person has. Do not assume they are the ones in the image above: they may use only one of them, or none.

These work out of the box. Test only the ones they mentioned. For any other, see [Add another service](#add-another-service).

| id | Test | It works if | If it fails |
|---|---|---|---|
| `claude` | `claude -p /usage --output-format json --no-session-persistence --strict-mcp-config --safe-mode < /dev/null` | `result` has lines like `Current session: 38% used` | [Install it](https://code.claude.com/docs/en/setup) and ask the person to open `claude` and sign in with their subscription. API keys do not have these limits |
| `codex` | `codex login status` | Shows `Logged in using ChatGPT` | [Install it](https://learn.chatgpt.com/docs/codex/cli) and ask the person to run `codex login` and sign in with their ChatGPT account. API keys do not have these limits |
| `antigravity` | `agy usage --json` | `command.data.groups` has items | [Install it](https://antigravity.google/docs/cli/install) and ask the person to open `agy` and sign in |
| `copilot` | `gh api /copilot_internal/user --jq .quota_snapshots` | Shows `premium_interactions` | [Install it](https://cli.github.com) and ask the person to run `gh auth login` with the account that has Copilot |
| `muse` | `cat ~/Developer/muse-quota/quota.json` | Shows `weekly_usage_percent` | See [Connect Muse](#connect-muse) |
| `muse-code` | `muse --help`, and only if it lists the `usage` command, `muse usage --json` | `allowance` has `window` or `weekly` | Install it with `brew install --cask muse-code`, or update it to 1.4.13 or later, and ask the person to run `muse login`. Do not run `muse usage` on older versions: they can send it to the model as a prompt |
| `grok` | `grok usage --json` | `status` is `ok` and `usedPercent` is there | Requires version 2. [Install it](https://docs.grok.com/build/whats-new) or run `grok update --channel unified`, and ask the person to run `grok login` |
| `minimax` | `mmx quota show --output json` | `model_remains` has items | [Install it](https://github.com/MiniMax-AI/cli) and ask the person to run `mmx auth login` and pick OAuth. Pay-as-you-go API keys do not have these limits |

For `muse-code`, `grok` and `minimax`, which have not been tested with a real account, also compare the numbers with the ones the service shows the person.

Fuel does not inherit your shell's PATH or variables. Run each test in the same environment it uses, with this prefix:

```bash
env -i HOME="$HOME" USER="$USER" PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" gh api /copilot_internal/user --jq .quota_snapshots
```

If the test only passes outside that environment, the CLI is in another folder. Create a link:

```bash
mkdir -p ~/.local/bin && ln -s "$(/usr/bin/which claude)" ~/.local/bin/claude
```

If it still fails because `node` is missing, as with nvm installs, create a link to it the same way.

### 3. Install

```bash
git clone https://github.com/bduarte10/fuel.git ~/Developer/fuel
~/Developer/fuel/build.sh
```

The script compiles and installs to `~/Applications/Fuel.app`.

### 4. Show only the chosen services

Replace the list with the ids from step 2, including any you added:

```bash
defaults write local.fuel providers -array claude copilot
```

Do not skip this step: without it, the built-in services can appear even if the person does not use them. Muse Code, Grok and MiniMax are the exception: they only appear if their CLI is installed. To undo it, run `defaults delete local.fuel providers`.

### 5. Open and check

```bash
pkill -x Fuel; env -i /usr/bin/open ~/Applications/Fuel.app; sleep 2; pgrep -x Fuel
```

The last command must print a number. Wait about 20 seconds and ask the person to click the notch or, on Macs without one, the tab on the right edge of the screen, halfway down. Only services that are open appear, in the app or in the terminal, so open each of the chosen ones first. Each one must show percentages.

| Message in the panel | What to do |
|---|---|
| Command not found | The CLI or `node` is outside the folders in step 2, or the added script needs `chmod +x` |
| No response. Check your login | Run the service's test again and log in again |
| No limits reported | The account has no plan with limits, or the CLI's format changed |
| Unexpected response format | The format changed. Open an issue without any account data |
| Muse file not found | See [Connect Muse](#connect-muse) |
| Update Muse Code | Update the `muse` CLI to 1.4.13 or later |
| Waiting for Muse, or the service, to update | The limit has reset and the source still has the old number |

To finish, tell the person that "Open at login" is in the right-click menu of the tab or the island.

### Add another service

Each executable file in `~/.config/fuel` becomes a service in the panel. The file name is the name shown, and the id is that name in lowercase. If there is an app with the same name in `/Applications`, its icon is used and the service only appears while that app is open.

With about six services the panel can get taller than the screen, so add only the ones the person keeps an eye on.

1. Build the connection from one of these sources, in this order: a command from the official CLI, a file the app already writes on the Mac, or a scheduled task in the app itself that writes the usage to a file, as with [Muse](#connect-muse). Do not use cookies, tokens or the browser session. If none of them works, tell the person this service cannot be shown, and do not make up numbers.
2. Create the folder (`mkdir -p ~/.config/fuel`) and, in it, a script named after the service. The first line is `#!/bin/zsh`, or the one for the interpreter you use. It must finish within 45 seconds, exit with code 0 and print only this JSON:

```json
{"quotas": [{"label": "Weekly", "remaining": 72, "resets_at": "2027-01-03T09:00:00-03:00"}]}
```

- `label`: short name of the limit. Up to 4 or 5 per service.
- `remaining`: how much is **left**, from 0 to 100. If the source reports what was used, take 100 minus that value.
- `resets_at`: when it resets, in ISO 8601 with a time zone and no fractions of a second. Optional.

If the source is a file, exit with code 1 when it is more than 2 hours old. That way the panel does not show an old number as current.

3. Make it executable and test it in the same environment Fuel will use:

```bash
chmod +x ~/.config/fuel/ServiceName
env -i HOME="$HOME" USER="$USER" PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" ~/.config/fuel/ServiceName < /dev/null
```

4. Compare the numbers with the ones the service shows the person. Then go to [Show only the chosen services](#4-show-only-the-chosen-services), including the new id.

### Connect Muse

This is the Muse app, not Muse Code. It has no CLI, so Muse itself records the usage, through a scheduled task in its Mac app. Ask the person to paste this into Muse:

> Create a scheduled task that, every hour, writes my current usage to the file ~/Developer/muse-quota/quota.json on my Mac, in this format: {"weekly_usage_percent": 19, "weekly_limit_resets_at": "2027-01-03T09:08:00-03:00", "updated_at": "2026-12-29T13:40:00-03:00"}. Use the real values, and dates in ISO 8601 with a time zone and no fractions of a second. Write it once now.

Then repeat the test from step 2. If the file goes 2 hours or more without an update, the panel shows how long ago it was.

### Update

```bash
git -C ~/Developer/fuel pull && ~/Developer/fuel/build.sh && pkill -x Fuel; env -i /usr/bin/open ~/Applications/Fuel.app
```

### Remove

If "Open at login" is on, turn it off first in the right-click menu of the tab or the island.

```bash
pkill -x Fuel; rm -rf ~/Applications/Fuel.app; defaults delete local.fuel
```

The services you added are in `~/.config/fuel`. Delete that folder too if you will not use it again.

---

Copilot is read through an internal GitHub endpoint with no public documentation, and it can stop working without notice. Fuel is an independent project, not affiliated with Anthropic, OpenAI, Google, GitHub, Meta, SpaceXSI or MiniMax.
