# micro.vim

Small, independent Vim9 modules in the spirit of [mini.nvim](https://github.com/nvim-mini/mini.nvim).
Each module is one file and does nothing until you enable it.

## Modules

- **micro.pairs** — autopairs for brackets and quotes in Insert mode.
- **micro.surround** — add, delete and replace surroundings like `()`, quotes and tags.
- **micro.pick** — fuzzy picker in a popup for files, buffers and live grep.

Requires *Vim >= 9.1*.

## Install

As a package:

```sh
git clone https://github.com/<you>/micro.vim ~/.config/vim/pack/plugins/start/micro.vim
```

Then generate the help tags once: `:helptags ALL`.

## Setup

Enable modules by putting them in `g:micro` in your vimrc. An empty dict
enables a module with its defaults; leave a module out to keep it off.

```vim
vim9script
g:micro = {
  pairs: {},
  surround: {},
  pick: {},
}
```

See `:help micro.vim` for the keys and options of each module.

## Acknowledgements

micro.vim is a Vim9 port of ideas from [mini.nvim](https://github.com/nvim-mini/mini.nvim)
by Evgeni Chasnovski.

