# claude-code-status

A self-contained [Claude Code](https://code.claude.com) status line — no
plugin, no external dependencies beyond `bash`, `jq`, and (optionally) `git`.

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

## Why not a plugin?

Plugins are great, but a status line is one shell script reading JSON from
stdin — there's no dependency worth taking on for that. This repo exists so
you can vendor a single file and tune it, instead of installing and trusting
someone else's hook pipeline. (If you *do* want an AI-generated per-session
title via a background model call, see
[jbarbier/which-claude-code](https://github.com/jbarbier/which-claude-code) —
that's a deliberately different, heavier feature this project doesn't
attempt.)

## Install

1. Copy the script somewhere durable (`~/.claude/statusline.sh` is a
   reasonable default; anywhere on disk works):

   ```bash
   cp statusline.sh ~/.claude/statusline.sh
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
   effect immediately.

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
}' | bash statusline.sh
```

## Customizing

Everything lives in one file, ~200 lines, no build step:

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

## License

MIT — see [LICENSE](LICENSE).
