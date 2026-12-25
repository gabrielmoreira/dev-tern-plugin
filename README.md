<h1 align="center">dev for Tern</h1>

<p align="center">
  <b>See which agent needs you, and go straight to it.</b><br>
  Your workspaces, coding agents and pull requests, beside your terminal in <a href="https://stencil.so/tern">Tern</a>.
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#what-you-get">What you get</a> ·
  <a href="#commands">Commands</a> ·
  <a href="https://github.com/gabrielmoreira/dev-cli">dev CLI</a>
</p>

<p align="center">
  <img src="docs/hero.png" width="1000" alt="Tern with a code diff in the terminal and the dev sidebar beside it. One agent is waiting for input, one has finished, two are working and one is idle.">
</p>

You have three tasks open, an agent in each, and one of them stopped ten minutes ago to ask you something.
Which tab was it?

This plugin answers that. It puts the workspaces you keep with the [`dev` CLI](https://github.com/gabrielmoreira/dev-cli)
in a Tern sidebar and shows the ones that need you first.

## Quick start

You need Tern 1.0.2 or later and the [`dev` CLI](https://github.com/gabrielmoreira/dev-cli#readme) with a root set up (`dev init`).

```sh
tern plugin install github.com/gabrielmoreira/dev-tern-plugin
```

Press `Ctrl+Alt+Shift+D` to open the sidebar. For the popup below, add the **dev** widget to your status bar in
Tern's widget editor.

## What you get

### Your agents, one click away

The status bar counts the agents that are waiting for you, finished or failed. Click it, pick one, and you land in its
tab. If the workspace is already open, you go to that tab instead of getting a second one.

<p align="center">
  <img src="docs/jump.gif" width="800" alt="Clicking dev in the status bar opens a list of workspaces. Clicking the one whose agent has finished goes to its tab, where the tests have passed.">
</p>

Each agent also shows how long it has been in that state and how much memory it holds.

### Pull requests in the order you need them

Reviews waiting for you come first, then your own. **Check out** turns a pull request into a workspace.
Follow the projects you care about, or look at everything on one timeline.

<p align="center">
  <img src="docs/pull-requests.png" width="900" alt="Two views of the pull requests screen: reviews waiting for you, and every open pull request with the newest first.">
</p>

Works with GitHub and Azure DevOps, through the accounts `dev` already uses. `dev` 6.2.0 or later is needed to tell
your reviews from your own pull requests.

### The rest of your work, same place

- **Workspaces:** start one from the repositories you pick or from a saved set of them, and see which have changes.
- **Work items:** read your Azure DevOps items without opening the browser.
- **Mirrors:** search and update the reference copies of your repositories.
- **Your layout:** a sidebar that follows your tabs, a panel in one tab, or a floating window.

## Commands

Open Tern's command palette and type `dev:`.

| Command | What it does |
| --- | --- |
| `dev: Open` | Open dev, or close the sidebar if it is open (`Ctrl+Alt+Shift+D`) |
| `dev: Workspaces` | Pick a workspace from any root and go to it |
| `dev: New workspace` | Create a workspace |
| `dev: Search mirrors` | Search your repository mirrors |
| `dev: Settings` | Sidebar, panel or floating, which side, and what a status bar click does |

The palette lists the others.

## Good to know

<details>
<summary><b>Updating</b></summary>

```sh
tern plugin install github.com/gabrielmoreira/dev-tern-plugin --force
```

Earlier versions had a second package for the popup. If you installed it, remove it:

```sh
tern plugin remove devcli-popover
```

</details>

<details>
<summary><b>The plugin cannot find <code>dev</code></b></summary>

It looks in this order: `DEV_TERN_BIN` if set, then `PATH`, then the configured [mise](https://mise.jdx.dev) shim and
the newest mise install.

If Tern starts with a different `PATH` than your shell, run `dev: Execution environment` to use the tools of an
initialized shell. `dev doctor` checks the rest.

</details>

<details>
<summary><b>Running the tests</b></summary>

Tests run with [Lune](https://github.com/lune-org/lune) against a real `dev` binary. Each file in `test/` is a
standalone scenario.

```sh
DEV_TERN_BIN=/path/to/dev lune run test/widget.luau
```

</details>

The images show a demo setup with made-up projects, names and agents. No license has been chosen yet.
