# micro.vim

Small, independent Vim9 modules in the spirit of [mini.nvim](https://github.com/nvim-mini/mini.nvim).
Each module is one file and does nothing until you enable it.

## Modules

- **micro.pairs** — autopairs for brackets and quotes in Insert mode.
- **micro.surround** — add, delete and replace surroundings like `()`, quotes and tags.
- **micro.pick** — fuzzy picker in a popup for files, buffers and live grep.
- **micro.pack** *(experimental)* — plugin manager modelled on Neovim's
  `vim.pack`: parallel installs, a lockfile, updates you review before
  applying them, and lazy loading in the style of lazy.nvim.

Requires *Vim >= 9.1*.

> [!WARNING]
> micro.pack is experimental: its options and commands may still change.

## Install

### With micro.pack

Put this at the top of your vimrc. It clones micro.vim on first start and
lets micro.pack manage it from then on:

```vim
vim9script
const data = empty($XDG_DATA_HOME) ? expand('~/.local/share') : $XDG_DATA_HOME
const site = data .. '/vim/site'
const micro_path = site .. '/pack/micro/opt/micro.vim'
if !isdirectory(micro_path)
  system($'git clone --filter=blob:none https://github.com/hhschen/micro.vim {shellescape(micro_path)}')
endif
&packpath = site .. ',' .. &packpath
packadd! micro.vim

import autoload 'micro/pack.vim'
pack.Add([
  'hhschen/micro.vim',
  # your other plugins
])

filetype plugin indent on
syntax on
```

### As a package

```sh
git clone https://github.com/hhschen/micro.vim ~/.config/vim/pack/plugins/start/micro.vim
```

Then generate the help tags once: `:helptags ALL`.

## Setup

Enable modules by putting them in `g:micro` in your vimrc, before micro.vim
is loaded. An empty dict enables a module with its defaults; leave a module
out to keep it off.

```vim
vim9script
g:micro = {
  pairs: {},
  surround: {},
  pick: {},
}
```

micro.pack is not part of `g:micro`: you use it by importing it, as above.

```vim
pack.Add([
  'tpope/vim-fugitive',
  {src: 'mbbill/undotree', cmd: 'UndotreeToggle'},
  {src: 'preservim/vim-markdown', ft: 'markdown'},
])
```

`:MicroPack` shows the status of your plugins, `:MicroPackUpdate` updates
them and `:MicroPackDel` removes them.

See `:help micro.vim` for the keys and options of each module, and
`:help micro-pack` for the plugin manager.

## Tests

The tests run in a headless Vim and use only its built-in `assert_*()`
functions:

```sh
test/run.sh                          # all tests
TEST_FILTER=surround test/run.sh     # only tests whose name matches
VIM=/path/to/vim test/run.sh         # another Vim binary
```

Tests live in `test/test_*.vim`; each `def g:Test_*()` is one test and starts
in a fresh empty buffer. GitHub Actions runs them on every push and pull request.

## Acknowledgements

- [mini.nvim](https://github.com/nvim-mini/mini.nvim)
- [`vim.pack`](https://neovim.io/doc/user/pack.html)
- [lazy.nvim](https://github.com/folke/lazy.nvim).
