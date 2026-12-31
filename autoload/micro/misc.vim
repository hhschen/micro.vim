vim9script noclear
# micro.vim/autoload/micro/misc.vim
# micro.misc: small things that do not need a module of their own (modelled
# after mini.misc, only the parts that are useful in Vim)
#
# Enable with g:micro.misc = {...}. Options (all off by default):
#   auto_root: true       on entering a buffer, :cd to its project root: the
#                         nearest directory above the file with .git or
#                         Makefile. A list sets the names, e.g. ['.git', '*.sln']
#   restore_cursor: true  on opening a file, put the cursor where it was when
#                         the file was last closed (from the viminfo file).
#                         A dict sets {center: true, ignore_filetype: [...]}
#   termbg_sync: true     in a terminal, set the terminal's background to the
#                         Normal background, so no "frame" of another colour
#                         shows around Vim; reset when Vim exits or suspends
#   sudo_write: true      :w (:wq, :x, ZZ) a file you have no permission to
#                         write: write it with sudo, which asks for the
#                         password in the terminal. A string is the command
#                         to use instead of sudo, e.g. 'doas'

if exists('g:loaded_micro_misc') || !has_key(get(g:, 'micro', {}), 'misc')
  finish
endif
g:loaded_micro_misc = 1

# Options for this module: the dict at g:micro.misc
const config: dict<any> = g:micro.misc

# An option is on when true, or set to a list, dict or string
def On(name: string): bool
  const v = get(config, name, false)
  return type(v) == v:t_bool ? v : type(v) == v:t_number ? v != 0 : true
enddef

def Error(msg: string)
  echohl ErrorMsg | echomsg msg | echohl None
enddef

# ---------------------------------------------------------------------------
# auto_root
# ---------------------------------------------------------------------------
var root_cache: dict<string> = {}

def RootNames(): list<string>
  const opt = get(config, 'auto_root', false)
  return type(opt) == v:t_list ? opt : ['.git', 'Makefile']
enddef

def HasName(dir: string, name: string): bool
  if name =~ '[*?[]'
    return !empty(globpath(escape(dir, ','), name, true, true))
  endif
  return getftype(dir .. '/' .. name) != ''
enddef

# The nearest directory at or above dir with one of names in it, or ''
def FindRoot(dir: string, names: list<string>): string
  if has_key(root_cache, dir)
    return root_cache[dir]
  endif
  var d = dir
  var root = ''
  while true
    if names->indexof((_, n) => HasName(d, n)) >= 0
      root = d
      break
    endif
    const up = fnamemodify(d, ':h')
    if up == d
      break
    endif
    d = up
  endwhile
  root_cache[dir] = root
  return root
enddef

def AutoRoot()
  if &buftype != '' || get(b:, 'microautoroot_disable', false)
    return
  endif
  const name = expand('%:p')
  if name == '' || name =~ '^\a\+://'
    return
  endif
  const dir = fnamemodify(name, ':h')
  if !isdirectory(dir)
    return
  endif
  const root = FindRoot(dir, RootNames())
  if root != '' && root != getcwd()
    chdir(root)
  endif
enddef

# ---------------------------------------------------------------------------
# restore_cursor
# ---------------------------------------------------------------------------
def RestoreCursor()
  const opt = get(config, 'restore_cursor', false)
  const opts: dict<any> = type(opt) == v:t_dict ? opt : {}
  # line('.') > 1: the cursor was put somewhere already, e.g. vim +10 file
  if &buftype != '' || line('.') > 1
      || index(get(opts, 'ignore_filetype', ['gitcommit', 'gitrebase']), &filetype) >= 0
    return
  endif
  const mark = line("'\"")
  if mark < 1 || mark > line('$')
    return
  endif
  normal! g`"zv
  if get(opts, 'center', true)
    normal! zz
  endif
enddef

# ---------------------------------------------------------------------------
# termbg_sync
# ---------------------------------------------------------------------------
# OSC 11 sets the terminal's background colour, OSC 111 resets it. Vim asks
# the terminal for its colour at startup (t_RB); the answer, in
# v:termrbgresp, is the colour to go back to.

# Normal's background as #rrggbb, or '' if it has none Vim can tell
def NormalBg(): string
  const id = synIDtrans(hlID('Normal'))
  if &termguicolors
    const bg = synIDattr(id, 'bg#', 'gui')
    return bg =~ '^#\x\{6}$' ? bg : ''
  endif
  const n = str2nr(synIDattr(id, 'bg', 'cterm'))
  if synIDattr(id, 'bg', 'cterm') !~ '^\d\+$' || n < 16 || n > 255
    return ''    # 0-15 are whatever the terminal's palette makes them
  elseif n >= 232
    const g = 8 + (n - 232) * 10
    return printf('#%02x%02x%02x', g, g, g)
  endif
  const steps = [0, 95, 135, 175, 215, 255]
  const c = n - 16
  return printf('#%02x%02x%02x', steps[c / 36], steps[c / 6 % 6], steps[c % 6])
enddef

def TermbgSync()
  const bg = NormalBg()
  if bg != ''
    echoraw("\e]11;" .. bg .. "\x07")
  endif
enddef

def TermbgReset()
  const rgb = matchstr(v:termrbgresp, 'rgba\=:[0-9a-fA-F/]\+')
  echoraw(rgb == '' ? "\e]111\x07" : "\e]11;" .. rgb .. "\x07")
enddef


# ---------------------------------------------------------------------------
# sudo_write
# ---------------------------------------------------------------------------
# Vim refuses :w for a file you cannot write (E45/E505) before any
# autocommand runs; only :w! gets past that. So a buffer whose file cannot
# be written (or created) by you gets:
# - a command-line <CR> mapping that turns a plain :w, :update, :wq or :x
#   into its ! form (other command lines are left as they are), and ZZ the
#   same
# - a BufWriteCmd that writes the file through "sudo tee"
# - 'noreadonly'
# Other buffers are written by Vim as usual.

def SudoCmd(): string
  const opt = get(config, 'sudo_write', false)
  return type(opt) == v:t_string ? opt : 'sudo'
enddef

# The file exists and is not writable, or it is new and its directory is
# not writable
def NeedsSudo(file: string): bool
  if getftype(file) != ''
    return !filewritable(file)
  endif
  const dir = fnamemodify(file, ':h')
  return isdirectory(dir) && filewritable(dir) != 2
enddef

def SudoMark()
  const file = expand('<afile>:p')
  if &buftype != '' || exists('b:micro_sudo') || file == '' || file =~ '^\a\+://'
      || !NeedsSudo(file)
    return
  endif
  b:micro_sudo = true
  # No W10 warning on the first change: the file is going to be written
  setlocal noreadonly
  autocmd MicroMiscSudo BufWriteCmd <buffer> ++nested SudoWrite()
  cnoremap <buffer> <expr> <CR> <SID>SudoCR()
  nnoremap <buffer> ZZ <Cmd>update! \| quit<CR>
enddef

# Keys for <CR> on the command line: a plain write gets a !
def SudoCR(): string
  const cmd = getcmdtype() == ':' ? matchstr(getcmdline(), '^\s*\zs\a\+\ze\s*$') : ''
  var repl = ''
  if cmd =~ '^\%(w\|wr\%[ite]\|up\%[date]\)$'
    repl = cmd .. '!'
  elseif cmd == 'wq'
    repl = 'write! | quit'
  elseif cmd =~ '^\%(x\|xi\%[t]\|exi\%[t]\)$'
    repl = 'update! | quit'
  endif
  return repl == '' ? "\<CR>" : "\<C-e>\<C-u>" .. repl .. "\<CR>"
enddef

# BufWriteCmd replaces Vim's write and its BufWritePre/Post: run them here
def DoWriteEvent(event: string, file: string)
  # (exists('#event#pattern') compares patterns literally: '*' is not the
  # file. silent: no "No matching autocommands")
  if exists($'#{event}')
    execute $'silent doautocmd <nomodeline> {event}' fnameescape(file)
  endif
enddef

def SudoWrite()
  const target = expand('<afile>:p')
  const own = target == expand('%:p')
  # The lines :w was given ('[ and '] in BufWriteCmd); all for a plain :w
  var range = $"{line("'[")},{line("']")}"
  const whole = line("'[") == 1 && line("']") == line('$')
  DoWriteEvent('BufWritePre', target)
  if whole
    # The autocommands may have added or removed lines
    range = '%'
  endif
  if !NeedsSudo(target)
    # Written somewhere else, or the permissions changed: a plain write
    execute $'noautocmd keepalt :{range}write!' fnameescape(target)
  else
    # The buffer as Vim would write it ('fileformat', 'fileencoding', ...)
    const tmp = tempname()
    execute $'noautocmd keepalt silent :{range}write!' fnameescape(tmp)
    const cmd = $'{SudoCmd()} tee -- {shellescape(target)} < {shellescape(tmp)} > /dev/null'
    var out = ''
    if has('gui_running')
      out = system(cmd)    # no terminal to ask in: needs a cached sudo or SUDO_ASKPASS
    else
      execute 'silent !' .. escape(cmd, '!%#')
      redraw!
    endif
    const status = v:shell_error
    delete(tmp)
    if status != 0
      Error($'micro.misc: {SudoCmd()} could not write {target} (exit {status}){out == "" ? "" : ": " .. trim(out)}')
      return
    endif
    if own
      # Read it back: Vim's idea of the file's time and size is updated, so
      # no "file changed" warning follows. Undo and the view are kept.
      const view = winsaveview()
      setlocal nomodified
      silent edit!
      setlocal noreadonly
      winrestview(view)
    endif
    echomsg $'"{fnamemodify(target, ":~:.")}" written with {SudoCmd()}'
  endif
  if own && whole
    setlocal nomodified
  endif
  DoWriteEvent('BufWritePost', target)
enddef

# ---------------------------------------------------------------------------
# Setup
# ---------------------------------------------------------------------------
augroup MicroMisc
  autocmd!
  if On('auto_root')
    set noautochdir
    autocmd BufEnter * ++nested AutoRoot()
  endif
  if On('restore_cursor')
    autocmd BufReadPost * RestoreCursor()
  endif
  if On('termbg_sync') && !has('gui_running')
    autocmd VimEnter,ColorScheme,VimResume * TermbgSync()
    autocmd VimLeavePre,VimSuspend * TermbgReset()
    if v:vim_did_enter
      TermbgSync()
    endif
  endif
  if On('sudo_write')
    autocmd BufReadPost,BufNewFile,BufFilePost * SudoMark()
  endif
augroup END
augroup MicroMiscSudo
  autocmd!
augroup END

# Enabled after startup: the current buffer is already there
if v:vim_did_enter && On('auto_root')
  AutoRoot()
endif
