# claude-code-status

A self-contained [Claude Code](https://code.claude.com) status line — no
third-party dependency, no external service, no black-box hook pipeline.
Just one `bash` + `jq` script you can read top to bottom in a minute.
Installable either as a plugin (for one-command install and `/plugin
update`) or by copying the script directly — your choice.

It renders two lines above the input box:

```
➜ webframp/dotfiles (main) [Sonnet 4.6] [ctx:██████░░ 172k/200k]   [5h:░░░░░░░░ 1%] [7d:██████░░ 85%]
⏵ acceptEdits mode
```

- **Session arrow** — colored via a hash of the session ID, so parallel
  sessions in different tmux panes/windows are easy to tell apart at a
  glance.
- **Directory** — last two path segments, with `$HOME` collapsed to `~`.
- **Git branch** — current branch, or short SHA in detached HEAD. Omitted
  outside a git repo.
- **Model** — the active model's display name.
- **Context usage** — a block-bar and token count measured against a fixed
  **200k-token budget**, regardless of the model's actual context window
  size (which can be 200k or 1M). Staying under 200k tokens in a single
  session is the recommended ceiling — a percentage of a 1M window would
  hide that you're already well past it. Turns yellow at 100k, red at 160k,
  and adds a `⚠` if Claude Code's own `exceeds_200k_tokens` flag trips.
- **5h / 7d rate limits** — Claude.ai subscription usage windows, shown only
  when Claude Code provides them (appears after the first API response of a
  session; Pro/Max subscribers only).
- **Second line** — current permission mode (`plan` / `acceptEdits` /
  `bypassPermissions`) and vim mode, when applicable.
- **Swamp integration** (optional) — if [swamp](https://github.com/webframp/swamp)
  is on `PATH` and the current directory is inside a swamp repo (a `.swamp.yaml`
  marker anywhere up the tree), a 🐸 badge appears next to the directory. If
  any workflows are actively running, a third line lists them concisely:
  `🐸 2 running: cost-audit, health-check`. Detection is a free `stat` check;
  the actual `swamp run history --active` lookup (~1s) is cached per repo
  with a 20s TTL and refreshed in the background so it never blocks a
  render.

## Requirements

- `bash`, `jq` — required.
- `git` — optional; the branch segment is silently omitted without it.
- `swamp` on `PATH` — optional; the 🐸 badge and workflow line are silently
  omitted without it.

## Why a plugin, if the point was avoiding dependencies?

A dependency you can't read is a different thing from a dependency you
authored and can read in sixty seconds. This project started from "I don't
want to depend on someone else's plugin," which still holds — but packaging
it *as* a plugin gets you `/plugin update` instead of manually re-copying a
file, and it gives other people a one-command install instead of "clone this
repo and follow four steps." Both install paths ship the exact same script;
pick whichever fits how you work.

## Install: as a plugin (recommended)

```
/plugin marketplace add webframp/claude-code-status
/plugin install claude-code-status@webframp
/claude-code-status:setup
```

`setup` writes a small dispatcher to `~/.claude/claude-code-status/statusline.sh`
(override the directory with `$CLAUDE_CODE_STATUS_STATE_DIR`) that always
resolves to whatever version is currently installed, and points
`~/.claude/settings.json` at it. If you already had a different `statusLine`
configured, it's backed up automatically. Start a new session (or `/reload`)
to see it.

To update: `/plugin update claude-code-status`. To remove:
`/claude-code-status:uninstall` (restores your prior `statusLine` if one was
backed up), then `/plugin uninstall claude-code-status`.

## Install: manual copy

If you'd rather not use the plugin system at all:

1. Copy the script somewhere durable:

   ```bash
   cp bin/statusline.sh ~/.claude/statusline.sh
   chmod +x ~/.claude/statusline.sh
   ```

2. Point Claude Code at it in `~/.claude/settings.json` (or a project-level
   `.claude/settings.json`):

   ```json
   {
     "statusLine": {
       "type": "command",
       "command": "bash ~/.claude/statusline.sh"
     }
   }
   ```

3. Restart Claude Code, or start a new session — the status line takes
   effect immediately. To update, re-run step 1 after pulling the repo.

## Try it without installing

Pipe a sample payload straight into the script to see the rendering:

```bash
echo '{
  "session_id": "test-session-abc123",
  "model": { "display_name": "Sonnet 4.6" },
  "cwd": "/home/you/some/project",
  "context_window": {
    "total_input_tokens": 170000,
    "total_output_tokens": 2000,
    "used_percentage": 86
  },
  "exceeds_200k_tokens": false,
  "rate_limits": {
    "five_hour": { "used_percentage": 1 },
    "seven_day": { "used_percentage": 85 }
  }
}' | bash bin/statusline.sh
```

## Customizing

Everything lives in one file, `bin/statusline.sh`, ~260 lines, no build step.
If you installed via the plugin, edit your local checkout and use the
manual-copy install path instead — plugin-installed files get overwritten on
`/plugin update`.

- **Colors / thresholds** — `color_for_tokens` (context budget) and
  `color_for_pct` (rate-limit windows) each take a single number and return
  an ANSI color; edit the `-ge` cutoffs to taste.
- **Context budget** — change `CTX_BUDGET=200000` to whatever ceiling makes
  sense for your workflow.
- **Bar width / glyphs** — `bar_tokens` / `bar` build the block-bars; swap
  `█`/`░` for other characters or change the `width` default.
- **Session palette** — `palette=(...)` is a list of ANSI 256-color codes;
  add, remove, or reorder to change the spread of session colors.
- **Second line** — add more fields the same way `perm_mode` / `vim_mode`
  are handled: read a field with `get '.some.field // empty'`, append a
  segment to `line2parts` if it's non-empty.

## What's deliberately not included

- **Stale-run warnings.** `swamp run doctor` can flag orphaned/stale runs,
  which is a genuine cost signal (a stale run can mean a lingering cloud
  resource still billing) — left out of this first pass to keep the
  swamp integration minimal and focused on "what's running right now."
- **AI-generated session titles.** Doable via a `UserPromptSubmit` hook that
  shells out to `claude -p --model haiku`, but it's a real recursive
  self-invocation hazard (the child process re-triggers the same hook) and
  costs a model call per prompt. `which-claude-code` implements this with
  six layered guards; if you want it, use that project directly rather than
  vendoring that complexity here.
- **Background agent/task counts.** Not exposed anywhere in Claude Code's
  documented statusline JSON schema as of this writing — shown here would
  mean fabricating a number, which this project avoids.

## Reference: statusline JSON fields used here

| Field | Meaning |
|---|---|
| `session_id` | Unique per session; hashed for the arrow color |
| `cwd` / `workspace.current_dir` | Current working directory |
| `model.display_name` | Human-readable model name |
| `context_window.total_input_tokens` / `total_output_tokens` | Token counts from the most recent API response |
| `context_window.used_percentage` | Percentage of the model's actual context window used (fallback display if token counts are absent) |
| `exceeds_200k_tokens` | Whether the most recent response's combined tokens exceed 200k, independent of the model's window size |
| `rate_limits.five_hour.used_percentage` / `rate_limits.seven_day.used_percentage` | Claude.ai subscription rate-limit usage (Pro/Max only, absent before the first API response) |
| `permissionMode` | Current permission mode |
| `vim.mode` | Current vim mode, if vim mode is enabled |

Full schema: <https://code.claude.com/docs/en/statusline>

The swamp badge and workflow line aren't driven by statusline JSON fields —
they come from a `.swamp.yaml` file check plus a cached `swamp run history
--active --json` call (cache: `$TMPDIR/claude-code-status/`, 20s TTL).

## License

MIT — see [LICENSE](LICENSE).
