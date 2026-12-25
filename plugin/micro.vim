vim9script
# micro.vim/plugin/micro.vim
# The only file of micro.vim that Vim sources at startup. It loads the
# modules enabled in g:micro; the modules are in autoload/micro/.

import autoload '../autoload/micro/pick.vim'

# Is the module enabled and not loaded yet? Sourcing a module twice can break
# its script variables (E1150), and this file may well be sourced again.
def Todo(name: string): bool
  return has_key(get(g:, 'micro', {}), name) && !exists($'g:loaded_micro_{name}')
enddef

def Load(name: string)
  if Todo(name)
    execute $'runtime autoload/micro/{name}.vim'
  endif
enddef

# Needed from the start
for name in ['files', 'misc', 'pairs', 'surround']
  Load(name)
endfor

# Only does something in Insert mode: loaded on the first InsertEnter
if Todo('cmp')
  augroup MicroCmpLoad
    autocmd!
    autocmd InsertEnter * ++once Load('cmp')
  augroup END
endif

# Loaded on first use, by the import above
if Todo('pick')
  g:loaded_micro_pick = 1
  command -nargs=? -complete=customlist,pick.PickComplete Pick pick.PickCommand(<q-args>)
  nnoremap <Plug>(micro-pick-files) <ScriptCmd>pick.PickFiles()<CR>
  nnoremap <Plug>(micro-pick-buffers) <ScriptCmd>pick.PickBuffers()<CR>
  nnoremap <Plug>(micro-pick-grep) <ScriptCmd>pick.PickGrep()<CR>
endif
