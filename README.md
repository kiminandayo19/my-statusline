# my-statusline

A status line for [Claude Code](https://code.claude.com) that shows your session and plan usage on one line:

```
Opus │ usage-monitor (main) │ session title │ ctx ████▎░░░░░ 42% 84k/200k │ 5h ███░░░░░░░ 30% ↻2h13m  7d 12% ↻4d3h │ in 1.2M cached 3.4M out 56k │ $1.23 · 10m · +120/-34
```

- **Model**, **directory** and **git branch**
- **Session title** (from `/rename`, Claude Code's auto title, or your first prompt)
- **Context window**: gradient bar, percent used, tokens used / window size
- **Plan limits** (Pro/Max): 5-hour and 7-day usage with time until reset. The last values are cached, so they still show when a new session starts.
- **Tokens**: input, cache reads and output for the session
- **Session**: cost, duration, lines added/removed

Any field Claude Code doesn't send is skipped.

## Requirements

- `bash`, `jq`, `git`, `awk`, `md5sum`, GNU `date`
- A terminal with 24-bit (truecolor) support

On macOS, install `jq` and `coreutils` (`brew install jq coreutils`). Without GNU `date`, reset countdowns that arrive as ISO timestamps are not shown.

## Install

1. Get the script and make it executable:

   ```sh
   git clone https://github.com/kiminandayo19/my-statusline.git ~/.claude/my-statusline
   chmod +x ~/.claude/my-statusline/statusline.sh
   ```

2. Add this to `~/.claude/settings.json` (merge it with what is already there):

   ```json
   {
     "statusLine": {
       "type": "command",
       "command": "~/.claude/my-statusline/statusline.sh",
       "padding": 0
     }
   }
   ```

   To use it in one project only, put the same block in that project's `.claude/settings.json`.

3. Restart Claude Code. The status line shows up at the bottom of the screen.

## Test it

Pipe some sample JSON into the script:

```sh
echo '{"model":{"display_name":"Opus"},"workspace":{"current_dir":"'"$PWD"'"},"context_window":{"used_percentage":42,"context_window_size":200000},"cost":{"total_cost_usd":1.23,"total_duration_ms":600000}}' \
  | ~/.claude/my-statusline/statusline.sh
```

## Update

```sh
git -C ~/.claude/my-statusline pull
```

## Notes

- Plan limits are cached in `${XDG_CACHE_HOME:-~/.cache}/claude-usage-monitor/`, one file per `CLAUDE_CONFIG_DIR`, so separate accounts don't mix.
- Colors use the palette in `statusline.sh` (`PAL` and the color variables near the top). Edit them to change the look.
