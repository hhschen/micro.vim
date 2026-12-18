# micro.vim

Small, independent Vim9 modules in the spirit of [mini.nvim](https://github.com/nvim-mini/mini.nvim).
Each module is one file and does nothing until you enable it.

## Modules

| Module | Description |
| --- | --- |
| micro.pairs | Autopairs |
| micro.surround | Surround actions |
| micro.pick | Fuzzy picker for files, buffers and grep |
| micro.files | Edit directories like a buffer |
| micro.misc | Project root, restore cursor, terminal background, sudo write |
| micro.cmp | Completion and signature help (via yegappan/lsp), LSP snippets |
| micro.pack *(experimental)* | Plugin manager |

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

g:micro = {pairs: {}, pick: {}}   # see Setup

filetype plugin indent on
syntax on
```

### As a package

```sh
git clone https://github.com/hhschen/micro.vim ~/.config/vim/pack/plugins/start/micro.vim
```

Then generate the help tags once: `:helptags ALL`.

## Setup

Turn modules on in `g:micro`, anywhere in your vimrc. `{}` uses the defaults;
a module left out stays off.

```vim
g:micro = {pairs: {}, surround: {}, pick: {}, files: {}, misc: {}}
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
VIMPROG=/path/to/vim test/run.sh     # another Vim binary
```

Tests live in `test/test_*.vim`; each `def g:Test_*()` is one test and starts
in a fresh empty buffer. GitHub Actions runs them on every push and pull request.

## Acknowledgements

- [mini.nvim](https://github.com/nvim-mini/mini.nvim)
- [`vim.pack`](https://neovim.io/doc/user/pack.html)
- [lazy.nvim](https://github.com/folke/lazy.nvim).
