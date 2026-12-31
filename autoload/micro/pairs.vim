vim9script noclear
# micro.vim/autoload/micro/pairs.vim
# micro.pairs: autopairs in Insert mode (modelled after mini.pairs)
#
#   ( [ {        insert the pair and put the cursor inside: (|)
#   ) ] }        jump over the closing character if it is next: (|) -> ()|
#   " ' `        jump over if next, otherwise insert the pair
#   <BS>         inside an empty pair, delete both: (|) -> |
#   <CR>         inside brackets, open an indented line in between:
#                  {|}  ->  {
#                         |
#                       }
#
# A pair is not inserted (or jumped out of) after a backslash, and ' is not paired after a
# letter, so typing don't or \( works as expected.
#
# Enable with g:micro.pairs = {...}. Options:
#   mappings: false     skip default mappings; map <Plug>(micro-pairs-*) yourself
#
# Turn off at runtime with g:micropairs_disable = true (b:micropairs_disable
# for one buffer, e.g. from a FileType autocommand).

if exists('g:loaded_micro_pairs') || !has_key(get(g:, 'micro', {}), 'pairs')
  finish
endif
g:loaded_micro_pairs = 1

# Options for this module: the dict at g:micro.pairs
const config: dict<any> = g:micro.pairs

# action:  open      insert the pair
#          close     jump over the closing character
#          closeopen jump over if next, otherwise open
# neigh:   regex the two characters around the cursor (before .. after)
#          must match for the action to happen
const pairs: dict<dict<string>> = {
  '(':  {action: 'open',      pair: '()', neigh: '[^\\].'},
  '[':  {action: 'open',      pair: '[]', neigh: '[^\\].'},
  '{':  {action: 'open',      pair: '{}', neigh: '[^\\].'},
  ')':  {action: 'close',     pair: '()', neigh: '[^\\].'},
  ']':  {action: 'close',     pair: '[]', neigh: '[^\\].'},
  '}':  {action: 'close',     pair: '{}', neigh: '[^\\].'},
  '"':  {action: 'closeopen', pair: '""', neigh: '[^\\].'},
  "'":  {action: 'closeopen', pair: "''", neigh: '[^[:alpha:]\\].'},
  '`':  {action: 'closeopen', pair: '``', neigh: '[^\\].'},
}
const bs_pairs = ['()', '[]', '{}', '""', "''", '``']
const cr_pairs = ['()', '[]', '{}']

# <C-g>U keeps the cursor move inside the same undo step, so . still repeats
const left = "\<C-g>U\<Left>"
const right = "\<C-g>U\<Right>"

def Disabled(): bool
  return get(g:, 'micropairs_disable', false) || get(b:, 'micropairs_disable', false)
enddef

# Characters before and after the cursor; a space stands in at line edges
def Before(): string
  const c = col('.')
  return c == 1 ? ' ' : matchstr(getline('.'), '.\%' .. c .. 'c')
enddef

def After(): string
  const ch = matchstr(getline('.'), '\%' .. col('.') .. 'c.')
  return ch == '' ? ' ' : ch
enddef

# Is the cursor after a backslash that escapes what comes next?
def Escaped(): bool
  return len(matchstr(strpart(getline('.'), 0, col('.') - 1), '\\*$')) % 2 == 1
enddef

def Open(key: string): string
  const p = pairs[key]
  if Disabled() || Before() .. After() !~ p.neigh
    return key
  endif
  return p.pair .. left
enddef

def Close(key: string): string
  if !Disabled() && After() ==# key && !Escaped()
    return right
  endif
  return key
enddef

def CloseOpen(key: string): string
  if !Disabled() && After() ==# key && !Escaped()
    return right
  endif
  return Open(key)
enddef

def Key(key: string): string
  const action = pairs[key].action
  if action ==# 'open'
    return Open(key)
  elseif action ==# 'close'
    return Close(key)
  endif
  return CloseOpen(key)
enddef

def BS(): string
  if !Disabled() && index(bs_pairs, Before() .. After()) >= 0
    return "\<BS>\<Del>"
  endif
  return "\<BS>"
enddef

def CR(): string
  # Let the completion menu have <CR> when an item is selected
  if pumvisible() && complete_info(['selected']).selected != -1
    return "\<C-y>"
  endif
  const prefix = pumvisible() ? "\<C-e>" : ''
  if !Disabled() && index(cr_pairs, Before() .. After()) >= 0
    return prefix .. "\<CR>\<C-o>O"
  endif
  return prefix .. "\<CR>"
enddef

# ---------------------------------------------------------------------------
# Mappings
# ---------------------------------------------------------------------------
for key in keys(pairs)
  execute $'inoremap <expr> <Plug>(micro-pairs-{key}) Key({string(key)})'
endfor
inoremap <expr> <Plug>(micro-pairs-bs) BS()
inoremap <expr> <Plug>(micro-pairs-cr) CR()

if get(config, 'mappings', true)
  for key in keys(pairs)
    execute $'imap {key} <Plug>(micro-pairs-{key})'
  endfor
  imap <BS> <Plug>(micro-pairs-bs)
  imap <CR> <Plug>(micro-pairs-cr)
endif
