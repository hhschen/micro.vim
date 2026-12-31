vim9script noclear
# micro.vim/autoload/micro/files.vim
# micro.files: edit directories like a buffer (the idea of oil.nvim, file
# operations only), in a sidebar or in any window
#
#   :Files [dir]     open or close the sidebar on the left; with dir, show dir
#                    there. Without dir it opens at the directory of the
#                    current file (with that file under the cursor), or the
#                    current directory.
#   :e {dir}, vim .  edit the directory in this window (instead of netrw)
#
# Each line is an entry, directories end with "/". Edit the lines with any
# Vim command: change a name to rename, delete a line to delete, add a line
# to create ("name/" is a directory, "a/b/c.txt" makes a/ and b/ too), yank
# lines and put them in another directory to copy, delete and put them to
# move. Nothing happens on disk until :w, which lists the operations and
# asks first; edits in several directories are applied together. u undoes
# an edit, :e! drops the edits of a directory.
#
# Every line starts with a hidden id ("/000012 "): it is how a line is known to
# be an existing entry, so a yanked line is a copy of that entry. A line you
# type has none, so it is a new entry.
#
# Keys in a directory buffer (normal mode), named as in g:micro.files.mappings:
#   go_in          <CR>   open the directory or file (from the sidebar, a file
#                         opens in the window you came from)
#   go_in_plus     l      the same, and close the sidebar after opening a file
#   go_out         -      parent directory
#   go_out_plus    h      parent directory (the same as go_out)
#   vsplit         <C-s>  open in a vertical split
#   tab            <C-t>  open in a new tab
#   toggle_hidden  g.     show or hide dotfiles
#   show_help      g?     show the keys
#   close          q      close the sidebar
# (h and l are not cursor moves here: use other motions to move in a name)
#
# Mappings (none by default), e.g.:
#   nmap <leader>e <Plug>(micro-files)        toggle the sidebar
#   nmap -         <Plug>(micro-files-parent) directory of the current file
#
# Enable with g:micro.files = {...}. Options:
#   width: 30           sidebar width (columns)
#   hidden: false       show dotfiles
#   confirm: true       false applies :w without asking
#   netrw: true         edit directories with micro.files instead of netrw
#   mappings: {}        keys to change, e.g. {go_in_plus: 'L', go_out_plus: ''}
#                       ('' for none); false for none of the keys above
#
# Highlight groups:
#   MicroFilesDir     (default: Directory)   directories

if exists('g:loaded_micro_files') || !has_key(get(g:, 'micro', {}), 'files')
  finish
endif
g:loaded_micro_files = 1

# Options for this module: the dict at g:micro.files
const config: dict<any> = g:micro.files

const scheme = 'microfiles://'

def DefineHighlights()
  highlight default link MicroFilesDir Directory
enddef
DefineHighlights()
augroup MicroFilesHighlight
  autocmd!
  autocmd ColorScheme * DefineHighlights()
augroup END

# id -> {path, dir}: every entry listed since the last :w. A line's id says
# which entry it is while it is renamed, copied or moved.
var entries: dict<dict<any>> = {}
var next_id = 1
var hidden: bool = get(config, 'hidden', false)

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------
# Directory key: absolute, with "/" at the end
def DirKey(dir: string): string
  const d = fnamemodify(dir, ':p')
  return d =~ '/$' ? d : d .. '/'
enddef

def BufName(dir: string): string
  return scheme .. dir
enddef

def IsFilesBuf(buf: number): bool
  return strpart(bufname(buf), 0, len(scheme)) ==# scheme
enddef

def DirOf(buf: number): string
  return strpart(bufname(buf), len(scheme))
enddef

# Path of name typed in dir: "a/" -> dir/a, "../x" -> the parent's x
def Join(dir: string, name: string): string
  return simplify(dir .. substitute(name, '/\+$', '', ''))
enddef

def Under(path: string, root: string): bool
  return strpart(path, 0, len(root) + 1) ==# root .. '/'
enddef

def Short(path: string): string
  return fnamemodify(path, ':~:.')
enddef

def Msg(text: string, hl = 'WarningMsg')
  execute 'echohl' hl
  echomsg 'micro.files: ' .. text
  echohl None
enddef

# ---------------------------------------------------------------------------
# Directory buffers
# ---------------------------------------------------------------------------
# A line: {id, name}; id 0 for a line without one (a new entry)
def Parse(line: string): dict<any>
  const m = matchlist(line, '^/\(\d\+\) \(.*\)$')
  return empty(m) ? {id: 0, name: line} : {id: str2nr(m[1]), name: m[2]}
enddef

def ReadDir(dir: string): list<dict<any>>
  var items: list<dict<any>> = []
  for e in readdirex(dir, (e) => hidden || e.name !~ '^\.' ? 1 : 0)
    const isdir = e.type == 'dir' || e.type == 'linkd' || e.type == 'junction'
    items->add({name: e.name .. (isdir ? '/' : ''), path: dir .. e.name, dir: isdir})
  endfor
  # Directories first, then by name (case is ignored unless names tie)
  return items->sort((a, b) => {
    if a.dir != b.dir
      return a.dir ? -1 : 1
    endif
    return a.name ==? b.name ? (a.name ==# b.name ? 0 : a.name <# b.name ? -1 : 1)
      : a.name <? b.name ? -1 : 1
  })
enddef

# Fill buffer buf with its directory as it is on disk (not an edit: it
# cannot be undone, and the buffer is not modified)
def Fill(buf: number)
  const dir = DirOf(buf)
  var lines: list<string> = []
  var orig: list<number> = []
  for item in isdirectory(dir) ? ReadDir(dir) : []
    const id = next_id
    next_id += 1
    entries[id] = {path: item.path, dir: item.dir}
    orig->add(id)
    # All ids have the same width: moving up and down keeps the cursor in
    # the same column of the names
    lines->add(printf('/%06d %s', id, item.name))
  endfor
  setbufvar(buf, 'microfiles_orig', orig)
  setbufvar(buf, '&modifiable', true)
  setbufvar(buf, '&undolevels', -1)
  silent deletebufline(buf, 1, '$')
  setbufline(buf, 1, lines)
  # -123456: the local value is unset, the global one is used again
  setbufvar(buf, '&undolevels', -123456)
  setbufvar(buf, '&modified', false)
enddef

# Line number (1-based) of the entry named name in buf, 0 if none
def FindLine(buf: number, name: string): number
  if name == ''
    return 0
  endif
  const base = substitute(name, '/$', '', '')
  const n = indexof(getbufline(buf, 1, '$'), (_, l) => {
    const entry = Parse(l).name
    return entry ==# base || entry ==# base .. '/'
  })
  return n + 1
enddef

# Put the cursor of window win on line lnum, after the hidden id
def PlaceCursor(win: number, lnum: number)
  const text = getbufline(winbufnr(win), lnum)->get(0, '')
  win_execute(win, $'call cursor({lnum}, {max([1, matchend(text, "^/\\d\\+ ") + 1])})')
enddef

# BufReadCmd: set up a directory buffer
def OnRead()
  const buf = str2nr(expand('<abuf>'))
  setlocal buftype=acwrite bufhidden=hide noswapfile nobuflisted
  Fill(buf)
  setlocal filetype=microfiles syntax=microfiles
  for [name, key] in items(Mappings())
    if key != ''
      execute 'nmap <buffer> <nowait>' key $'<Plug>(micro-files-{tr(name, "_", "-")})'
    endif
  endfor
  # I would insert before the hidden id
  nnoremap <buffer> I <ScriptCmd>KeepCursor(true)<CR>i
  augroup MicroFilesBuffer
    autocmd! * <buffer>
    autocmd CursorMoved,CursorMovedI,InsertEnter <buffer> KeepCursor()
  augroup END
enddef

# Syntax: hide the ids, highlight directories. On the Syntax event, so that
# :syntax on (which clears it) brings it back.
def DefineSyntax()
  syntax clear
  syntax match MicroFilesDir /.*\/$/
  syntax match MicroFilesId /^\/\d\+ / conceal
enddef

# The id is hidden: keep the cursor out of it
def KeepCursor(start = false)
  const m = matchend(getline('.'), '^/\d\+ ')
  if m > 0 && (start || col('.') <= m)
    cursor(line('.'), m + 1)
  endif
enddef

# Window options of a directory buffer
def OnWinEnter()
  setlocal conceallevel=3 concealcursor=nvic nowrap
  if get(w:, 'microfiles_sidebar', false)
    setlocal winfixwidth nonumber norelativenumber nofoldenable signcolumn=no
  endif
enddef

# Show directory dir in this window, with the cursor on the entry named select
def Edit(dir: string, select = '')
  # hide: a modified buffer stays loaded in the background, as with 'hidden'
  execute 'keepalt hide edit' fnameescape(BufName(dir))
  const n = FindLine(bufnr(), select)
  PlaceCursor(win_getid(), n > 0 ? n : line('.'))
enddef

const default_mappings = {
  close: 'q',
  go_in: '<CR>',
  go_in_plus: 'l',
  go_out: '-',
  go_out_plus: 'h',
  vsplit: '<C-s>',
  tab: '<C-t>',
  toggle_hidden: 'g.',
  show_help: 'g?',
}

# The keys of the directory buffers: name -> key ('' for none)
def Mappings(): dict<string>
  const opt = get(config, 'mappings', {})
  if type(opt) != v:t_dict
    return opt ? copy(default_mappings) : {}
  endif
  return extend(copy(default_mappings), opt)
enddef

# Directory buffers that are loaded
def Buffers(): list<number>
  return getbufinfo({bufloaded: 1})
    ->filter((_, b) => IsFilesBuf(b.bufnr) && has_key(b.variables, 'microfiles_orig'))
    ->mapnew((_, b) => b.bufnr)
enddef

# ---------------------------------------------------------------------------
# Computing the file operations
#   {op: create/copy/move/delete, src, dst, dir (create: a directory)}
# ---------------------------------------------------------------------------
def Exists(path: string, over: dict<bool>): bool
  return has_key(over, path) ? over[path] : getftype(path) != ''
enddef

# A rename that only changes case where the file system ignores case: the
# destination "exists", but it is the file itself, not another entry
def CaseOnly(o: dict<any>): bool
  return o.op == 'move' && o.src !=# o.dst && o.src ==? o.dst
    && index(readdir(fnamemodify(o.dst, ':h')), fnamemodify(o.dst, ':t')) < 0
enddef

# Can todo[i] run now?
# - Its destination must be free: a path that is deleted or moved away goes
#   first.
# - What is put inside a directory that is deleted waits for the delete.
# - A move or delete of P waits for every other operation that reads from P,
#   a move also for those that write inside it.
def Ready(todo: list<dict<any>>, i: number, over: dict<bool>): bool
  var o = todo[i]
  if o.dst != '' && Exists(o.dst, over) && !CaseOnly(o)
    return false
  endif
  if o.dst != '' && indexof(todo, (_, t) => t.op == 'delete'
      && Under(o.dst, t.src) && !Under(o.src, t.src)) >= 0
    return false
  endif
  if o.op != 'move' && o.op != 'delete'
    return true
  endif
  for j in range(len(todo))
    var t = todo[j]
    if j != i && ((t.src != '' && (t.src ==# o.src || Under(t.src, o.src)))
        || (o.op == 'move' && t.dst != '' && Under(t.dst, o.src)))
      return false
    endif
  endfor
  return true
enddef

# All operations of all directory buffers, in an order that works, or a
# string: the error
def Plan(): any
  var ops: list<dict<any>> = []
  var occ: dict<list<string>> = {}    # id -> destinations of its lines
  var dsts: dict<bool> = {}
  const bufs = Buffers()
  # path -> its id in the lists as they are now. A line yanked before its
  # directory was read again has an older id for the same path.
  var current: dict<number> = {}
  for buf in bufs
    for id in getbufvar(buf, 'microfiles_orig')
      current[entries[id].path] = id
    endfor
  endfor
  for buf in bufs
    const dir = DirOf(buf)
    for text in getbufline(buf, 1, '$')
      const line = Parse(text)
      # Blanks around a name are dropped, unless the entry is named so
      const entry = get(entries, line.id, {path: ''})
      const same = fnamemodify(entry.path, ':t') ==# substitute(line.name, '/$', '', '')
      const name = same && line.name != '' ? line.name : trim(line.name)
      if name == ''
        continue
      endif
      if name =~ '^\.\.\=/\=$'
        return $'invalid name: {name}'
      endif
      if line.id > 0 && !has_key(entries, line.id)
        return $'unknown entry: {name} (put from before the last :w?)'
      endif
      const dst = Join(dir, name)
      if has_key(dsts, dst)
        return $'two entries named {Short(dst)}'
      endif
      dsts[dst] = true
      if line.id == 0
        ops->add({op: 'create', src: '', dst: dst, dir: name =~ '/$'})
      else
        const id = get(current, entry.path, line.id)
        occ[id] = get(occ, id, [])->add(dst)
      endif
    endfor
  endfor
  for buf in bufs
    for id in getbufvar(buf, 'microfiles_orig')
      const src = entries[id].path
      var to = get(occ, id, [])
      if empty(to)
        ops->add({op: 'delete', src: src, dst: ''})
        continue
      endif
      const kept = index(to, src) >= 0
      for i in range(len(to))
        if to[i] ==# src
          continue
        endif
        ops->add({op: !kept && i == 0 ? 'move' : 'copy', src: src, dst: to[i]})
      endfor
    endfor
  endfor
  # Lines of a directory that has no buffer any more: copies
  const listed = values(current)
  for [id, to] in items(occ)
    if index(listed, str2nr(id)) < 0
      const src = entries[id].path
      ops->extend(to->copy()->filter((_, d) => d !=# src)
        ->mapnew((_, d) => ({op: 'copy', src: src, dst: d})))
    endif
  endfor
  for o in ops
    if o.src != '' && o.dst != '' && Under(o.dst, o.src)
      return $'cannot {o.op} {Short(o.src)} into itself'
    endif
  endfor

  # Order them (see Ready())
  var over: dict<bool> = {}
  var todo = deepcopy(ops)
  var done: list<dict<any>> = []
  while !empty(todo)
    var found = -1
    for i in range(len(todo))
      if Ready(todo, i, over)
        found = i
        break
      endif
    endfor
    if found < 0
      var o = todo[0]
      return $'cannot {o.op} {Short(o.src != "" ? o.src : o.dst)}'
        .. (o.dst != '' && o.src != '' ? $' to {Short(o.dst)}' : '')
        .. (o.dst != '' && Exists(o.dst, over) ? ': it exists' : '')
    endif
    var o = remove(todo, found)
    if o.src != '' && o.op != 'copy'
      over[o.src] = false
    endif
    if o.dst != ''
      over[o.dst] = true
    endif
    done->add(o)
  endwhile
  return done
enddef

# ---------------------------------------------------------------------------
# Doing them
# ---------------------------------------------------------------------------
# Copy link src as a link to the same file. A relative target counts from
# the directory of the link, so in another directory it becomes absolute;
# except in a copied directory (from top): a link to something in it leads to
# the copy of that.
def CopyLink(src: string, dst: string, top: string)
  var target = system($'readlink {shellescape(src)}')->substitute('\n$', '', '')
  const dir = resolve(fnamemodify(src, ':h'))
  if target != '' && target !~ '^/' && dir !=# resolve(fnamemodify(dst, ':h'))
    const path = simplify(dir .. '/' .. target)
    const root = resolve(fnamemodify(top, ':h')) .. '/' .. fnamemodify(top, ':t')
    if src ==# top || (path !=# root && !Under(path, root))
      target = path
    endif
  endif
  if target == ''
    throw $'cannot read link {Short(src)}'
  endif
  const out = system($'ln -s {shellescape(target)} {shellescape(dst)}')
  if v:shell_error != 0
    throw $'cannot copy {Short(src)}: {trim(out)}'
  endif
enddef

def CopyTree(src: string, dst: string, top = src)
  if has('unix') && getftype(src) == 'link'
    # A link stays a link: it may point to a directory above it. Vim has no
    # function to make one.
    CopyLink(src, dst, top)
  elseif isdirectory(src)
    mkdir(dst, 'p')
    for name in readdir(src)
      CopyTree(src .. '/' .. name, dst .. '/' .. name, top)
    endfor
  else
    if writefile(readblob(src), dst) != 0
      throw $'cannot write {Short(dst)}'
    endif
    setfperm(dst, getfperm(src))
  endif
enddef

def MakeParent(path: string)
  const p = fnamemodify(path, ':h')
  if !isdirectory(p)
    mkdir(p, 'p')
  endif
enddef

def Remove(path: string)
  # A link is removed, not what it points to
  if delete(path, getftype(path) == 'dir' ? 'rf' : '') != 0
    throw $'cannot delete {Short(path)}'
  endif
enddef

def Run(o: dict<any>)
  if o.op == 'create'
    if o.dir
      mkdir(o.dst, 'p')
    else
      MakeParent(o.dst)
      if writefile([], o.dst) != 0
        throw $'cannot create {Short(o.dst)}'
      endif
    endif
  elseif o.op == 'copy'
    MakeParent(o.dst)
    CopyTree(o.src, o.dst)
  elseif o.op == 'move'
    MakeParent(o.dst)
    if rename(o.src, o.dst) != 0
      # e.g. a directory on another file system
      CopyTree(o.src, o.dst)
      Remove(o.src)
    endif
  else
    Remove(o.src)
  endif
enddef

def Describe(o: dict<any>): string
  const label = printf('%-7s', toupper(o.op))
  if o.op == 'create'
    return label .. Short(o.dst) .. (o.dir ? '/' : '')
  elseif o.op == 'delete'
    return label .. Short(o.src)
  endif
  return $'{label}{Short(o.src)} → {Short(o.dst)}'
enddef

# Read every directory buffer again from disk. A directory that is gone is
# replaced by its nearest parent in the windows that show it.
def Refresh()
  # next_id goes on: an id yanked before now must not become another entry's
  entries = {}
  for buf in Buffers()
    var dir = DirOf(buf)
    if isdirectory(dir)
      # Keep the cursor on the same name in every window showing it
      var keep: dict<string> = {}
      for win in win_findbuf(buf)
        keep[win] = trim(Parse(getbufline(buf, line('.', win))->get(0, '')).name)
      endfor
      Fill(buf)
      for [win, name] in items(keep)
        const n = FindLine(buf, name)
        PlaceCursor(str2nr(win), n > 0 ? n : min([line('.', str2nr(win)), max([1, line('$', str2nr(win))])]))
      endfor
      continue
    endif
    while !isdirectory(dir) && dir != '/'
      dir = DirKey(fnamemodify(dir, ':h:h'))
    endwhile
    for win in win_findbuf(buf)
      win_execute(win, $'keepalt edit {fnameescape(BufName(dir))}')
    endfor
    execute 'silent! bwipeout!' buf
  endfor
enddef

def Apply(ops: list<dict<any>>)
  var n = 0
  try
    for o in ops
      Run(o)
      n += 1
    endfor
  catch
    Refresh()
    Msg($'stopped after {n} of {len(ops)}: '
      .. substitute(v:exception, '^Vim\%((\a\+)\)\=:', '', ''), 'ErrorMsg')
    return
  endtry
  Refresh()
  echomsg $'micro.files: {n} change{n == 1 ? "" : "s"} applied'
enddef

# BufWriteCmd (:w): list what will happen and ask
def OnWrite()
  const plan = Plan()
  if type(plan) == v:t_string
    Msg(plan, 'ErrorMsg')
    return
  endif
  var ops: list<dict<any>> = plan
  if empty(ops)
    # Only the order of the lines or blank lines changed
    Refresh()
    echomsg 'micro.files: no changes'
    return
  endif
  if !get(config, 'confirm', true)
    Apply(ops)
    return
  endif
  const id = popup_create(ops->mapnew((_, o) => ' ' .. Describe(o) .. ' '), {
    title: ' Apply these changes? [y/N] ',
    zindex: 300,
    border: [],
    borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
    borderhighlight: ['FloatBorder'],
    highlight: 'NormalFloat',
    maxheight: &lines - 4, maxwidth: &columns - 4,
    mapping: false,
    filter: (popup, key) => {
      popup_close(popup)
      if key ==? 'y' || key == "\<CR>"
        Apply(ops)
      endif
      return true
    },
  })
  setwinvar(id, 'micro_files', 'confirm')
enddef

# ---------------------------------------------------------------------------
# Keys
# ---------------------------------------------------------------------------
def SidebarWin(): number
  for win in gettabinfo(tabpagenr())[0].windows
    if getwinvar(win, 'microfiles_sidebar', false)
      return win
    endif
  endfor
  return 0
enddef

# A window to open a file in, from the sidebar: the previous window, or
# another one, or a new one to the right
def TargetWin(): number
  const prev = win_getid(winnr('#'))
  if prev > 0 && prev != win_getid() && !getwinvar(prev, 'microfiles_sidebar', false)
    return prev
  endif
  for win in gettabinfo(tabpagenr())[0].windows
    if !getwinvar(win, 'microfiles_sidebar', false) && getwinvar(win, '&buftype') == ''
      return win
    endif
  endfor
  const side = win_getid()
  rightbelow vnew
  const win = win_getid()
  win_gotoid(side)
  execute 'vertical resize' get(config, 'width', 30)
  return win
enddef

# Open the entry under the cursor; plus: close the sidebar after opening a file
def Open(cmd: string, plus = false)
  const line = Parse(getline('.'))
  if trim(line.name) == ''
    return
  endif
  if line.id == 0 || !has_key(entries, line.id)
    Msg('a new entry: :w first')
    return
  endif
  const e = entries[line.id]
  if e.dir
    if cmd == 'edit'
      Edit(e.path .. '/')
    else
      execute cmd fnameescape(BufName(e.path .. '/'))
    endif
    return
  endif
  if get(w:, 'microfiles_sidebar', false)
    const side = win_getid()
    win_gotoid(TargetWin())
    if plus
      win_execute(side, 'close')
    endif
  endif
  # :edit hides a modified buffer instead of giving E37, as with 'hidden'
  execute (cmd == 'edit' ? 'hide ' : '') .. cmd fnameescape(Short(e.path))
enddef

def Parent()
  if !IsFilesBuf(bufnr())
    # From a file: its directory, with the file under the cursor
    const file = expand('%:p')
    Edit(DirKey(file == '' ? getcwd() : fnamemodify(file, ':h')), fnamemodify(file, ':t'))
    return
  endif
  const dir = DirOf(bufnr())
  const parent = DirKey(fnamemodify(dir, ':h:h'))
  if parent !=# dir
    Edit(parent, fnamemodify(dir, ':h:t'))
  endif
enddef

def ToggleHidden()
  if indexof(Buffers(), (_, b) => getbufvar(b, '&modified')) >= 0
    Msg('write or undo the changes first (:w, :e!)')
    return
  endif
  hidden = !hidden
  Refresh()
enddef

const help = {
  go_in: 'open', go_in_plus: 'open and close the sidebar',
  go_out: 'parent directory', go_out_plus: 'parent directory',
  vsplit: 'open in a vertical split', tab: 'open in a new tab',
  toggle_hidden: 'show or hide dotfiles', show_help: 'show these keys',
  close: 'close the sidebar',
}

def Help()
  var lines: list<string> = []
  const keys = Mappings()
  for name in ['go_in', 'go_in_plus', 'go_out', 'go_out_plus', 'vsplit', 'tab',
      'toggle_hidden', 'show_help', 'close']
    if get(keys, name, '') != ''
      lines->add(printf('%-6s %s', keys[name], help[name]))
    endif
  endfor
  lines += [
    'Edit the lines to rename, add (name/ is a directory), delete, copy',
    '(yank and put) or move (delete and put). :w applies, :e! drops.',
  ]
  echo join(lines, "\n")
enddef

def CloseSidebar()
  if get(w:, 'microfiles_sidebar', false)
    close
  endif
enddef

# ---------------------------------------------------------------------------
# Sidebar and command
# ---------------------------------------------------------------------------
# :Files [dir]: open, close or point the sidebar
def Sidebar(arg = '')
  var dir = arg
  var select = ''
  const side = SidebarWin()
  if side > 0 && dir == ''
    win_execute(side, 'close')
    return
  endif
  if dir == ''
    const file = expand('%:p')
    if file != '' && filereadable(file)
      dir = fnamemodify(file, ':h')
      select = fnamemodify(file, ':t')
    else
      dir = getcwd()
    endif
  endif
  dir = DirKey(isdirectory(dir) ? dir : expand(dir))
  if !isdirectory(dir)
    Msg($'not a directory: {dir}', 'ErrorMsg')
    return
  endif
  if side > 0
    win_gotoid(side)
  else
    topleft vnew
    execute 'vertical resize' get(config, 'width', 30)
    w:microfiles_sidebar = true
    setlocal bufhidden=wipe
  endif
  Edit(dir, select)
  OnWinEnter()
enddef

# Instead of netrw: a directory buffer (vim ., :e dir) becomes a directory
# buffer of micro.files in the same window
def OnBufEnter()
  const path = expand('<afile>:p')
  if path == '' || !isdirectory(path) || &buftype != '' || IsFilesBuf(bufnr())
    return
  endif
  const dirbuf = bufnr()
  Edit(DirKey(path))
  if bufexists(dirbuf) && bufnr() != dirbuf && !getbufvar(dirbuf, '&modified')
    execute 'silent! bwipeout' dirbuf
  endif
enddef

augroup MicroFiles
  autocmd!
  autocmd BufReadCmd microfiles://* ++nested OnRead()
  autocmd BufWriteCmd microfiles://* OnWrite()
  autocmd BufWinEnter microfiles://* OnWinEnter()
  autocmd Syntax microfiles DefineSyntax()
augroup END

if get(config, 'netrw', true)
  g:loaded_netrw = 1
  g:loaded_netrwPlugin = 1
  # netrw may already be loaded (e.g. sourced before micro.vim)
  if exists('#FileExplorer')
    autocmd! FileExplorer
  endif
  augroup MicroFilesNetrw
    autocmd!
    autocmd BufEnter * ++nested OnBufEnter()
  augroup END
endif

command -nargs=? -complete=dir Files Sidebar(<q-args>)
nnoremap <Plug>(micro-files) <ScriptCmd>Sidebar()<CR>
nnoremap <Plug>(micro-files-parent) <ScriptCmd>Parent()<CR>
# The keys of the directory buffers (see Mappings())
nnoremap <Plug>(micro-files-go-in) <ScriptCmd>Open('edit')<CR>
nnoremap <Plug>(micro-files-go-in-plus) <ScriptCmd>Open('edit', true)<CR>
nnoremap <Plug>(micro-files-go-out) <ScriptCmd>Parent()<CR>
nnoremap <Plug>(micro-files-go-out-plus) <ScriptCmd>Parent()<CR>
nnoremap <Plug>(micro-files-vsplit) <ScriptCmd>Open('vsplit')<CR>
nnoremap <Plug>(micro-files-tab) <ScriptCmd>Open('tabedit')<CR>
nnoremap <Plug>(micro-files-toggle-hidden) <ScriptCmd>ToggleHidden()<CR>
nnoremap <Plug>(micro-files-show-help) <ScriptCmd>Help()<CR>
nnoremap <Plug>(micro-files-close) <ScriptCmd>CloseSidebar()<CR>
