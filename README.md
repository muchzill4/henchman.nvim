# 🕴️ henchman.nvim

An extension for neovim that lets you delegate code context to terminal-based coding agents.

Useful when you want to stay in vim, grab the current file or visual selection, and ship it to a nearby agent prompt without copy/paste gymnastics.

For an in-editor reference, see `:help henchman` after installing.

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

Compose lets you edit your prompt before sending it. Send another selection
while Compose is open to add it to the same prompt.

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

Rex, tmux, and Kitty reuse your last terminal across Neovim restarts. If it's
gone, `open()` or `send()` starts a new one. Each client uses the working
directory it was configured in; `:cd` doesn't switch its target.

The built-in Neovim terminal adapter only remembers its terminal until Neovim exits.

## Target status

Use `client.has_target()` to show whether Henchman has a remembered terminal.
A remembered terminal doesn't mean the agent is still running.

After creating your `client`, add this to your Neovim config to show `[H]`
just before the cursor position in a default-style statusline:

```lua
function _G.henchman_status()
  return client.has_target() and "[H] " or ""
end

vim.o.statusline = "%<%f %h%w%m%r%=%{v:lua.henchman_status()}%-14.(%l,%c%V%) %P"
```

If you already customize `'statusline'`, keep your format and insert
`%{v:lua.henchman_status()}` where you want the badge.

## Attach to an existing terminal

With Rex, tmux, or Kitty, `client.attach()` lets you pick an existing terminal
without sending a prompt. To skip the picker, pass a terminal ID as a string:
`client.attach("%12")` for a tmux pane, `client.attach("42")` for a Kitty
window, or `client.attach(block_id)` for a Rex terminal block. If the ID isn't
found, your current target stays unchanged.

`client.detach()` forgets the target without closing the terminal. The next
`open()` or `send()` starts a new terminal.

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

Run Neovim inside Rex to use this adapter.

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
