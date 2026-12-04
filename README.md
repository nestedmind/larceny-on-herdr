# larceny-on-herdr

larceny-on-herdr runs the [larceny](https://github.com/nestedmind/larceny) AI dev crew as separate Claude Code sessions in [herdr](https://github.com/herdrdev/herdr) terminals, instead of as subagents. One crew works across a workspace of several repos. A pixel-office view on top comes later.

It uses larceny's crew, process and skills, and changes only how agents start and talk to each other. Larceny decides, herdr executes, the office shows. Neither upstream is forked.

**Status:** phase 1 and the first parts of phases 2 and 3. The crew runs on herdr-core: Scofield dispatches tickets, coders work in their own worktrees, and Amy reviews. The "with Matt" lock and the crew office mod (see [office/README.md](office/README.md)) are in this repo. Status cards and desktop notifications are here too. See [docs/PLAN.md](docs/PLAN.md) for the plan, which is the source of truth.

## Quick start

On a new machine, one command does the setup below (steps 1 and 4, the `PATH` line and the office mod link) and is safe to run again:

```
git clone https://github.com/nestedmind/larceny-on-herdr ~/llm-ws/larceny-on-herdr && ~/llm-ws/larceny-on-herdr/install.sh
```

`install.sh` checks for `hc`, `herdr-app`, `gh`, `git`, `jq` and `claude`, and compares `hc` and herdr-app with the tested versions. A different version is a warning, never a change. For each missing tool it shows the install command and runs it only after you answer yes. herdr-core and `hc` install pinned to the tested version, with `curl -fsSL https://releases.herdr.dev/core/install.sh | HC_VERSION=0.1.20 sh`. herdr-app's installer has no version option, so `install.sh` says it installs the latest herdr-app and that 0.1.16 is the tested one, before it asks. It installs with `curl -fsSL https://releases.herdr.dev/app/install.sh | sh` (macOS on Apple silicon, Linux x86-64 and ARM64). `git`, `jq` and `gh` use `brew` on macOS, or `apt-get`, `dnf` or `pacman` on Linux; with none of those it prints the step and carries on. It runs `gh auth login` when you are not logged in, adds this repo as a marketplace and installs the plugin with `claude plugin` (or prints the two slash commands if that needs a prompt), adds the `PATH` line to `~/.zshrc` or `~/.bashrc` once, and links `office/crew-office` into `~/.config/herdr-app/mods` when that path is free. It never writes token files, runs `gh auth setup-git`, or changes `~/.claude` settings itself. When it finishes it lists what it did, what was already in place and what it skipped.

The manual steps follow. Steps 2 and 3 below are still yours, and `install.sh` repeats them as reminders.

1. **Prerequisites.**
   - herdr-core and its `hc` command. Tested: herdr 0.9.5, `hc` 0.1.20 and herdr-app 0.1.16. herdr-app is needed only for the office window.
   - larceny 0.1.6, which the plugin installs as a dependency. Tested at commit 56f8d2c.
   - `gh`, logged in, plus `git`, `jq` and `bash`.
   - Optional: one token file per persona, `~/.config/larceny/gh-<persona>-token` (for example `gh-sucre-token`), so each agent acts under its own GitHub account. Without a token file, an agent uses your own login.
   - With persona tokens, run `gh auth setup-git` once, so that `git push` uses the token that `loh git` passes to it. It edits your git config, so `loh` does not do it for you.
2. **Start herdr-core from a normal terminal**, never from an agent's shell. Core keeps the environment it starts with. A core started inside Claude Code passes `CLAUDE_CODE_CHILD_SESSION` to every terminal, and Claude then turns transcript saving off. If that happened, run `hc server restart --fresh` from a terminal outside Claude and herdr.
3. **Decline herdr core updates** when herdr-app offers them, until the new version is tested here.
4. **Install the plugin** from this repo as a local marketplace (see below).
5. **Run `loh init`** from inside a repo. It makes the workspace (a sibling folder `<repo>-crew` with `.loh/workspace.md`), starts `scofield` and `amy` with `loh up`, and opens the office tab when herdr-app is running. Each repo needs its own `.larceny/config.md`, which `/larceny:onboard` creates: `loh init` never runs it for you. To start a brand-new project, run `loh init --new <owner>/<name>`. To add a project to a running crew, run `loh init <repo-path> --workspace <workspace-dir>`. Both are safe to run again. The manual steps follow, and `loh init` does them for you:
6. **Write `.loh/workspace.md`** in the workspace folder, the folder that holds your repos (see below).
7. **Run `loh up`** from the workspace. It starts `scofield` and `amy`, and `loh-watch` when the `loh watch` command is present. Then **open herdr-app** and show a terminal in it. Find the terminal's address with `hc ls`, then run `herdr-app do terminal.keep --terminal <tN>`. Or run `hc attach scofield` in a terminal. To see the whole crew as people at desks, install the office mod, described in [office/README.md](office/README.md).
8. **Talk to Scofield.** Describe the work. He picks the repo, writes tickets, and starts coders with `loh spawn`.

## How a ticket moves

1. Scofield picks the repo, writes the ticket, and you approve it. He runs `loh spawn <coder> <repo> <ticket>`.
2. The coder reads the ticket from GitHub, works in its own worktree, runs tests in the foreground, and opens a PR with `loh gh <coder> pr create`.
3. The coder runs `loh say amy "PR #<n> ready for review: …"` and ends its turn. Amy reviews on GitHub and answers the coder by name. Her reply arrives as a new turn.
4. If a finding is still open after round 2, the coder ends its turn with the escalation as its final message, and Scofield, who is waiting on the coder, reads it.
5. After Amy approves the current head, the coder merges with `loh gh <coder> pr merge <n> --squash --delete-branch`, removes its worktree and local branch, and ends its turn with the PR number and head SHA.

## Install and PATH

Add the repo as a local marketplace and install the plugin:

```
/plugin marketplace add <path-to-this-repo>
/plugin install larceny-on-herdr@larceny-on-herdr
```

The plugin declares `larceny` (from the `larceny` marketplace) as a dependency, and the marketplace allows that cross-marketplace install.

Claude Code puts a plugin's `bin/` on the Bash tool's `PATH` while the plugin is enabled, so agents can run `loh` directly. Your own shell and herdr terminals do not get that, so put it on `PATH` by hand:

```
export PATH="<path-to-this-repo>/bin:$PATH"
```

## The workspace manifest

`.loh/workspace.md` lists the workspace's repos. `loh` finds it by walking up from the current folder. Set `LOH_WORKSPACE` to a folder to override that.

```
# .loh/workspace.md
name: acme
pane_mode: auto
repos:
  - name: api
    path: ./api
    branch: main
    github: acme/api
  - name: web
    path: ./web
    branch: main
    github: acme/web
```

- `name` is required. Every crew terminal gets the label `crew=<name>`.
- Only `name`, `pane_mode`, `scofield_args`, `amy_args`, `idle_minutes`, `chime`, `repos` and `board` are allowed at the top level. `board` is accepted and ignored. Any other key is an error, so a typo such as `pane_mod:` cannot quietly fall back to the default.
- `pane_mode` is the Claude permission mode for crew terminals: `default`, `acceptEdits`, `auto`, `plan` or `dontAsk`. The default is `auto`. `bypassPermissions` is refused on purpose.
- `scofield_args` and `amy_args` (optional) add arguments to that standing agent's `claude` command. `loh up` puts them after the fixed arguments (`--agent` and `--permission-mode`). The value is split on whitespace and never evaluated by a shell, so quotes, `$(...)` and `*` are plain text. A value that must hold a space cannot be written. An empty value is the same as no key. `loh` refuses a value that holds `--dangerously-skip-permissions`, `--allow-dangerously-skip-permissions`, `--permission-mode`, `--agent`, `--settings`, `--allowedTools`, `--allowed-tools`, `--permission-prompt-tool`, `--mcp-config` or `--add-dir` (also in the `--flag=value` form), so the arguments cannot undo `pane_mode`, change the agent or widen what it may do. The list is not a complete sandbox: other `claude` flags still pass, so write only arguments you trust. Without them, `loh up` starts both agents as before. To reach Scofield from Discord:

  ```
  scofield_args: --channels plugin:discord@claude-plugins-official
  ```

  Only one session should hold a given Discord bot's channel at a time: if a second one starts with the same bot, the two compete for its messages. Start the flag on one agent only, and stop that session before starting another.
- `idle_minutes` (optional, a whole number above zero, default 3) is how long a person sits at their desk in the office after a turn ends before going to the lounge. `loh status --settings` prints it as JSON.
- `chime` (optional, `on` or `off`, default `on`) says whether `loh watch` makes a sound with each desktop notification. `.loh/chime`, which `loh chime` writes, wins over it, and `LOH_CHIME=0|1` wins over both for one `loh watch` run.
- Each repo needs `name`, `path` (relative to the workspace folder), `branch` (the default branch) and `github` (`owner/repo`).

The workspace folder also holds what `loh` writes as it runs. `.loh/transcripts/` keeps the chats of coders that were released: one folder per coder and ticket, named `<coder>-<repo>-<ticket>` (with `-2`, `-3` and so on when a name is taken), each a whole copy of that coder's Claude Code session folder. Claude Code keeps these under `~/.claude/projects`, one folder per worktree, and `loh release` moves a finished coder's out of there so that folder does not fill up. Read one back with `loh transcript --archived <folder name>`.

## Commands

`loh` is a small bash CLI over `hc`. Run `loh help` for the list.

| Command | What it does |
| --- | --- |
| `loh init [<repo-path>...] [--workspace <dir>]` | Sets up or extends a workspace in one command. With no repo path the repo is the git top level of the current folder. Without `--workspace` it makes a sibling folder `<repo>-crew` next to the first repo, with `name: <repo>` and `pane_mode: auto` (an existing `<repo>-crew` is extended, so a second run finds the same workspace). With `--workspace <dir>` it adds repos to that workspace's manifest (a folder with no manifest gets a new one). Each entry is filled in from git and `gh`: `name` is the folder name, `path` is absolute, `github` is `owner/repo` from the `origin` remote (a repo with no GitHub origin is refused), and `branch` is the default branch `gh repo view` reports, else `origin/HEAD`. A repo already listed (same path or same GitHub repo) is left alone; a new repo whose name is already listed is refused. The rest of an existing manifest, comments and other keys included, is kept. The new manifest is written to a temporary file, checked with the parser every command uses, and only then moved into place. It then runs `loh up`. If the coordinator was already live and repos were added, it sends him a `loh say --queue` naming them and those with no `.larceny/config.md` yet. It opens the office tab (`herdr-app do tab.new --name office --mod crew-office`) when herdr-app is running and no office is open for the workspace; otherwise it prints that command. With nothing new it says so and changes nothing. It never runs `/larceny:onboard`, changes git config or `~/.claude`, or installs anything. It takes local repos and does not clone. `loh init --new <owner>/<name> [--workspace <dir>]` starts from nothing: it makes the folder `<name>` in the current folder, runs `git init` on `main`, commits a one-line `README.md`, creates the private GitHub repo with `gh repo create --private --source . --push`, and then carries on as `loh init <that folder>`. The commit and push use your own git identity and `gh` login, not a persona's. It refuses before doing anything if the folder exists or the repo is already on GitHub, and cannot be combined with repo paths. If a step fails after the folder exists, it says what was done and what was not, and leaves the folder alone. |
| `loh up` | Takes no argument. Starts the coordinator and the reviewer, named by the crew config (`scofield` and `amy` when it names none), unless they are already live, and `loh-watch` when `loh watch` is present. A name that cannot be a terminal name (letters, digits, `.`, `_`, `-`) is refused. The reviewer is started in the batch class ([Resource classes](#resource-classes)); the coordinator is not. |
| `loh crew [--json]` | Prints the crew's names, resolved as larceny's `docs/crew-resolution.md` says: each repo's `.larceny/config.md` (the first repo that sets a key wins), then the global `global-config.md` for a repo that says `crew: global`, then the shipped names. Both files are read fresh on every call. `--json` prints `coordinator`, `reviewer`, `advisor`, `teacher`, `coders` (the roster in order, without the coordinator, which is the first name of a custom `coders:`) and `person` (the owner, empty when `person:` is set nowhere). `loh up` and the office take their names from here. |
| `loh start <yoda\|sara\|maya\|opemipo>` | Starts that persona in the workspace folder unless it is already live (`yoda` and `sara` are the advisor and teacher seats: the terminal takes the name the crew config gives them, see `loh crew`, and runs larceny's `larceny:advisor` or `larceny:teacher`): a named `hc` terminal, `--no-parent`, labels `crew=<workspace>` and `role=advisor`, `teacher`, `designer` or `researcher`, the manifest's `pane_mode`, and the model that `models:` names for the persona in the repos' `.larceny/config.md` (or the global file when a repo says `crew: global`), if any. The office's Start bar runs it. |
| `loh spawn <coder> <repo> <ticket> [--model M] [--brief <text> \| --brief-file <path>]` | Makes a worktree for the ticket and starts the coder in it. Scofield runs this. `--brief` (or `--brief-file` for long text) puts the dispatch's extra context, such as a hold for the owner's go, in the coder's first prompt. Use one or neither; an empty brief or a missing file is a usage error. If it fails part way, it prints the commands that clean up the terminal, worktree and branch so the spawn can be retried. The coder is started in the batch class ([Resource classes](#resource-classes)). |
| `loh release <coder> [--force]` | Ends the coder (`hc kill`), waits until `hc get` shows it finished, archives its transcript into the crew folder, then removes the terminal (`hc rm`). The coordinator runs it after a merge is checked. It refuses a name that is not a coder of this workspace (`role=coder`, `crew=<name>`), and a coder that is working or blocked unless `--force` is given. It finds the session folder as `loh transcript` does (the terminal's folder from `hc get`; `LOH_CLAUDE_PROJECTS` overrides the projects folder) and copies it whole to `<workspace>/.loh/transcripts/<coder>-<repo>-<ticket>/`, taking repo and ticket from the coder's `task` label (`-2`, `-3` when the name is taken). The source folder is removed only after the copy has the same files and sizes, and only when the coder's folder was inside `<workspace>/.worktrees/`, so the folders of the coordinator, the reviewer and the main repo are never touched. The coder is ended and awaited first because Claude Code writes a last few KB to the session file as it shuts down; the wait is `LOH_KILL_WAIT` seconds (default 20), after which it archives what is written and says so. If the copy fails, the source is left, the terminal is still removed, and it exits non-zero saying where the transcript is. It prints where the transcript went. |
| `loh down [--all]` | Ends this workspace's coder terminals and nothing else. Each coder's transcript is archived the same way as `loh release` does, after the coder has ended and finished; if an archive fails, the coder is still ended, the source folder is left and `loh down` exits 1. With `--all` it ends every terminal that carries this workspace's `crew` label: `scofield`, `amy`, Yoda and Sara when they are running, and `loh-watch`. It also stops the wake word's listener, leaving `loh wake-word` on. Terminals without the label are never touched. If you run it inside one of those terminals, that terminal is ended last. |
| `loh say <to> <text...>` | Sends a message to an agent by name. `<to>` must be a plain lowercase name, and the text may start with `-`. An idle agent gets `hc send --if idle`, and a `done` agent gets a plain `hc send`. A Claude Code session that is working (`status.app` is `claude-code`) gets `hc send --if working` once, with no retry: it takes the line mid-turn and shows it at the next tool result. A blocked agent (a dialog, never typed into), a working agent that is not Claude Code, or one with no known status is retried, up to 40 times and 15 seconds apart, then the exit code is 3; `LOH_SAY_TRIES=0` removes the cap. `loh say --queue <to> <text...>` follows the same rules, returns 0 at once, and leaves a detached worker that waits with no cap and delivers as soon as the rules allow. If it finally cannot (the agent finished, is with Matt, or `hc` failed), it sets the sender's card note to `undelivered:<to>: <why>` and `loh watch` announces it. It never forces a message into a dialog. Exit 4 means the agent is with Matt, and exit 11 means its terminal has finished. |
| `loh tell <to> <text...>` | Matt's message to an agent, for the office chat panel. It looks once and sends once: `hc send --if idle` to an idle agent, `hc send --if working` to a working one, a plain `hc send` to a `done` one. It never uses `--force` and never retries. A blocked agent (a permission prompt or a question) is refused with exit 9, because a typed line would answer its dialog; any other status is exit 10, a finished terminal (including one that ends between the look and the send) is exit 11, and any other `hc send` failure is exit 12 (the message may still have gone out). Unlike `loh say`, it sends to an agent that is with Matt. |
| `loh react <emoji>` | An agent reacts to the owner's newest message in its own session (not the launch prompt), including one that came in through Discord. The emoji is one of 👍 ✅ ❌ 👀 ❤️ 😂; anything else is refused with exit 2. It starts no turn and sends nothing: it adds `{id, emoji}` to `<workspace>/.loh/reactions/<agent>.agent.json`, and the office draws it under the message. The same emoji twice changes nothing. Needs a herdr terminal (`HC_TERMINAL_ID`). `loh react --dir` prints the reactions folder. |
| `loh transcript [--archived] <name> [--last N]` | With `--archived`, `<name>` is a folder under `<workspace>/.loh/transcripts/` (see `loh release`): it reads the newest session file in it and asks no terminal; a missing archive is an error. Otherwise it prints the agent's chat from its Claude Code session file as a JSON array of `{role, text, ts, id}` (`id` is the session line's uuid, empty when it has none; user turns and assistant text, oldest first, default 40 turns). Finds the session under `~/.claude/projects` (`LOH_CLAUDE_PROJECTS` overrides) from the terminal's folder, preferring the session of its `--agent`. Prints `[]` when there is none. `loh transcript --turn <name>` is what `loh watch` reads before it speaks: the last turn's final message as one JSON object, with `matt` true when that turn answered Matt. |
| `loh photos thumbs <folder>` | Makes the small copies of the people's photos that the office chat panel draws (herdr draws a big picture shrunk without smoothing, so it comes out grainy). For each picture in the folder it writes `.thumbs/<name>.<crop>.png`: 128 px square, the `<name>.crop` sidecar's crop (or the default centred square) already applied, `<crop>` being the sidecar's three numbers joined with `-` or `default`. A thumb is made again when its picture is newer, and a changed crop replaces the old thumb. It uses `magick` (ImageMagick), else python3 with PIL; with neither it says so, exits 0 and writes nothing, and the office draws the full pictures. Prints `made <name>` for each thumb. The office runs it itself. |
| `loh gh <persona> <args...>`, `loh git <persona> <args...>` | Run `gh` or `git` as a persona. They read the token file themselves, so agents never put a token on a command line. After a successful `loh gh <persona> pr merge <n> -R <repo>` (the repo given with `-R` or `--repo`) that GitHub then reports as merged (`--auto` and a merge queue leave it open), the crew coder whose `pr` label is `<n>` and whose `task` is in that repo has its labels set to `pr=`, `prdone=1`, `prstate=merged` at once, so the office bursts confetti at its desk even if the coder is released within minutes. A failed merge, another gh call, a repo not in the manifest, or a run outside the workspace (a coder's worktree; its own status-card hook handles that case) changes nothing. |
| `loh card k=v...` | Sets the agent's own status card: `step`, `pr`, `round`, `note`, `place`, `meeting` or `matt` (`matt=out`: Matt is away). |
| `loh lock <name>`, `loh unlock <name>` | Set or remove the "with Matt" label. `loh say` refuses an agent that has it. |
| `loh back <name>` | Remove the `matt=out` label (Matt is away, set with `loh card matt=out`) from a crew agent. The office runs it when it sees a sign of Matt. |
| `loh open <name>`, `loh close <name>` | `open` locks the agent and shows it in herdr-app. `close` unlocks it. |
| `loh status [--json]` | One line per crew agent: role, task, state, step, PR, round, and whether it is with Matt. `loh status --repos` prints the manifest's repos as JSON, and `loh status --settings` its office settings (`{"idle_minutes":3}`). `loh status --classes` says whether the resource classes are in force: `classes on` and one line a class (`batch loh_batch.slice weight 20 cap 200% each scope 100% reviewer 200% scopes 2`), or `classes off (<why>)`. |
| `loh wake [--timeout S]` | For the coordinator, started in the background. It exits, which gives the coordinator a new turn, as soon as a coder's turn ends, blocks, ends its terminal or changes its note, an `undelivered:` note appears on the coordinator's own card, a review lands, or a workspace repo's PR is opened, closed or merged, or changes its head or mergeability. It prints one line per change, for example `review repo=api number=12 by=amy state=APPROVED head=abc1234`, and exits 0. With nothing to report it prints `timeout after <S>s` at the timeout (default 900), and the coordinator starts it again. It keeps what it last looked at in `.loh/wake-state.json`, so a change made between one exit and the next start is reported by the next run; the first run reports nothing. It follows `hc events` for the crew and polls `gh pr list` per repo every `LOH_WAKE_POLL` seconds (default 30). |
| `loh watch [crew]` | Sends a desktop notification, unless an office tab is open (then the office shows a toast and plays the chime itself, and `loh watch` makes no sound), when an agent blocks (`<Name> needs you`) or escalates through `loh card note=escalation:<text>`. `crew` defaults to the manifest `name`. It uses `notify-send` or `osascript`, and prints to stdout when neither is there. Each notice also chimes unless the chime is off: on Linux `canberra-gtk-play -i message-new-instant`, else `pw-play` or `paplay` with `/usr/share/sounds/freedesktop/stereo/message-new-instant.oga` when that file exists, run in the background with its output discarded, so a missing player never delays or breaks a notice; on macOS the notification has `sound name "Glass"`; with the stdout fallback it prints a terminal bell. The setting is read at every notice, so `loh chime` needs no restart. Several notes announced at once chime once. While an office tab is open the toast replaces the desktop notice, and the chime still plays (the sound alone, under the same setting). While `loh voice` is `on`, it also reads replies to Matt aloud (see [Voice](#voice)); a `loh watch` that was already running needs a restart to start doing so: stop it and run `loh watch` again from the workspace. It finds the workspace like every loh command: `LOH_WORKSPACE`, else the current folder and its parents. With a `crew` argument and neither, it takes the workspace of that crew's live terminals. When it finds none it exits 1 at once with one line saying which folder it looked in, instead of running and doing nothing. If `hc events` ends, it restarts after a growing delay. |
| `loh office [--close]` | Opens the crew's office tab (`herdr-app do tab.new --name office --mod crew-office`, with props `{crew, dir, loh}`) and saves the new tab's id in `<workspace>/.loh/office-tab`. Run it anywhere inside the workspace. You do not need it after pulling office changes: herdr-app 0.1.16 reloads an open mod tab in place when its files change. Use it to open the office, to give it new props (a reload keeps the old ones), and when no tab is open or the saved id is stale. When an id is saved, it opens the new tab first, then closes the old one by that id, whether or not the office is sending its heartbeat (a hidden office tab sends none); a close that fails means the tab is gone already and is only a note. When no id is saved but the heartbeat is fresh (an office opened by hand), it opens a new tab and says to close the old one by hand. `--close` closes the saved tab and clears the file. When herdr-app is not running it says so and prints the command. |
| `loh office lights [on\|off]` | Switches the office lights from a terminal, as the "Lights off" button and the L key do. `on` or `off` is written, with a stamp, to `<workspace>/.loh/office-lights`; the open office picks it up from `loh office-ping` within about 5 s. The last choice wins, from here or from the button, and the office keeps it over a reload and a herdr-app restart. With no argument it prints `on` or `off`: what an open office last reported through its ping (the button and L count), else the last choice made here, else `on`; any other argument prints usage and exits 2. It needs neither herdr-app nor a running office. |
| `loh chime [on\|off\|play]` | Switches the sound of `loh watch` notifications, or prints the setting; `play` makes the sound once, whatever the setting (the office runs it with its toasts). `on` or `off` is written to `<workspace>/.loh/chime`, which `loh watch` reads at every notice, so a change takes effect at once. With no argument it prints `on` or `off`: the file, else `chime:` in `.loh/workspace.md`, else `on`; any other argument prints usage and exits 2. The office's Chime button (or C) runs it; the button names its action: with the chime on it reads "🔇 Chime off", with it off "🔊 Chime on". `LOH_CHIME=0` or `1` overrides the setting for one `loh watch` run. |
| `loh listen start`, `loh listen stop` | Voice to text, see [Voice](#voice). `start` records from the microphone and prints nothing; `stop` prints what was said and deletes the audio. Exit 0, or exit 1 with one word on stderr: `no-mic` or `busy` from `start`; `nothing-heard`, `no-engine` or `not-listening` from `stop`. |
| `loh speak <name> <text...>`, `loh speak stop` | Queues the text to be read in that agent's voice, without its code; `stop` stops the voice and empties the queue. Exit 0. See [Voice](#voice). |
| `loh voice [on\|off]` | The office-wide Read aloud switch, off by default, kept in `<workspace>/.loh/voice`. With no argument it prints `on` or `off`. Exit 0; any other argument prints usage and exits 2. |
| `loh voices [<name> <she\|he> <voice>]`, `loh voices --installed` | Prints, or sets, each agent's gender and voice. See [Voice](#voice). |
| `loh wake-word on\|off\|status` | Talk to an agent by saying its name, with no window open. Off until switched on. See [Talking with no window open](#talking-with-no-window-open). |
| `loh office-ping` | Takes `--lights on|off` and, with it, `--seen <stamp>`, then `--renders <counts>`; any other argument is usage, exit 2. `--renders` is the office's count of its own renders since it opened, which is written, with the time, to `<workspace>/.loh/office-renders` for `loh loadtest`. Writes the time to `<workspace>/.loh/office-open`. The office runs it every 5 seconds while it is open. `--lights` is what the office shows, and `--seen` the stamp of the last lights command it applied; both are written, with the time, to `<workspace>/.loh/office-lights-shown`, which `loh office lights` prints from only once its stamp is the pending command's (else it prints the command's choice). It also prints `lights <on|off> <stamp>` when `loh office lights` made a choice, and `chime <on|off>`, the chime setting the Chime button shows. Then it prints `voice <on|off>`, the Read aloud switch of `loh voice`, and, only while a voice plays, `speaking <name>`. The wake word adds `wake-word on|down`, `listening <name>` and `thinking <name>` lines ([Voice](#talking-with-no-window-open)). `loh watch` sends no desktop notification while that time is under 15 seconds old (`LOH_OFFICE_FRESH` changes the 15), and sends them as before when it is older, missing or not a time. |
| `loh loadtest` | Loads the machine for about two minutes and reports what that did to the office's render, a spoken message and the listener, against the load plan's targets. Exit 0 when all were met, 1 when one was missed or not measured. `--suites`, `--workers` and `--talk` set the load, `--keep <folder>` keeps the run's files, and `loh loadtest report <folder>` prints a kept run again. See [docs/load-test.md](docs/load-test.md). |

Environment variables: `LOH_WORKSPACE` (the workspace folder), `LOH_START_TIMEOUT` (seconds to wait for a new agent to be idle, default 60), `LOH_SAY_TRIES` and `LOH_SAY_DELAY` (the retry count, 0 for no cap, and the seconds between tries for `loh say`), `LOH_VOICES_DIR` (the voice models), and `LARCENY_CONFIG_DIR` (where the persona token files are, default `~/.config/larceny`), and `LOH_CLASSES`, `LOH_BATCH_QUOTA`, `LOH_BATCH_SCOPE_QUOTA`, `LOH_BATCH_REVIEWER_QUOTA` and `LOH_VOICE_QUOTA` ([Resource classes](#resource-classes)).

### Resource classes

Coders and the reviewer run test suites and builds, and on one laptop those took the CPU from the work that has deadlines: herdr-app's render, typing, and the listener. `nice` did not help, because it only orders the processes of one cgroup, and every terminal `hc` starts is in the same one.

So loh starts batch work in a systemd user scope, inside one slice per class, and the kernel holds each class to its rule whatever runs in it:

| Class | Slice | Who | Rule |
|---|---|---|---|
| batch | `loh_batch.slice` | each coder (`loh spawn`) and the reviewer (`loh up`), with everything they start, one scope each | at most `LOH_BATCH_QUOTA` of CPU together (default `200%`, two threads' worth), at most `LOH_BATCH_SCOPE_QUOTA` for each coder (default half the class's) and `LOH_BATCH_REVIEWER_QUOTA` for the reviewer (default the whole of it), and a fifth of the usual weight when CPUs are short |
| voice | `loh_voice.slice` | what makes and hears voices | at most `LOH_VOICE_QUOTA` (default `400%`), at the usual weight |

Everything else is left where it starts: the coordinator, Yoda, Sara, Maya, Opemipo and `loh-watch`.

- The cap is what keeps the rest of the machine free. It is low because a laptop slows every core as more of them work; [docs/load-test.md](docs/load-test.md) has the measurements behind it.
- Each scope has a cap of its own because the class's is spent by whoever asks first: beside one suite of eight workers, a narrow test run took four times as long until each scope was held to half. The reviewer is one scope whose helpers run whole suites, so it may use all of the class's cap; a coder's narrow run beside it can then wait as it did beside the wide suite.
- The weight is a backstop, and it is on the slice, which sits beside `app.slice` where herdr-app is: a weight only counts against a cgroup's siblings.
- The rule is set on the slice each time something is started in the class, so a new value of `LOH_BATCH_QUOTA` applies from the next `loh spawn`. It lasts until you log out.
- `loh status --classes` shows what systemd has. `systemd-cgls --user` shows who is in which scope.
- It needs systemd's user manager, and no root. Without `systemd-run`, or in a session with no user manager, everything starts as it did before and loh says so once a session. `LOH_CLASSES=off` does the same and says nothing.
- A coder is told to run only the tests of what it changed, and to leave the whole suite to CI.

## Voice

Matt can talk to any agent by voice, and agents answer aloud. Everything runs on this machine; nothing goes to the cloud. It needs Linux with PipeWire (`pw-record`, `pw-play`, and `wpctl` to check there is a microphone), `flock` and `setsid`, [`whisper-ctranslate2`](https://github.com/Softcatala/whisper-ctranslate2) with the `small.en` model already downloaded, and [`piper`](https://github.com/OHF-Voice/piper1-gpl) with voice models (`*.onnx` and their `.onnx.json`) in `~/.local/share/voice/voices` (`LOH_VOICES_DIR` changes the folder). `loh` installs none of them.

| Command | Prints | Exit and stderr |
| --- | --- | --- |
| `loh listen start` | nothing | 0. Else 1: `no-mic` (no `pw-record`, no default audio source, or `pw-record` ended at once) or `busy` (a recording is running) |
| `loh listen stop` | the text, on one line | 0. Else 1: `nothing-heard` (the text is empty), `no-engine` (`whisper-ctranslate2` is missing) or `not-listening` (no recording was started, or it was already collected) |
| `loh speak <name> <text...>` | nothing | 0 once queued, or when only code was given |
| `loh speak stop` | nothing | 0, also with nothing playing |
| `loh voice [on\|off]` | with no argument, `on` or `off` | 0 |
| `loh voices` | `<name> <she\|he> <voice>` per agent | 0 |
| `loh voices --installed` | `<she\|he> <voice>` per installed voice | 0 |
| `loh voices <name> <she\|he> <voice>` | nothing | 0, or 1 when the voice is not installed |

A usage error is exit 2. Any other failure, such as running outside a workspace, a missing `piper`, `pw-play` or voice model for `speak`, or `whisper-ctranslate2` itself failing, is exit 1 with a `loh: ...` line.

- **Listening.** The recording goes to `<workspace>/.loh/listen/` and stops by itself after 60 s; `loh listen stop` after that still prints the text. A `start` after a recording that stopped by itself and was never collected drops it and records anew. `stop` runs `whisper-ctranslate2` with `small.en`, `--compute_type int8`, on the CPU, with `--local_files_only True`, and deletes the audio however it ends.
- **Speaking.** One voice plays at a time, in the order the texts arrived. Fenced code blocks, indented code blocks and inline code are not read; a link is read by its text. `piper --output-raw` streams the voice into `pw-play --raw` at the rate in the voice's `.onnx.json`, so the first sentence plays while the rest is made. A text whose voice cannot be made or played is skipped. From the first audio to the end of the voice, `<workspace>/.loh/speaking` holds the agent's name, and `loh office-ping` prints `speaking <name>`. `loh speak` works whether `loh voice` is on or off.
- **Voices.** A voice is written without its `-medium` suffix, and is taken with or without it. Saved lines are in `<workspace>/.loh/voices`, one per agent. The defaults are, for she: Opemipo `en_US-amy`, Amy `en_GB-jenny_dioco`, Sara `en_US-lessac`, Sheba `en_US-kristin`, Maya `en_GB-cori`; for he: Scofield `en_US-ryan`, Yoda `en_GB-alan`, Sucre `en_US-joe`, Mahone `en_US-john`, Whip `en_GB-northern_english_male`. A name with none of these, such as a renamed crew member, is `he` with `en_US-ryan`. `loh voices` lists the names of `loh crew`, then Maya and Opemipo, then any other name that was set. `--installed` knows the gender of the default voices and lists any other voice as both.
- **Wake word.** See [Talking with no window open](#talking-with-no-window-open).
- **Replies read aloud.** While `loh voice` is `on`, `loh watch` reads an agent's reply to a message from Matt: from the office panel, the terminal or Discord. The reply is the final message of the turn, as the office panel shows it. A turn counts when any message it took was Matt's, including one he sent while the agent was working. Turns started by another agent, herdr, a background task or the launch prompt are not read. A slash command typed on its own does not count as a message. `loh watch` finds a turn's end in two ways: the terminal's status turns `done` or `idle`, or its `step` label changes to `idle`, which this plugin's `Stop` hook sets. The label covers an agent with a background task still running: its turn has ended, but its status stays `working`. Without the plugin's hooks, such a reply is not read at that point. Each reply is read once, and only while it is fresh (`LOH_REPLY_FRESH` seconds, default 120). A `loh watch` that was already running needs a restart to pick up a change to these rules: stop it and run `loh watch` again from the workspace.

### Talking with no window open

With `loh wake-word on`, Matt says an agent's name and then what he wants, for example "Scofield, is #200 approved?". No office or chat window is needed. To hear the reply, Read aloud must be on (`loh voice on`) and `loh watch` running; `loh up` starts `loh watch`.

| Command | Prints | Exit and stderr |
| --- | --- | --- |
| `loh wake-word on` | nothing | 0 once it is listening. Else 1: `no-mic` or `no-engine`, and the setting stays as it was |
| `loh wake-word off` | nothing | 0 |
| `loh wake-word status` | `on`, `off`, or `on (not listening)`, then `pause <seconds> s` and `conversation <seconds> s` | 0 |
| `loh wake-word pause <seconds>` | nothing | 0. 2 for a value outside 1 to 6 (default 3) |
| `loh wake-word conversation <seconds>` | nothing | 0. 2 for a value outside 0 to 120 (default 30) |

It is off until switched on, here or with the office's Listening button. It needs what the voice commands above need: it runs on the Python that `whisper-ctranslate2` is installed in, with the Silero voice detector that ships in it and the same `small.en` model. The quick looks for a name or a "stop" use `base.en`, if it has been downloaded; without it `small.en` does them too, several times slower, and the log says so. Nothing is downloaded by the listener. (`loh wake` is another command: the coordinator's wait.)

- **What is heard.** A voice detector runs all the time. When someone speaks, the first two seconds are transcribed. Unless they start with a crew name, or a conversation is open (below), the audio is dropped and nothing else of that stretch of speech is looked at. Audio is only ever held in memory, none of it leaves the machine, and the log (`<workspace>/.loh/wake/log`) never holds what was said.
- **Names.** The crew of `loh crew` and every live agent of this crew (`hc ls`), so an agent added later wakes too. The first word (or two, as in "Sco field") must be the name or a spelling the transcriber is known to use for it. A name of five letters or more may also be one letter out (two from seven letters), with the same first letter, but only when a pause follows it (the transcriber writes a comma or a stop), so "Malone was there" wakes nobody; "Meyer" and "Myer" for Maya need the pause too. An exact name needs none, so a sentence that starts with a crew name, such as "Whip the cream", does go to that agent: say "cancel". If it often mishears a name in your voice, add a line to `<workspace>/.loh/wake-names`: `<name> <heard> <heard>...`, with two words joined by a hyphen (`sucre sookra soo-kray`). Add only spellings you would never start an ordinary sentence with. To see how it spells what you say, use `loh listen start` and `loh listen stop`.
- **A message.** A chime says the name was caught. Speak on, and a silence of 3 s ends the message (60 s at most). Change that silence with `loh wake-word pause <seconds>`, from 1 to 6; `loh wake-word status` shows it on its second line. A listener that is running uses the new value from the next message. A short message, up to about 2 s of speech, does not wait that long: it ends after 1 s of silence when what was said reads as finished. A name alone, nothing but filler, or words the transcriber writes as trailing off ("can you...") wait the full pause. The final words are written while the pause runs, so a short message is sent about 1.2 s after it ends (measured on a 16-thread laptop). After the name alone, there are 6 s to start the message. It is sent with `loh say --queue`, so a busy agent gets it when it is free. It starts with 🎙, which shows in the chat what was said aloud; `loh transcript` and Read aloud count it as Matt's. A send that works makes no sound: the office's thinking mark shows it arrived, and you can speak again at once. You hear something only when it fails: "didn't catch that", "<name> is with you in another window", "<name> isn't running" or "<name> didn't get your message". Those use the voice of the name `loh`.
- **Conversation.** A message sent to an agent by name opens a conversation with it: what Matt says next goes to that agent without the name, with the same chime and 🎙. Speech that starts with another crew name goes to that agent and moves the conversation there. It closes after 30 s of quiet; change that with `loh wake-word conversation <seconds>`, from 0 to 120, which a running listener uses at once (0: every message needs a name). The quiet is not counted while the agent has the message to answer (its thinking mark, 15 minutes at most) or while a voice plays, so with Read aloud on it starts when the reply has been read, and with it off when the agent's turn ends; `loh watch` must be running to see the turn end. A closing message ends it and is not sent: one or more of "thanks", "thank you", "that's all", "that would be all", "that'll be all", "bye", "bye bye" and "goodbye", with nothing else but "ok" or "okay", filler and the name of the agent in the conversation ("ok, thanks, Scofield", "thank you, that's all"). With anything more in it, as in "thanks, now merge it", it is sent. `loh card matt=out`, `loh wake-word off` and a message that cannot be delivered close it too. A follow-up of one word, such as "yes", "no" or "merge", is sent. Filler is not: "um", "uh", "er", "hmm", "mm", "ah", "oh", "huh", "mhm", "mm-hmm" and "uh-huh", however drawn out, alone or together, and neither is text with no word in it. A lone "mhm" or "uh-huh" is a noise of listening more often than an answer, so say "yes" to answer one. Other speech in the room can be sent while a conversation is open.
- **Stop and cancel.** "<name>, stop" stops the voice that is playing and empties the queue (`loh speak stop`). "Cancel" right after the name or the chime drops the message, and so does "Cancel." as a sentence of its own at the end.
- **Echo.** While an agent's voice plays, and for 0.3 s after, nothing is sent (speech that starts within about 0.8 s of the voice's end still counts as part of it): all that is acted on is what stops the voice. "<name>, stop" does, and while the voice plays so do "stop" and the name of the agent speaking, with or without "stop", wherever they come in what you say; other names alone do not. What is heard then is looked at in pieces of about 1 s that overlap by half a second, and longer ones (4 s at most) while a look takes more than half a second. After an interrupt the conversation is open with the agent who was cut off, so what you say next needs no name. Outside a voice a bare "stop" is sent nowhere. With loudspeakers, the voice may drown yours; headphones help. So that a reply does not stop itself, what its own text says does not count: when it has the word "stop", a bare "stop" does nothing; when it has its agent's name, that name alone does nothing; and when it has a name followed by "stop", "<name>, stop" does nothing either. The chime is silenced in the mic's audio unless you are still speaking. A sentence that runs into a voice is dropped. What the office's mic button records (`loh listen`) is not sent a second time.
- **Times.** For each message the log has a line `timing ms: speech start 0, chime N, speech end N, transcribed N, sent N` ("not sent N" when it could not be), in ms from the start of the speech; "chime -" when none was given. It never holds the words.
- **One listener** per workspace, in its own session, so it outlives the terminal that started it. It runs at low priority (`nice -n 10`, as does what it starts) and transcribes on 4 threads, so that transcribing leaves room for the office's render. Whisper's encoder is given only as much of its 30 s window as the audio needs (5 s more than it, 10 s at least, and 15 s for a message's words, which hears the names better), which makes a short look several times quicker and lighter. The setting is kept in `<workspace>/.loh/wake-word`. `loh up` and `loh watch` start the listener again after a restart while it is `on`. `loh down --all` stops listening and leaves the setting. If the microphone goes away, the listener ends and `status` says `on (not listening)`; `loh wake-word on` starts it again.
- **The office's marks.** One mark at a time stands over the agent Matt called: **listening** (an ear) from the chime until the message is sent or dropped, then the ear turns **green** for about 1 s after a send, or **red** for about 2 s after any failure (the failure is also spoken), **thinking** (a thought bubble) until the reply starts being read, then the **speaking** mark. While a conversation is open, its agent has the same marks as they happen, speaking before thinking, and the ear whenever the conversation is only waiting for Matt; that ear goes when it closes: `<workspace>/.loh/conversation` ("<name>") counts only while the listener lives, and `loh office-ping` prints `conversation <name>`. `<workspace>/.loh/listening` ("<name> <time>", then `sent` or `failed` once the message has ended) counts only while the listener lives, for 120 s at most while a message is heard, and for 3 s once it has ended; the office keeps the green or red from the ping that showed it. `<workspace>/.loh/thinking/<name>` is removed when the reply starts to play, when the turn that took the message ends with nothing to read (or with Read aloud off), and when the agent's terminal ends; after 15 minutes it no longer counts. `loh watch` does the turn-end and terminal checks. `loh office-ping` prints `wake-word on|down` while the switch is on, `listening <name>` (or `listening <name> sent|failed` for the 3 s after a message ended), `conversation <name>` while a conversation is open, and `thinking <name>` for each agent.

## The office

`office/crew-office` is a herdr-app mod that draws the crew as people at desks, from `hc` state. [office/README.md](office/README.md) has the details. In short:

```
ln -s "$PWD/office/crew-office" ~/.config/herdr-app/mods/crew-office
herdr-app check ~/.config/herdr-app/mods/crew-office
herdr-app do tab.new --name office --mod crew-office
```

A message spoken with the chat panel's mic sends by itself: when the words land in the message box, the line under it reads "Sending in 3 s · Cancel". Cancel, a click in the message box, any edit, opening another chat, closing the panel or starting the mic again stops it, and nothing is sent. A recording that the 1:00 limit stopped is not sent by itself. Typed messages wait for Enter. [office/README.md](office/README.md) has the details.

After pulling office changes, the open office reloads by itself (herdr-app 0.1.16) and everyone walks back to their starting places. Run `loh office` from inside the workspace only to open the office, to give it new props, when no tab is open, or when the saved tab id is stale: it opens the office in a new tab and closes the old one.

## Permissions

With `pane_mode: auto`, the default, no allowlist is needed. With `pane_mode: default`, Claude asks before each command. This optional allowlist covers the routine ones. Add it to your user settings, `~/.claude/settings.json`:

```json
{
  "permissions": {
    "allow": [
      "Bash(loh *)",
      "Bash(hc send *)",
      "Bash(hc ls*)",
      "Bash(hc get*)",
      "Bash(hc wait*)"
    ]
  }
}
```

Add each repo's test command too, for example `Bash(npm test)`. Do not put these rules in a worktree's `.claude/settings.local.json`. A worktree with permissions in that file makes Claude show the "trust this folder" dialog. herdr reports no status for that dialog, and a prompt sent into it ends the session.

## Troubleshooting

- **An agent is stuck at a dialog.** Read its screen with `hc read <name>`. `loh spawn` waits for the new agent to be idle before it sends the first prompt, and prints this advice when the agent never gets there. Answer the dialog in herdr-app, or with `hc attach <name>`.
- **herdr says `done` while work is still running.** When Claude moves a long command to the background, the turn ends and herdr reports `done` while the command runs. `done` means the turn ended, not that the ticket is finished. The crew runs tests in the foreground, and GitHub says whether a ticket is finished.
- **`loh spawn` failed part way.** It prints the exact `hc kill`, `hc rm`, `git worktree remove` and `git branch -D` commands to clear what it made. Run them, then spawn again.
- **The coordinator restarted.** Coders keep running, because `loh spawn` starts them to outlive their parent. A new Scofield finds the crew with `hc ls --label crew=<name> --json`. You can also run `loh status`.
- **No transcripts are saved.** Core was started from an agent's shell. See step 2 of the quick start.

## Not affiliated with herdr

This is a community project. It is not affiliated with, endorsed by or supported by the herdr project or its authors.

## License

MIT. See [LICENSE](LICENSE).
