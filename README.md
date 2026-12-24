# dev for Tern

A native [Tern](https://tern.so) plugin for the [`dev`](https://github.com/gabrielmoreira/dev-cli) CLI.
Browse workspaces, mirrors, files, pull requests and work items from a sidebar, and jump between
workspaces without leaving your terminal.

<p align="center">
  <img src="docs/screenshot.png" alt="The dev sidebar: workspaces grouped by what needs you, with their agents and status" width="395">
</p>

## Features

- **Sidebar, panel or floating.** The navigator is a native block that follows your tabs, stays in one
  tab, or floats over it (`dev: Settings`). Close it with its X and it stays closed.
- **Status bar widget.** Click for the workspaces popup: workspaces grouped by attention, their agents
  (idle ones too) with status, age and memory, a filter and sort orders. Hover for a short list of your workspaces, with the
  ones open in this window first. In `dev: Settings` the click can open dev instead.
- **Workspace switcher.** `dev: Workspaces` lists workspaces from all registered roots and focuses
  the tab where one is already open instead of opening a duplicate.
- **Pull requests.** What waits for you comes first, then your own and the ones opened on your repos. Follow
  projects to keep an eye on them, or browse every open pull request by project or over time. Needs `dev`
  6.2.0 or later to tell your reviews from your own.
- **Guided actions.** Create workspaces, search mirrors, check remotes and review pull requests
  through forms, all backed by `dev`.

## Requirements

- Tern 1.0.2 or later
- The [`dev` CLI](https://github.com/gabrielmoreira/dev-cli) installed. Run `dev doctor` to check its prerequisites.

## Install

```sh
tern plugin install github.com/gabrielmoreira/dev-tern-plugin
```

Update with `--force`:

```sh
tern plugin install github.com/gabrielmoreira/dev-tern-plugin --force
```

If you installed the separate `devcli-popover` package of an earlier version, remove it: the popup is part of
this package now.

```sh
tern plugin remove devcli-popover
```

Then add the **dev** widget from Tern's widget editor.

## Usage

| Command | What it does |
| --- | --- |
| `dev: Open` (`Ctrl+Alt+Shift+D`) | Open dev as a sidebar (toggles), panel or floating block |
| `dev: Toggle sidebar` | Show or hide the sidebar |
| `dev: Workspaces` | Pick any registered workspace |
| `dev: Go to workspace` | Jump to a workspace |
| `dev: New workspace` | Create a workspace |
| `dev: Search mirrors` | Search repository mirrors |
| `dev: Check workspace remotes` | Check remotes for a workspace |
| `dev: Reload workspaces` | Refresh the list |
| `dev: Settings` | Widget click, sidebar, panel or floating, sidebar side and more |
| `dev: Execution environment` | Choose how `dev` and Git find their tools |

## How `dev` is found

The plugin looks for the `dev` executable in this order:

1. `DEV_TERN_BIN`, if set
2. `PATH`
3. The configured [mise](https://mise.jdx.dev) shim, then the newest mise install

If Tern starts with a different `PATH` than your shell, use `dev: Execution environment` to run
tools from an initialized shell.

## Development

Tests run with [Lune](https://github.com/lune-org/lune) against a real `dev` binary:

```sh
DEV_TERN_BIN=/path/to/dev lune run test/widget.luau
```

Each file in `test/` is a standalone scenario.

## License

No license has been chosen yet.
