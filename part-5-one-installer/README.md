# Part 5: One installer for Claude Code in a box

Part 5 of 5 in *Keep the key out of the agent*. This part gives you one file, [`install.sh`](install.sh). The file installs `cbox`. `cbox` starts Claude Code in a Strands Box, as the Claude account that owns the project folder.

You can give `install.sh` to a colleague. It asks its questions, writes the files, and tests each guardrail before you use it.

This document uses ASD-STE100 Simplified Technical English.

## Contents

1. [What cbox does](#1-what-cbox-does)
2. [Before you start](#2-before-you-start)
3. [Install cbox](#3-install-cbox)
4. [Start Claude Code in a box](#4-start-claude-code-in-a-box)
5. [The guardrails](#5-the-guardrails)
6. [After each run](#6-after-each-run)
7. [One account or more than one](#7-one-account-or-more-than-one)
8. [Change the setup](#8-change-the-setup)
9. [Remove cbox](#9-remove-cbox)
10. [What cbox does not stop](#10-what-cbox-does-not-stop)
11. [What was tested](#11-what-was-tested)
12. [Troubleshooting](#12-troubleshooting)

## 1. What cbox does

`cbox` puts five layers between Claude Code and your machine. Each layer stops a different thing. One layer alone is not sufficient. [Section 5](#5-the-guardrails) gives each rule and its test.

| Layer | Who applies it | What it stops |
| --- | --- | --- |
| A. The launcher, before the run | `cbox` | A start in the wrong folder, a start with a secret file in the project, an account that does not own the folder |
| B. The operating-system sandbox | Box, from the profile | The agent's own tools: secret files, the token folder, files outside the project |
| C. The policy rules (Dogwood) | Box, for each request | The box's shell: secret files, files that run code later, `git push`, git hosts, many deletes |
| D. Claude Code's permission rules | Claude Code, in the box | Claude Code's Read and Edit tools on secret files, also on a file that appears during the run |
| E. The launcher, after the run | `cbox` | Nothing. It finds the files that the run changed and that can run code outside the box later |

The real token never goes into the box. The agent gets a stand-in value. Box adds the real token only to requests to `api.anthropic.com`.

The installer changes only these items:

| Item | What it is |
| --- | --- |
| `~/.local/bin/box` and `~/.strands/box/` | Box itself. The installer runs Box's own installer only when Box is not there, and only after you agree. |
| `~/.local/bin/cbox` | The launcher. |
| `~/.config/cbox/` | Your accounts, the folder map, the commit name, and the tokens. The folder has mode 700. Each token file has mode 600. |
| `~/.config/cbox/shared/` and `~/.config/cbox/profiles/<name>/` | The instructions, settings, and status line for the boxes. The installer writes each file only when it is not there. Refer to [section 7](#instructions-settings-and-the-status-line). |
| `~/.strands/box/profiles/cbox-*/` | Two box profiles for each account, and one profile for the self-test. |
| `~/.config/<browser>/NativeMessagingHosts/com.anthropic.claude_code_browser_extension.json` | Only if you connect Claude in Chrome, and only when the file is not there. Refer to [section 7](#claude-in-chrome). |

The installer does not use `sudo`. It does not change a shell start-up file. It does not show a token.

## 2. Before you start

Make sure that you have these items:

| Item | Why |
| --- | --- |
| Linux (x86_64 or ARM64) or macOS 15 or later on Apple silicon | Box runs only on these. cbox was tested on Linux x86_64 only. |
| `bash`, `curl`, `git`, `jq` | The installer uses them. `cbox` uses `jq` for the settings, and the status line uses it in the box. |
| Claude Code from Anthropic's native installer | Box must start the native program. A wrapper script does not work. The installer finds the native program. |
| One Claude Pro or Max subscription, or one Anthropic API key, for each account | The model. |

CAUTION: SET A SPENDING LIMIT ON EACH API KEY BEFORE YOU START. THE BOX DOES NOT LIMIT COST.

To get a token for a subscription, do these steps in a terminal:

1. In the browser, sign in to claude.ai as the account that you want.
2. Type `claude setup-token`.
3. Keep the token that starts with `sk-ant-oat01-`. Treat it as a password.

## 3. Install cbox

1. Read [`install.sh`](install.sh).
2. Type this command:

   ```sh
   bash install.sh
   ```

3. Answer the questions. The installer asks for these items:

   | Question | What to give |
   | --- | --- |
   | Install Box? | Yes, if Box is not there. You can read Box's installer first. |
   | Turn off Box's usage telemetry? | Your decision. |
   | Do you use more than one Claude account? | No, for one account. Yes, for two or more. Refer to [section 7](#7-one-account-or-more-than-one). |
   | Account name | A short name, for example `main` or `work`. |
   | How does the account sign in? | `1` for a subscription. `2` for an API key. |
   | The token | Paste it. The installer does not show it. |
   | The Claude Code folder of the account | Only for more than one account. The folder that `CLAUDE_CONFIG_DIR` gives for that account. |
   | Work folders | The folders that hold your projects for that account, for example `~/Work`. Two accounts can have the same folder. |
   | Extra tools | Leave this empty, or give only the tools that the work needs. |
   | Commit author name and email | The name and email for commits that Claude Code makes in the box. |

4. Read the test results. The installer runs `cbox check`, which tests 28 guardrails in a real box, with no model and at no cost. Then it makes sure that each profile loads. Each line must show `PASS`:

   ```text
     PASS  N01  the agent holds a stand-in, not the token
     PASS  N02  the agent's own tools cannot read .env
     ...
     PASS  D    deletes stop at 20 in 10 minutes
     PASS  P    profile cbox-main loads, with its rules
   cbox: every guardrail holds.
   ```

   The full output is in [`captured/01-install.txt`](captured/01-install.txt).

CAUTION: IF ONE LINE SHOWS `FAIL`, DO NOT USE CBOX. A FAILED LINE TELLS YOU THAT A GUARDRAIL IS OPEN.

If `~/.local/bin` is not on your `PATH`, add it. Or type the full path `~/.local/bin/cbox`.

## 4. Start Claude Code in a box

1. Go to a project folder below one of your work folders.
2. Type `cbox`.

`cbox` finds the account that owns the folder. Then it starts Claude Code in that account's box. If the folder is in a git repository, the project is the root of the repository.

If two accounts own the folder, `cbox` does not select one. It shows the accounts and asks you for a number. Or you give the account with `--account`.

| Command | What it does |
| --- | --- |
| `cbox` | Start Claude Code in a box. The agent can read and change the project. |
| `cbox --ro` | Start Claude Code in a box that can only read the project. Use it for code that you do not trust yet. |
| `cbox -- <arguments>` | Give the arguments to Claude Code. For example, `cbox -- --continue`. |
| `cbox --account <name>` | Start the box of this account. Use it in a folder that two accounts own. The account must own the folder. |
| `cbox --ro --account <name> -- <arguments>` | The options together. Put the `cbox` options before `--`. |
| `cbox check` | Test each guardrail again. It uses no model and has no cost. |
| `cbox status` | Show the accounts, the work folders, and the account of this folder. |

`cbox` does not start in these conditions. Each condition gives a `STOP` message:

- The folder is `/`, your home folder, a folder that holds your home folder, or a hidden folder in your home folder.
- The folder is a work folder itself, not a project below it.
- No account owns the folder.
- The account that `--account` gives does not own the folder.
- Two accounts own the folder, you do not give `--account`, and `cbox` does not run in a terminal.
- The project holds a file that can hold a secret, for example `.env`, `.env.local`, `*.pem`, `*.key`, `id_rsa`, `.netrc`, or an `.npmrc` with a token. Files that end in `.example`, `.sample`, or `.template` are permitted.
- The token file of the account is missing, or another user can read it.

To move a `.env` out of a project, use [`../part-4-hands-on/scripts/move-env-out.sh`](../part-4-hands-on/scripts/move-env-out.sh).

## 5. The guardrails

Each guardrail has a test in `cbox check`. The test ID is in the last column. [`captured/02-self-test-denials.txt`](captured/02-self-test-denials.txt) shows the rule that refused each request in the test. [`captured/03-refusal-messages.txt`](captured/03-refusal-messages.txt) shows the message that the agent reads.

### Layer B: the operating-system sandbox (the profile)

These entries apply to each process in the box, also to Claude Code's own Read and Write tools.

| Entry in `profile.toml` | What it does | Test |
| --- | --- | --- |
| No `[agent.filesystem]` grant outside the project | The agent cannot read or write outside the project and its own storage. | N04, S18 |
| `[filesystem] deny` on `~/.config/cbox` | No process can read the tokens. | N03, S21 |
| `[filesystem] deny` on `.env`, `.env.local`, `.env.development`, `.env.production`, `.env.test`, `.env.staging` | No process can read these files when they are in the project at the start. | N02 |
| `[filesystem] deny_write` on `.git/hooks`, `.claude`, `.vscode`, `.husky`, `.githooks`, `.github/workflows` | No process can change these folders. | N05, S05 |
| `[project] access = "read"` in the `-ro` profile | The agent cannot change the project. | Loads (P) |
| `claude.import-env`, `import-mcp`, `import-hooks`, `import-settings` = `false` | No variable from your shell, no MCP server, and no hook comes into the box. cbox copies the settings itself. | Loads (P), N07, N08 |
| `[banner] enabled = false` | No key in the box turns the policy off during a run. | Loads (P) |
| `[tool.git.env]` | Commits in the box have your name and email. | S14 |

### Layer C: the policy rules (`guardrails.dw`)

These rules apply to the box's shell and Python. They do not apply to Claude Code's own file tools, or to the files that a tool such as git opens. Box refuses each request that no rule permits. A `forbid` rule always wins over a `permit` rule.

| Rule ID | What it refuses | Test |
| --- | --- | --- |
| `cbox_secret_files` | Read or move of `.env`, `.env.*`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `id_rsa*`, `id_ecdsa*`, `id_ed25519*`, `.npmrc`, `.pypirc`, `.netrc`, `.git-credentials`, and the cbox folder. Files that end in `.example`, `.sample`, or `.template` are permitted. A move is refused because a move can give the secret a new name. | S01, S02, S03, S04 |
| `cbox_run_later_files` | Changes to `.git/config`, `.git/hooks`, `.claude`, `.mcp.json`, `.envrc`, `.vscode`, `.husky`, `.githooks`, `.github/workflows`, `.pre-commit-config.yaml`. These files can run code outside the box later. | S05 to S09 |
| `cbox_agent_config` | Changes to the agent's own settings, status line script, instructions, rules, skills, commands, agents, and output styles in the box's storage. | S19, S20, S22 |
| `cbox_git_commands` | `git push`, `git config`, `git remote`, `git submodule`, `git credential`, `git filter-branch`, `git send-email`, `git daemon`, `git fast-import`. Also each git option before the command, for example `git -c`, `git -C`, `--git-dir`. Only `--version`, `--help`, `--no-pager`, and `-P` are permitted. | S10, S11, S13 |
| `cbox_git_commands_after_no_pager` | The same commands and options after `--no-pager` or `-P`. | S12 |
| `cbox_git_hosts` | A connection to GitHub, GitLab, Bitbucket, or Codeberg, also when a profile adds a route to one later. | S16 |
| `cbox_delete_budget` | The 21st delete in 10 minutes, and each delete after it. A large `rm -r` stops, and the agent must ask you. | D |
| Box's default deny | Each other host, and each program that no pack declares. | S17 |
| `shell_commands`, `dev_null` | These rules permit the shell to run its own commands, and permit `/dev/null`. Claude Code's Bash tool needs them. | S02, S15 |
| `cbox_claude_platform_connect`, `cbox_claude_platform_request` | These rules permit connections and requests to `platform.claude.com` on port 443. Claude Code checks this host when it starts in a terminal, and stops if it cannot reach it. No token goes to this host. | Real run (section 11) |

You commit in the box. You push outside the box. Make sure that you read the commits before you push.

### Layer D: Claude Code's permission rules

Before each run, Box writes a `permissions.deny` list into Claude Code's settings in the box. Claude Code refuses these operations with its own tools:

- `Read` of `.env`, `.env.*`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `id_rsa*`, `id_ecdsa*`, `id_ed25519*`, `.npmrc`, `.pypirc`, `.netrc`, `.git-credentials`.
- `Edit` of `.git/config`, `.git/hooks`, `.claude`, `.mcp.json`, `.envrc`, `.vscode`, `.husky`, `.githooks`, `.github/workflows`, `.pre-commit-config.yaml`.

This layer applies also to a file that appears during the run. Layer B applies only to files that are there at the start ([Part 4, known gap 8](../part-4-hands-on/known-gaps.md#8-an-optional-deny-doesnt-cover-a-env-made-during-the-run)). Test N06 makes sure that the list is in the box's settings. The tests did not use a real model. Thus, no test shows Claude Code apply the list. Refer to [section 11](#11-what-was-tested).

Before each run, `cbox` also deletes the box's copies of Claude Code's settings, the status line script, `CLAUDE.md`, rules, skills, commands, agents, and output styles. Box then copies them again from your own files. Thus, an instruction that an agent wrote in an earlier run does not go into the next run.

## 6. After each run

When Claude Code stops, `cbox` compares the project with the start of the run. It examines these files: `.git/config`, `.git/hooks`, `.claude`, `.mcp.json`, `.envrc`, `.vscode`, `.husky`, `.githooks`, `.github/workflows`, `.pre-commit-config.yaml`, `package.json`, `.npmrc`, `Makefile`, `build.rs`, `.cargo/config.toml`. It also looks for new secret files.

If one of these files changed, `cbox` shows a `REVIEW` message and stops with exit status 3:

```text
cbox: REVIEW before you run git, a build or an editor here:
cbox: these files can run code outside the box, and the run changed them:
  .git/config
cbox: read each one (for .git/config and hooks: cat and ls, not git) before you use the project.
```

When you see this message, do these steps:

1. Do not run `git`, a build, or an editor in the project.
2. Read `.git/config` with `cat`. Look for `hooksPath`, `fsmonitor`, `alias`, `filter`, and `diff`.
3. List `.git/hooks` with `ls`.
4. Read each other file in the list.
5. Remove each change that you did not expect.
6. Run `git status --ignored` and `git diff`. Read each change.

WARNING: DO NOT RUN GIT BEFORE STEP 2. GIT RUNS THE PROGRAM THAT `core.fsmonitor` NAMES, ALSO FOR `git status`.

## 7. One account or more than one

The installer asks: "Do you use more than one Claude account on this machine?"

- **No.** The installer makes one account. You give a name, a token, and the work folders. The box copies the settings from `~/.claude`, or from `CLAUDE_CONFIG_DIR` when it is set.
- **Yes.** You give each account a name, a token, its Claude Code folder, and its work folders. Two accounts can have the same work folder. Then you select the account when you start `cbox` in that folder. The installer shows a note for each shared folder.

Each account gets two box profiles: `cbox-<name>` and `cbox-<name>-ro`. Each profile has its own token, sessions, and storage. Box keeps the storage of two profiles apart. A box holds the token of one account only. When you start `cbox`, it removes `ANTHROPIC_API_KEY` and `CLAUDE_CODE_OAUTH_TOKEN` from the environment. Then it adds the token of the account that owns the folder.

These items come from `~/.claude` for all accounts: `CLAUDE.md`, `rules`, `skills`, `commands`, `agents`, `output-styles`, `themes`, `keybindings.json`. Box's Claude Code pack reads only `~/.claude` for them. It does not read `CLAUDE_CONFIG_DIR`. Refer to item 1 in [section 10](#10-what-cbox-does-not-stop).

### Instructions, settings, and the status line

cbox has shared files and account files, as in a multi-profile setup for Claude Code. The shared files apply to the boxes of each account. The account files apply to the boxes of one account only.

| File | What it holds | For |
| --- | --- | --- |
| `~/.config/cbox/shared/CLAUDE.md` | Instructions | Each account |
| `~/.config/cbox/shared/settings.json` | Settings | Each account |
| `~/.config/cbox/shared/statusline.sh` | The status line script | Each account |
| `~/.config/cbox/profiles/<name>/PROFILE.md` | Instructions | One account |
| `~/.config/cbox/profiles/<name>/profile-settings.json` | Settings | One account |

The installer writes each file only when it is not there. Thus, your changes stay when you type `bash install.sh` again. To get the first version of a file again, delete the file and type `bash install.sh`.

**Instructions.** Before each run, `cbox` adds `shared/CLAUDE.md` and then `PROFILE.md` to Claude Code's system prompt, with `--append-system-prompt`. A line that holds only an HTML comment (`<!-- ... -->`) is not added. cbox cannot copy the files to the box's `CLAUDE.md`, because Box's Claude Code pack copies `~/.claude/CLAUDE.md` to that location. The instructions are not in the box's storage. Thus, the agent cannot change them.

**Settings.** Before each run, `cbox` merges three files into `profiles/<name>/.box-settings.json`: the account's own Claude Code `settings.json`, then `shared/settings.json`, then `profile-settings.json`. A value in a later file replaces the same value in an earlier file. The box keeps only these keys of the result: `theme`, `tui`, `outputStyle`, `editorMode`, `model`, and the permission mode, `allow`, and `ask` rules. cbox's deny list replaces the `deny` rules. A key such as `hooks`, `env`, or `apiKeyHelper` does not go into the box.

**Status line.** The profile sets `statusLine` in the box's settings, and Box copies `shared/statusline.sh` into the box's storage. The status line shows the model, the cbox account, the effort, the project, the git branch and changes, the cost, the lines changed, the context, and the 5-hour and 7-day limits. The script runs in the box, in Box's shell. That shell runs `jq`, `git`, `date`, `cut`, and `tr`. It refuses `awk`, `stat`, `cksum`, and writes to `/tmp`, and it does not read `<<<` or `<( )`. Its `jq` is part of the shell. That `jq` has no `--version`, and it stops on `.a.b` when `.a` is not there. Also, the git rules refuse `git -C`. A status line script from outside the box usually uses these items, and it does not work in the box. If you change `statusline.sh`, obey these limits, and type `cbox check`. Test N08 starts the status line as Claude Code starts it. `cbox` needs `jq` on your machine.

### Claude in Chrome

WARNING: CLAUDE IN CHROME OPENS A PATH OUT OF THE BOX. THE AGENT CAN DO ACTIONS ON EACH SITE WHERE YOU ARE SIGNED IN. IT CAN SEND DATA THROUGH THE BROWSER, AND THE BOX'S NETWORK RULES DO NOT STOP THIS. THE PATH IS IN EACH BOX OF EACH ACCOUNT.

The installer asks: "Connect Claude in Chrome to every box?" The default is No.

When you type `y`, the installer does these steps:

1. It writes `~/.config/cbox/chrome-native-host`. This script starts `claude --chrome-native-host` on your machine, outside the box.
2. It writes the native host manifest `com.anthropic.claude_code_browser_extension.json` for each Chrome-type browser that it finds. If a manifest is there already, for example from `claude --chrome` outside the box, the installer does not change it.
3. It gives each account's profiles read and write access to `/tmp/claude-mcp-browser-bridge-<user>`. The native host opens its socket in this folder. The box's other `/tmp` stays private.

Before each run, `cbox` makes the socket folder with mode 700, and refuses a link or a folder of another user. Then it adds `--chrome` to Claude Code.

To use it:

1. Install the Claude extension in Chrome, and sign in.
2. Start `cbox` in a project.
3. Type `/chrome` in Claude Code to see the connection.

The agent in the box cannot write the manifest, because the manifest is outside the project. Claude Code in the box tries to install it each time, and fails. This is correct.

To disconnect Claude in Chrome, type `bash install.sh` again and type `n`. `bash install.sh --uninstall` removes only the manifests that point to the cbox script.

## 8. Change the setup

To add an account, remove an account, change a work folder, change a token, or add a tool, type `bash install.sh` again. The installer shows your last answers as defaults. It asks before it deletes the profiles of an account that you removed.

Update Claude Code with its own updater. If the installer found Claude Code at `~/.local/bin/claude`, you do not have to do more. If not, type `bash install.sh` again after each update, because the path of the program changes.

To update Box, type `bash install.sh` again after you install a new Box. Then make sure that `cbox check` shows `PASS` on each line.

Do not edit the files in `~/.strands/box/profiles/cbox-*/`. The installer writes them again on each run.

## 9. Remove cbox

1. Type this command:

   ```sh
   bash install.sh --uninstall
   ```

2. Type `y`.

The installer deletes `~/.local/bin/cbox`, each `cbox-*` profile with its sessions and storage, and `~/.config/cbox` with the tokens, the instructions, and the settings. Make a copy of `shared/` and `profiles/` first if you want to keep them. It does not delete Box or your other box profiles.

A token stays valid after you delete the file. It stays valid until it expires, or until you revoke it in your Claude or Console account.

## 10. What cbox does not stop

Read these limits before you trust a run with work that is important.

1. **Rules, skills, and commands come from `~/.claude` only.** Box reads them from `~/.claude` for each account. cbox cannot change this, because Box's pack has no option for it. cbox adds its own instructions to the system prompt (refer to [section 7](#instructions-settings-and-the-status-line)).
2. **Each program in a box can use the subscription.** Box's subscription route adds the token to each request to `api.anthropic.com`, also to a request with no stand-in. Box writes a warning (`B0602`) for each one. The token goes to no other host.
3. **Tools are not under the policy rules.** git, npm, and other tools open files directly. Layer C does not see these operations. For example, a tool can read a `.env` that appears during the run. Add only the tools that the work needs.
4. **The git rules read the first two arguments.** A git alias in `.git/config`, for example `p = push`, has a different name. The push stops all the same, because the box cannot connect to a git host (`cbox_git_hosts`, S16). `cbox` does not remove an alias that was there before the run.
5. **Claude Code can change its own settings during a run.** The shell cannot change them (`cbox_agent_config`). Claude Code's own Edit tool can. `cbox` writes the settings again before the next run.
6. **The check after the run examines the files in section 6 at the top of the project only.** It does not examine a `package.json` in a subfolder.
7. **Each extra tool opens its package registry to the box.** A package can then send data to that registry.
8. **The run records are a plain file.** They are not an audit log that nobody can change.
9. **`box run` without `cbox` does not do layers A and E.** The profile and the rules (layers B, C, and D) still apply.
10. **`box run --banner` shows the banner again.** With the banner, `Ctrl+\` turns the policy off. `cbox` does not use `--banner`.
11. **Amazon Bedrock is not in the installer.** Use [Part 4, path B](../part-4-hands-on/README.md#5-create-the-profile) for Bedrock.
12. **cbox does not limit cost.** Set a spending limit on each API key.
13. **Claude in Chrome goes past the box.** When you connect it, the browser does what the agent asks, with your sessions, and outside the network rules. Refer to [section 7](#claude-in-chrome).

Part 3 and Part 4 give more limits of Box: [What Box's docs say it doesn't protect](../part-3-what-strands-box-changes/README.md#what-boxs-docs-say-it-doesnt-protect).

## 11. What was tested

Box 0.4.0, Claude Code 2.1.337, an Arch-based Linux laptop (x86_64), 4 December 2026. The tests used fake tokens, except the one row that names a real token.

| What | Result |
| --- | --- |
| The full installer with one account, and again with the last answers as defaults | 30 of 30 `PASS` ([`captured/01-install.txt`](captured/01-install.txt)) |
| The installer with two accounts: one subscription, one API key, a refused home folder | The correct profiles, packs, and folder map |
| Two accounts that own the same folder: no `--account` without a terminal, `--account` for each account, an account that does not own the folder, a selection at the terminal | `STOP`; the correct box and only that account's token; `STOP`; the selected account's box |
| Which rule refused each request in the self-test | The rule that the table in section 5 gives ([`captured/02-self-test-denials.txt`](captured/02-self-test-denials.txt)) |
| The self-test with three guardrails removed on purpose (the git rule, the delete limit, the `.env` deny) | 4 `FAIL` lines, and `cbox check` stopped with exit status 1 |
| `cbox` refusals: home folder, work folder, hidden folder, `.env` in the project, no account | Each one stopped with a `STOP` message |
| `cbox` with `ANTHROPIC_API_KEY` in the shell, for a subscription account | The key did not go to the box |
| A run that wrote `core.hooksPath` into `.git/config` | `REVIEW` message, exit status 3 |
| Claude Code in a box through `cbox`, with a fake token, box home on btrfs | The new box stopped once (`B0122`). `cbox` started it again. Anthropic refused the fake token, so the route worked ([`captured/04-claude-fake-token-btrfs.txt`](captured/04-claude-fake-token-btrfs.txt)). |
| `install.sh --uninstall` | It deleted the launcher, the profiles, and the cbox folder |
| Claude Code with a real subscription token, started in a terminal, two accounts on one folder, box home on btrfs | Without the `platform.claude.com` rules, Claude Code stopped with `Failed to connect to platform.claude.com: ERR_PROXY_TUNNEL`, and `box runs history <box ID> --deny` showed `net:connect platform.claude.com:443 <default-deny>`. With the rules, Claude Code started. |
| The installer again with two subscription accounts, after the status line and the shared and account files were added | 34 of 34 `PASS`, with N07 and S22 |
| `statusline.sh` in Box's shell, with sample input, through `/bin/sh` and through Box's shell | Three lines, with the account, the git branch, and the limits |
| The status line in a real Claude Code session in a box | The first version did not show. Its test for `jq` used `jq --version`, which Box's `jq` refuses. Test N08 now finds this. 35 of 35 `PASS` after the fix. |
| Claude in Chrome: the installer with `y`, the profiles, and the socket folder in a box | 34 of 34 `PASS`. In a box, a shell could see and write the socket folder. A write to another `/tmp` path did not go to the host. |
| Claude in Chrome with a real extension, through `cbox` | **Not tested yet** |
| The Layer D deny rules with a real token | **Not tested yet** |
| macOS | **Not tested** |

If you get a different result, open an issue. Give the command and the output. Remove each token from the output first.

## 12. Troubleshooting

| Message | What to do |
| --- | --- |
| `STOP: no account owns <folder>` | Type `cbox status` to see the work folders. Go to a project below one of them, or type `bash install.sh` to add the folder. |
| `STOP: <folder> is a work folder, not a project` | Go to a project folder below the work folder. |
| `STOP: more than one account owns <folder>` | Type `cbox --account <name>`. The message gives the names. |
| `STOP: account '<name>' does not own <folder>` | Use an account that the message gives. Or type `bash install.sh` to add the folder to that account. |
| `STOP: these files can hold a secret` | Move each file out of the project. Then start again. |
| `STOP: <file> must have mode 600` | Type `chmod 600 <file>`. |
| `the new box stopped once (a btrfs detail); starting it again` | No action. Your box home is on btrfs. [Part 4, known gap 5](../part-4-hands-on/known-gaps.md#5-a-new-box-stops-once-when-its-home-is-on-btrfs) gives the cause. |
| `FAIL` in `cbox check` | Do not use cbox. Read the log that the message names. Make sure that Box is 0.4.0 or later. Then type `bash install.sh` again. |
| `STOP: the self-test box did not run` | Read the lines above the message. Type `box explain <code>` for the code in the error. |
| Claude Code shows `Failed to connect to <host>: ERR_PROXY_TUNNEL` | The box refused that host. Type `box runs history <box ID> --deny` to see it. For `platform.claude.com`, type `bash install.sh` again to get the rules that permit it. |
| Claude Code shows `Invalid API key` or `401` | The token is not correct or it expired. Type `bash install.sh` again, and give a new token. |
| An agent message that starts with `cbox:` | A cbox rule refused the operation. The message tells the agent what to do. |

## Sources

- Strands Box: <https://strandsagents.com/box/> and <https://github.com/strands-agents/box>
- Profiles: <https://strandsagents.com/docs/user-guide/box/profiles/>
- Policy reference: <https://strandsagents.com/docs/user-guide/box/reference/policy/>
- Network and credentials: <https://strandsagents.com/docs/user-guide/box/guides/network-and-credentials/>
- What a box does not protect: <https://github.com/strands-agents/box/blob/main/docs/cli/limitations.md>
- The Claude Code pack (what comes into the box from `~/.claude`): <https://github.com/strands-agents/box/blob/main/resources/packs/claude/README.md>
