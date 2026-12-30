<p align="center"><img src="assets/graze.svg" width="88" alt="Graze logo"></p>
<h1 align="center">Graze</h1>
<p align="center">A lightweight, fast and native database client written in Blood.<br>Stupidly simple, no-nonsense and vimesque.</p>

![Blood theme](docs/blood.png)

Inspect PostgreSQL and SQLite from a native, read-only grid. Paste an SSH command, open a table, or have your coding agent send a query from the terminal. The grid follows new results while idle and leaves your active edits and selections alone.

## Install

**macOS 15+ on Apple Silicon**

```sh
brew install --cask beprajwal/tap/graze
graze
```

The macOS build is ad-hoc signed. It has no Apple notarization, so Gatekeeper may block the first Finder launch. Review [Apple's guidance on opening downloaded apps](https://support.apple.com/en-us/102445) before deciding whether to allow it.

**Linux x86-64** (tested on Ubuntu 24.04)

```sh
brew install beprajwal/tap/graze-linux
graze
```

[Release archives](https://github.com/beprajwal/graze/releases) bundle the native window, four JetBrains Mono weights, the Tree-sitter SQL parser and a compact Neovim runtime. The v0.1.0 downloads are 3.9 MiB on macOS and 3.7 MiB on Linux, excluding shared libraries. No Node, npm, web server or editor configuration is required.

- Homebrew handles libpq for PostgreSQL. SSH support uses OpenSSH and discovery uses `lsof`.
- For manual installation on macOS, install libpq with `brew install libpq`. Move the extracted Graze.app to Applications. The CLI is at `/Applications/Graze.app/Contents/Resources/graze`.
- Linux needs a Vulkan driver, Wayland or X11, Fontconfig, HarfBuzz, FreeType and xkbcommon. The formula supplies SQLite and wgpu-native. For a manual install, install SQLite and libpq, then place `libwgpu_native.so` from [wgpu-native v29.0.1.1](https://github.com/gfx-rs/wgpu-native/releases/tag/v29.0.1.1) in the extracted `graze/.build/` directory.

## First query

Graze starts empty. Paste a connection URI in the grid or use the CLI. On Linux use Ctrl for the ⌘ shortcuts below.

```sh
graze connect reports postgres://reader@127.0.0.1:15432/reports
graze test reports
graze schema reports
graze query reports 'SELECT region, count(*) FROM orders GROUP BY region'
```

The last command publishes the result directly into the open window. Use `graze preview` for intermediate queries. Agents can inspect the highlighted cells with `graze selection` or export a published result with `graze export csv > orders.csv`. See [AGENTS.md](AGENTS.md) for details. Use the same `GRAZE_HOME` for the CLI and window. Data defaults to `~/.graze`.

## Coding agents

Use the [Graze skill](skills/graze/SKILL.md) to inspect schemas and selected cells, run read-only SQL and show results in the native grid. Install Graze first, then add the skill to your agent.

```sh
npx skills add beprajwal/graze --skill graze
```

Search the [Skills directory](https://skills.sh/) with `npx skills find graze`. You can also read the bundled copy with `graze skill` and install it directly without Node.

```sh
graze skill install          # Codex
graze skill install claude   # Claude Code
graze skill install agents   # ~/.agents/skills
```

Start a fresh agent session and try “Use $graze to show order counts by status on reports.” The skill uses the same connections and grid as the desktop app. Installation leaves an existing customized skill untouched.

## Themes

Press **t** in the grid or use **⌘ K → Change theme**. Preview with the arrow keys and press Enter to save. The first screenshot shows Blood. Switch from the CLI with `graze theme blood`, `graze theme mocha`, `graze theme mint` or `graze theme latte`.

### Catppuccin Mocha

![Catppuccin Mocha](docs/mocha.png)

### Mint

![Mint](docs/mint.png)

### Catppuccin Latte

![Catppuccin Latte](docs/latte.png)

## Connect and forward

**Connect via saved forward** fills in the local address. Graze starts the tunnel when it needs the database. Choose a port when the command forwards more than one. **Test connection** runs a read-only check.

Paste a full database URI into the grid with **⌘ V**, type a name and press Enter. Paste an SSH command the same way, then use **⌘ K → Start forward**. For an existing tunnel, **Find local forwards** offers listening ports from SSH, kubectl and several other local clients. Select one to prefill a PostgreSQL address and append the database name. Discovery uses local process and listener information via lsof. It does not connect to those ports or take ownership of them.

```sh
graze discover
graze forward office 'ssh -N -L 15432:db.internal:5432 -L 15433:reports.internal:5432 user@jump'
graze up office
graze check office
graze connect reports postgres://reader@127.0.0.1:15433/reports office
graze connect local sqlite:/absolute/path/data.sqlite
graze list
graze down office
```

Forwards use OpenSSH, an IPv4 loopback bind, a private control socket and batch authentication. Set up trusted host keys and your SSH agent first. Use SSH config aliases for complex routing. The paste parser accepts repeated TCP `-L`, `-J`, `-i`, `-p` and common `-fNTn4` flags. It rejects shell expressions, arbitrary SSH options, quoted paths with spaces, remote commands and public bind addresses. Graze sends SSH keepalives after 15 seconds of inactivity and allows two missed replies.

### Reopening Graze and reconnecting after sleep

**Connect via saved forward** links the connection to its managed tunnel. From the CLI, pass the forward name as the last argument to `graze connect` or `graze aws`. Connections to ports discovered outside Graze stay independent.

- At launch, Graze restores the last selected connection and loads its schema in the background. A newer result published while the app was closed takes priority. The app leaves other saved connections idle.
- Each PostgreSQL session closes when its query finishes. OpenSSH closes automatically started tunnels after five minutes without active forwarded connections. Explicitly started forwards can stay up for other clients.
- Opening a linked database or running a query starts a lost tunnel on demand. If SSH still responds locally but the PostgreSQL handshake times out, Graze rebuilds the tunnel and retries the handshake once. It never replays SQL.
- `graze check office` checks the local SSH master. Use `graze test reports` to check the full database connection.
- Choose **⌘ K → Reconnect forward** or run `graze reconnect office` to replace a managed session, including all its forwarded ports. This interrupts active connections on those ports.
- **Stop forward** or `graze down office` pauses automatic recovery until you explicitly start or reconnect the forward.

### AWS Secrets Manager

Use the AWS CLI with a signed-in profile and access to the specific secret. Give Graze a password-free PostgreSQL URI, then bind a JSON password field. The final argument names the managed SSH forward.

```sh
graze connect reports 'postgres://reader@127.0.0.1:15433/reports?sslmode=require'
graze aws reports work us-east-1 team/reports DB_PASSWORD office
graze test reports
```

Graze checks the forward and fetches the field for each connection in a background worker. Only the reference is saved. For direct connections, omit the forward and use `sslmode=verify-full` with a trusted server certificate. Running `graze connect` again replaces the saved configuration and clears the AWS binding.

## Editor and results split

Drag the divider above the results toolbar, or press **⌘ ↑** to shrink the editor and **⌘ ↓** to grow it by one line. **⌘ 0** restores the five-line default. The split is saved per workspace on release. Shrinking the window keeps at least one SQL line and three result rows visible without overwriting the saved height.

Scroll over the SQL pane with a wheel or trackpad, even while the grid has keyboard focus. Press **e** for Normal mode. Use **gg** and **G** to jump to the first and last lines, or **42G** to go to line 42. **Ctrl D/U** moves half a page, **Ctrl F/B** moves a page, and **Ctrl E/Y** scrolls a line. **zt**, **zz** and **zb** place the cursor line at the top, center and bottom. Page sizes follow the split.

In the grid, drag across cells, Shift-click the opposite corner or hold Shift and use the arrows. Drag past the visible rows or columns to extend the selection. **⌘ C** or the copy icon copies the rectangle and keeps it highlighted. **y** copies and exits selection. Copied values use tab-separated columns and newline-separated rows in the current sort and filter order. Graze preserves full values, quotes embedded tabs and newlines, and writes SQL nulls as `NULL`.

## Keyboard

| Keys | Action |
| --- | --- |
| ⌘ K or `:` outside the editor | Search commands. Use arrows or Ctrl N/P and Enter |
| Tab | Cycle grid, explorer and editor in Normal mode |
| `e` / `i` | Focus SQL in Normal / Insert mode |
| Esc | Return to Normal, then grid. Close detail or clear a selection or filter |
| ⌘ Enter / ⌘ S | Run or cancel the current buffer / save a named script |
| `hjkl`, `gg`, `G`, `0`, `$` | Move through rows and columns |
| Ctrl D/U · Ctrl F/B · Ctrl E/Y | Scroll half a page, a full page or one line in the focused pane |
| `zt`, `zz`, `zb` | Position the current grid row or SQL line at the top, center or bottom |
| `/`, `s`, `+`, `-` | Filter visible result set, toggle sort, adjust column width |
| `v` then motions then `y` | Copy a rectangular selection as TSV |
| Shift + arrows / Shift-click / drag | Select a rectangle. ⌘ C copies, Esc clears |
| `y` / `Y` / Enter | Copy cell / copy row / inspect a value or formatted JSON |
| `n` / `p` | Next or previous page for tables opened from the explorer |
| `[` / `]` | Older or newer result |
| `?` | Show shortcuts |

SQL editing uses Neovim without user plugins. Tab accepts an insert-mode completion, with suggestions from keywords, the active catalog and the most recent result columns. Use ⌘ S for scripts. The native editor is a view into one scratch buffer. It does not implement Neovim's full window or plugin UI. Unsaved buffers are checkpointed locally. Use **⌘ K → Recover draft** to reopen one of the last 20 drafts.

## Data handling and limits

- SQLite opens existing files read-only with an authorizer. PostgreSQL uses a fresh read-only transaction per query, with a 30 second statement timeout. Use a dedicated restricted database role. Functions can have external effects even inside read-only transactions.
- One statement per run. Results are capped at 2,000 rows or 8 MiB of row data. Check `more` before treating a result as complete. For tables opened from the explorer, sorting and submitting a filter query the database across pages. For an arbitrary query they act on loaded rows. Table paging uses the first column and OFFSET. For stable paging on changing data, write a query with a unique sort key. For wide values, use Enter or copy the original cell.
- Connection files, drafts, scripts and the last 30 published SQL statements and result sets are plaintext under the workspace, written with mode 0600. Prefer a password-free URI and a protected pgpass file. Passwords included in URIs are stored with the URI. `preview` skips history. `graze forget runs ID` deletes one snapshot. The same command accepts connections, scripts or forwards. Reusing a connection, script or forward name replaces its saved definition.
- See [AGENTS.md](AGENTS.md) for JSON commands. The CLI is the agent interface.

## Build and verify

The native renderer uses [Blood ui](https://github.com/anomalyco/blood/tree/v0.0.26/pkg/ui). LuaJIT inside headless Neovim runs the controller, editor and CLI. Database workers load SQLite or libpq on demand. The agent interface is a local read-only Unix socket.

Use Blood 0.0.26, Neovim 0.11.5 with LuaJIT, a C compiler and the build tools for your platform. On macOS install Xcode Command Line Tools. For Linux dependencies and the pinned renderer see [the package workflow](.github/workflows/packages.yml).

```sh
./build.sh
./graze
python3 test/check.py
python3 test/render.py
scripts/package.sh
```

The integration tests generate synthetic data in temporary workspaces. It is excluded from release builds. Run `python3 test/postgres_ssh.py` on macOS with PostgreSQL command line tools and OpenSSH to exercise two managed forwards and an independent forward.

Blood's theme uses the [Blood palette](https://blood-lang.org). See [Blood's license](BLOOD-LICENSE.txt), the [JetBrains Mono license](assets/fonts/OFL.txt), [Neovim license](assets/NVIM-LICENSE.txt) and [SQL grammar license](assets/SQL-LICENSE.txt).

## Releases

Push a stable tag such as `v0.1.1` to publish. [Packages](https://github.com/beprajwal/graze/actions/workflows/packages.yml) uses the tag for the CLI, app metadata and archive names. Both platforms must build and pass the packaged tests before GitHub publishes the two archives and `SHA256SUMS`. Each archive must stay under 5 MiB. Main branch builds and manual runs produce a downloadable test bundle without publishing.

The [Homebrew tap](https://github.com/beprajwal/homebrew-tap/actions/workflows/update-graze.yml) checks hourly for new releases. It verifies both archives before updating the cask and formula together. Each workflow uses its own repository token. macOS builds use ad-hoc signing and still require user approval if Gatekeeper blocks first launch.
