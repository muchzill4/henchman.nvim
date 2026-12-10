# 🕴️ henchman.nvim

An extension for neovim that lets you delegate code context to terminal-based coding agents.

Useful when you want to stay in vim, grab the current file or visual selection, and ship it to a nearby agent prompt without copy/paste gymnastics.

## Setup

### Install

```lua
vim.pack.add {
  "https://github.com/muchzill4/henchman.nvim",
}
```

### Configure

```lua
local henchman = require "henchman"

local client = henchman.new {
  adapter = henchman.adapter.neovim {
    command = { "pi" },
    launch_type = "window",
    initial_send_delay_ms = 1500,
  },
}

vim.keymap.set("n", "<leader>A", function() client.open { focus = true } end)
vim.keymap.set("n", "<leader>a", function() client.send { focus = true, compose = true } end)
vim.keymap.set("v", "<leader>a", function() client.send_selection { focus = true, compose = true } end)
```

## API

```lua
client.open()
client.send()
client.send "explain the code around my cursor"
client.send_selection "refactor this"
```

## Compose

Compose opens a temporary markdown buffer before sending the prompt. If it is already open, Henchman reuses it and appends the new context after a blank line, so multiple visual selections can be composed into one prompt.

```lua
client.send { compose = true }
client.send_selection { compose = true }
```

Write the compose buffer to submit it:

```vim
:wq
```

## Focus

Pass `focus = true` when you want henchman to jump to the agent after opening or sending.

```lua
client.open { focus = true }
client.send { focus = true }
client.send_selection { focus = true }
```

## Remembered terminals

Rex, tmux, and Kitty remember terminals Henchman launches or attaches to under
`stdpath("state") .. "/henchman"`. The bookmark is scoped to the adapter,
command, and working directory at client setup. Changing directories later
doesn't change the target. After Neovim restarts, `open()` or `send()` reuses the
saved terminal if it can verify that it's still the same target. No terminal
labels or options are changed.

If the saved terminal is gone, `open()` launches a replacement. `send()` also
launches a replacement, waits for startup, and sends the prompt there. If the
backend can't be inspected, Henchman reports the error and leaves the bookmark
untouched.

The built-in Neovim terminal adapter only remembers its target until Neovim exits.

## Attach to an existing terminal

With Rex, tmux, or Kitty, `client.attach()` opens a picker of existing terminals.
It shows the foreground process when available; the process name is a hint,
not a guarantee that the harness is running. A fuzzy `vim.ui.select` provider
such as fzf-lua makes the list searchable.

To skip the picker, pass the backend's terminal ID as a string:
`client.attach("%12")` for a tmux pane, `client.attach("42")` for a Kitty
window, or `client.attach(block_id)` for a terminal block in the configured
Rex session. Henchman looks up and saves the full terminal identity, including
the server instance ID for Rex. If the ID can't be resolved to an eligible
terminal, the previous target is unchanged.

Selecting a terminal replaces the client's remembered target without sending
anything or changing the terminal's name. `client.detach()` clears the bookmark
without closing the terminal. The next `open()` or `send()` launches a new one.
The Neovim terminal adapter doesn't support these commands.

```lua
vim.api.nvim_create_user_command("HenchmanAttach", client.attach, {})
vim.api.nvim_create_user_command("HenchmanDetach", client.detach, {})
```

## Adapters

### Kitty

Uses Kitty remote control to launch or reconnect to an agent window.

```lua
local client = require("henchman").new {
  adapter = require("henchman").adapter.kitty {
    command = { vim.env.SHELL, "-c", "pi" },
    launch_type = "window", -- window | tab | os-window
  },
}
```

### Neovim terminal

Uses a neovim terminal split as the agent window.

```lua
local client = require("henchman").new {
  adapter = require("henchman").adapter.neovim {
    command = { "pi" },
  },
}
```

### Rex

Uses Rex terminal blocks in the session containing Neovim's `REX_BLOCK`.

```lua
local client = require("henchman").new {
  adapter = require("henchman").adapter.rex {
    command = { "pi" },
  },
}
```

### Tmux

Uses a tmux window or pane as the agent terminal.

Requires Neovim to be running inside a tmux session.

```lua
local client = require("henchman").new {
  adapter = require("henchman").adapter.tmux {
    command = { "pi" },
    launch_type = "window", -- window | pane
  },
}

-- Pane split example:
local pane_client = require("henchman").new {
  adapter = require("henchman").adapter.tmux {
    command = { "pi" },
    launch_type = "pane",
    pane_direction = "horizontal", -- horizontal | vertical
  },
}
```
