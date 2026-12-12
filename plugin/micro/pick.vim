vim9script noclear
# micro.vim/plugin/micro/pick.vim
# micro.pick: fuzzy picker in a popup with a preview (modelled after mini.pick)
#
#   :Pick files      files under the current directory, listed in the background
#                    (rg --files if available, otherwise find)
#   :Pick buffers    listed buffers, most recently used first
#   :Pick grep       live grep: the query is the search pattern, results update
#                    as you type (rg if available, otherwise grep)
#
# Keys inside the picker:
#   typing             filter the list (fuzzy) / change the grep pattern
#   <BS> <C-h>         delete a character        <C-w>  delete a word
#   <C-u>              clear the query
#   <C-n> <C-j> <Down> next item                 <C-p> <C-k> <Up>  previous item
#   <CR>               open                      <C-x>  open in a split
#   <C-v>              open in a vertical split  <C-t>  open in a new tab
#   <C-q>              send the grep results to the quickfix list
#   <Tab>              show or hide the preview
#   <Esc> <C-c>        close
#
# Mappings (none by default), e.g. in your keymaps file:
#   nmap <leader>ff <Plug>(micro-pick-files)
#   nmap <leader>fb <Plug>(micro-pick-buffers)
#   nmap <leader>fw <Plug>(micro-pick-grep)
#
# Enable with g:micro.pick = {...}. Options:
#   height: 0.7         a fraction of the screen height (Float), or a number
#                       of result lines (Number, e.g. 15)
#   width: 0.8          width of results + preview as a fraction of the screen
#   preview: true       open with the preview shown (toggle it with <Tab>);
#                       never shown when the picker is narrower than 80 columns
#   preview_width: 0.55 preview share of the width
#   limit: 500          maximum number of matches to keep
#   ignore: '...'       regex of paths to leave out of the results ('' for none)
#   interval: 50        ms between screen updates while results are loading
#   grep_delay: 150     ms to wait after the last key before running grep
#
# Highlight groups:
#   MicroPickMatch (default: Special)    matched characters
#   MicroPickPath  (default: Directory)  file:line part of grep results
#   MicroPickPreviewLine (default: Visual) grep line in the preview

if exists('g:loaded_micro_pick') || !has_key(get(g:, 'micro', {}), 'pick')
  finish
endif
g:loaded_micro_pick = 1

# Options for this module: the dict at g:micro.pick
const config: dict<any> = g:micro.pick

# Highlights are re-linked after :colorscheme clears them
def DefineHighlights()
  highlight default link MicroPickMatch Special
  highlight default link MicroPickPath Directory
  highlight default link MicroPickPreviewLine Visual
enddef
DefineHighlights()
augroup MicroPickHighlight
  autocmd!
  autocmd ColorScheme * DefineHighlights()
augroup END

for name in ['MicroPickMatch', 'MicroPickPath']
  if empty(prop_type_get(name))
    prop_type_add(name, {highlight: name})
  endif
endfor

const default_ignore = '\v(^|/)(node_modules|\.git|\.cache|dist|build)(/|$)|\.(tmp|log)$'

# State of the open picker (only one at a time)
var state: dict<any> = {}
# Bumped for every background job; callbacks from an older job compare against it
var generation = 0

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
# Number of result lines
def Height(): number
  const opt = get(config, 'height', 0.7)
  const h = type(opt) == v:t_float ? float2nr(&lines * opt) : opt
  return max([3, min([h, &lines - 6])])
enddef

# Total outer width of the picker (results + preview, borders included)
def Width(): number
  return max([30, min([&columns - 2, float2nr(&columns * get(config, 'width', 0.8))])])
enddef

# Screen position and inner widths of the two popups
def Layout(show_preview: bool): dict<any>
  const total = Width()
  const h = Height()
  const preview = show_preview && total >= 80
  # Each popup's border takes 2 columns of its outer width
  const pw = preview ? float2nr(total * get(config, 'preview_width', 0.55)) : 0
  return {
    line: max([1, (&lines - h - 2) / 2 + 1]),
    col: max([1, (&columns - total) / 2 + 1]),
    results: total - pw - 2,
    preview: preview ? pw - 2 : 0,
  }
enddef

def Limit(): number
  return get(config, 'limit', 500)
enddef

def Ignored(path: string): bool
  return state.ignore != '' && path =~# state.ignore
enddef

# Recompute matches for the current query.
# keep: while items stream in, keep the same item selected, but only if the
# user moved the selection; otherwise it stays on the first item
def Filter(keep: bool = false)
  const selected = keep && state.moved && !empty(state.matches) ? state.matches[state.sel].text : ''
  if state.live || state.query == ''
    # Live sources are already filtered by the command itself
    state.matches = state.items[: Limit() - 1]
    state.positions = repeat([[]], len(state.matches))
  else
    const res = matchfuzzypos(state.items, state.query, {key: 'text', limit: Limit()})
    state.matches = res[0]
    state.positions = res[1]
  endif

  state.sel = 0
  state.offset = 0
  if selected != ''
    const i = indexof(state.matches, (_, m) => m.text == selected)
    if i >= 0
      state.sel = i
    endif
  endif
enddef

def EmptyMessage(): string
  if state.loading || has_key(state, 'debounce')
    return state.live ? ' (searching…)' : ' (loading…)'
  elseif state.live && state.query == ''
    return ' (type a pattern to search)'
  endif
  return ' (no matches)'
enddef

# Draw the visible slice of matches, the prompt and the selection
def Render()
  const h = Height()
  # Keep the selection inside the visible window
  if state.sel < state.offset
    state.offset = state.sel
  elseif state.sel >= state.offset + h
    state.offset = state.sel - h + 1
  endif

  var lines: list<dict<any>> = []
  for i in range(state.offset, min([state.offset + h, len(state.matches)]) - 1)
    const item = state.matches[i]
    const text = item.text
    var props: list<dict<any>> = []
    # +2 below: one for 1-based columns, one for the leading space
    for charpos in state.positions[i]
      const b = byteidx(text, charpos)
      props->add({col: b + 2, length: byteidx(text, charpos + 1) - b, type: 'MicroPickMatch'})
    endfor
    if has_key(item, 'prefix')
      props->add({col: 2, length: item.prefix, type: 'MicroPickPath'})
    endif
    lines->add({text: ' ' .. text, props: props})
  endfor
  if empty(lines)
    lines = [{text: EmptyMessage(), props: []}]
  endif
  popup_settext(state.id, lines)

  var count = $'{len(state.matches)}'
  if state.truncated
    count ..= '+'
  elseif !state.live
    count ..= $'/{len(state.items)}'
  endif
  if state.loading
    count ..= '…'
  endif
  popup_setoptions(state.id, {title: $' {state.title} ({count}) > {state.query}▏'})
  # Move the popup cursor with an Ex range: keys from :normal would go
  # through KeyFilter and end up in the query
  win_execute(state.id, $':{state.sel - state.offset + 1}')
  UpdatePreview()
enddef

# ---------------------------------------------------------------------------
# Preview
# ---------------------------------------------------------------------------

# Detect the filetype of path inside the preview buffer, which already holds
# its first lines. FileType is ignored so no ftplugin or indent script runs
# in the popup; only the syntax is loaded afterwards.
def DetectFiletype(path: string): string
  const save = &eventignore
  &eventignore = 'FileType'
  try
    win_execute(state.pid, 'setlocal filetype=')
    win_execute(state.pid, $'silent! doautocmd filetypedetect BufRead {fnameescape(path)}')
  finally
    &eventignore = save
  endtry
  return getbufvar(winbufnr(state.pid), '&filetype')
enddef

def SetPreview(title: string, lines: list<string>, ft: string, lnum: number)
  const pid = state.pid
  popup_settext(pid, lines)
  clearmatches(pid)
  const h = Height()
  popup_setoptions(pid, {
    title: title == '' ? '' : $' {title} ',
    firstline: lnum > 0 ? max([1, lnum - h / 2]) : 1,
  })
  win_execute(pid, $'setlocal syntax={ft == '' ? 'OFF' : ft}')
  if lnum > 0
    matchaddpos('MicroPickPreviewLine', [lnum], 10, -1, {window: pid})
  endif
enddef

def UpdatePreview()
  if !has_key(state, 'pid')
    return
  endif
  if empty(state.matches)
    if state.previewed != ''
      state.previewed = ''
      SetPreview('', [], '', 0)
    endif
    return
  endif

  const item = state.matches[state.sel]
  const path = get(item, 'file', item.text)
  const lnum = get(item, 'lnum', 0)
  const key = $'{path}:{lnum}'
  if key == state.previewed
    return
  endif
  state.previewed = key

  # Enough lines to show lnum in the middle of the preview
  const last = lnum + Height()
  const bnr = get(item, 'bufnr', 0)
  if bnr > 0 && bufloaded(bnr)
    # A loaded buffer may have unsaved changes: show those
    SetPreview(path, getbufline(bnr, 1, last), getbufvar(bnr, '&filetype'), lnum)
  elseif !filereadable(path)
    SetPreview(path, [' (cannot read file)'], '', 0)
  else
    const lines = readfile(path, '', last)
    # readfile() turns NUL bytes into newlines
    if indexof(lines, (_, l) => stridx(l, "\n") >= 0) >= 0
      SetPreview(path, [' (binary file)'], '', 0)
    else
      # Content-based detection (shebang, modeline...) needs the text in place first
      popup_settext(state.pid, lines)
      SetPreview(path, lines, DetectFiletype(path), lnum)
    endif
  endif
enddef

# Stop the background job and the update timer, if any
def StopLoading()
  if empty(state)
    return
  endif
  if has_key(state, 'job') && job_status(state.job) == 'run'
    job_stop(state.job)
  endif
  for t in ['timer', 'debounce']
    if has_key(state, t)
      timer_stop(state[t])
      remove(state, t)
    endif
  endfor
  state.loading = false
enddef

def Close()
  if !empty(state)
    popup_close(state.id)
  endif
enddef

def Choose(cmd: string)
  if empty(state.matches)
    return
  endif
  const item = state.matches[state.sel]
  const Callback = state.callback
  Close()
  Callback(item, cmd)
enddef

# Put every current match that has a position into the quickfix list
def ToQuickfix()
  const entries = state.matches
    ->copy()
    ->filter((_, m) => has_key(m, 'lnum'))
    ->mapnew((_, m) => ({filename: m.file, lnum: m.lnum, col: m.col, text: m.line}))
  if empty(entries)
    return
  endif
  const title = $'{state.title}: {state.query}'
  Close()
  setqflist([], ' ', {title: title, items: entries})
  copen
enddef

# The query changed: refilter now, or for live sources rerun the command soon
def QueryChanged()
  state.moved = false
  if !state.live
    Filter()
    Render()
    return
  endif
  if has_key(state, 'debounce')
    timer_stop(state.debounce)
  endif
  state.debounce = timer_start(get(config, 'grep_delay', 150), (_) => Restart())
  # Show the new query right away; results follow when the command runs
  Render()
enddef

# Key handler for the popup; returns true so no key leaks into the buffer
def KeyFilter(id: number, key: string): bool
  const n = len(state.matches)
  if key == "\<Esc>" || key == "\<C-c>"
    Close()
  elseif key == "\<CR>"
    Choose('edit')
  elseif key == "\<C-x>"
    Choose('split')
  elseif key == "\<C-v>"
    Choose('vsplit')
  elseif key == "\<C-t>"
    Choose('tabedit')
  elseif key == "\<C-q>"
    ToQuickfix()
  elseif key == "\<Tab>"
    TogglePreview()
  elseif index(["\<C-n>", "\<C-j>", "\<Down>"], key) >= 0
    state.sel = n == 0 ? 0 : (state.sel + 1) % n
    state.moved = true
    Render()
  elseif index(["\<C-p>", "\<C-k>", "\<Up>"], key) >= 0
    state.sel = n == 0 ? 0 : (state.sel - 1 + n) % n
    state.moved = true
    Render()
  elseif key == "\<BS>" || key == "\<C-h>"
    state.query = strcharpart(state.query, 0, strcharlen(state.query) - 1)
    QueryChanged()
  elseif key == "\<C-w>"
    state.query = substitute(state.query, '\S*\s*$', '', '')
    QueryChanged()
  elseif key == "\<C-u>"
    state.query = ''
    QueryChanged()
  elseif strpart(key, 0, 1) != "\x80" && char2nr(key) >= 32
    # Printable text (special keys start with byte 0x80)
    state.query ..= key
    QueryChanged()
  endif
  return true
enddef

# ---------------------------------------------------------------------------
# Background loading
# ---------------------------------------------------------------------------
def Stale(gen: number): bool
  return empty(state) || state.gen != gen
enddef

def OnLine(gen: number, line: string)
  if Stale(gen) || line == '' || state.truncated
    return
  endif
  const item = state.parse(line)
  if empty(item)
    return
  endif
  state.pending->add(item)
  # Live results are not filtered afterwards, so stop once there are enough
  if state.live && len(state.items) + len(state.pending) >= Limit()
    state.truncated = true
    job_stop(state.job)
  endif
enddef

# Move collected lines into the list and redraw; runs on a timer
def Flush()
  if empty(state) || empty(state.pending)
    return
  endif
  state.items->extend(state.pending)
  state.pending = []
  Filter(true)
  Render()
enddef

def OnDone(gen: number)
  if Stale(gen)
    return
  endif
  StopLoading()
  state.items->extend(state.pending)
  state.pending = []
  if state.sort
    # Output arrives in whatever order the command produces; sort once at the end
    state.items = state.items->mapnew((_, v) => v.text)->sort()->mapnew((_, t) => ({text: t}))
  endif
  Filter(true)
  Render()
enddef

def Load(cmd: list<string>)
  generation += 1
  state.gen = generation
  const gen = state.gen
  state.loading = true
  state.timer = timer_start(get(config, 'interval', 50), (_) => Flush(), {repeat: -1})
  state.job = job_start(cmd, {
    in_io: 'null',
    err_io: 'null',
    out_mode: 'nl',
    out_cb: (_, line) => OnLine(gen, line),
    close_cb: (_) => OnDone(gen),
  })
  if job_status(state.job) != 'run'
    StopLoading()
  endif
enddef

# Rerun a live source with the current query
def Restart()
  if empty(state)
    return
  endif
  if has_key(state, 'debounce')
    remove(state, 'debounce')
  endif
  StopLoading()
  state.items = []
  state.pending = []
  state.truncated = false
  if state.query != ''
    Load(state.command(state.query))
  endif
  Filter()
  Render()
enddef

# Options shared by the results and the preview popup
def PopupOptions(lay: dict<any>): dict<any>
  const h = Height()
  return {
    line: lay.line, pos: 'topleft', minheight: h, maxheight: h,
    border: [],
    borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
    borderhighlight: ['FloatBorder'],
    highlight: 'NormalFloat',
    scrollbar: false,
    # One item per line: long lines are cut at the edge instead of wrapping
    wrap: false,
  }
enddef

def OpenPreview(lay: dict<any>)
  state.pid = popup_create('', extend({
    col: lay.col + lay.results + 2,
    minwidth: lay.preview, maxwidth: lay.preview,
  }, PopupOptions(lay)))
  setwinvar(state.pid, '&number', 1)
  state.previewed = ''
enddef

def ClosePreview()
  if has_key(state, 'pid')
    popup_close(state.pid)
    remove(state, 'pid')
  endif
enddef

# <Tab>: show or hide the preview; the results popup takes the freed width
def TogglePreview()
  state.show_preview = !state.show_preview
  const lay = Layout(state.show_preview)
  ClosePreview()
  if lay.preview > 0
    OpenPreview(lay)
  elseif state.show_preview
    state.show_preview = false   # too narrow for a preview
  endif
  popup_move(state.id, {col: lay.col, minwidth: lay.results, maxwidth: lay.results})
  Render()
enddef

# ---------------------------------------------------------------------------
# Picker
#   title:    shown in the border
#   items:    list of dicts, each with a 'text' key (other keys are kept)
#   Callback: called as Callback(item, cmd), cmd is edit/split/vsplit/tabedit
#   opts:     command: list<string>   stream the output lines in as items
#                    or func(string): list<string>   live: build the command
#                                                    from the query
#             parse:   func(string): dict  turn an output line into an item
#                                          ({} to skip it)
#             sort:    bool  sort the items once the command is done
# ---------------------------------------------------------------------------
def Start(title: string, items: list<dict<any>>, Callback: func(dict<any>, string), opts: dict<any> = {})
  Close()
  const live = type(get(opts, 'command', [])) == v:t_func
  state = {
    title: title, items: copy(items), callback: Callback,
    query: '', matches: [], positions: [], sel: 0, offset: 0, moved: false,
    pending: [], loading: false, truncated: false, gen: 0,
    live: live, command: get(opts, 'command', []),
    parse: get(opts, 'parse', (line) => ({text: line})),
    sort: get(opts, 'sort', false),
    ignore: get(config, 'ignore', default_ignore),
    previewed: '',
    show_preview: get(config, 'preview', true),
  }
  const lay = Layout(state.show_preview)
  if lay.preview > 0
    # Opened first so the results popup (which takes the keys) is on top
    OpenPreview(lay)
  endif
  state.id = popup_create('', extend({
    col: lay.col, minwidth: lay.results, maxwidth: lay.results,
    cursorline: true,
    mapping: false,
    filter: KeyFilter,
    callback: (_, _) => {
      StopLoading()
      ClosePreview()
      state = {}
    },
  }, PopupOptions(lay)))
  if !live && !empty(state.command)
    Load(state.command)
  endif
  Filter()
  Render()
enddef

# ---------------------------------------------------------------------------
# Sources
# ---------------------------------------------------------------------------

# --- files ---
def FilesCommand(): list<string>
  if executable('rg')
    # rg also skips whatever .gitignore lists
    return ['rg', '--files', '--hidden', '--glob=!.git']
  endif
  return ['find', '.', '-type', 'f', '-not', '-path', '*/.git/*']
enddef

def ParseFile(line: string): dict<any>
  const path = substitute(line, '^\./', '', '')
  return Ignored(path) ? {} : {text: path}
enddef

def OpenFile(item: dict<any>, cmd: string)
  execute cmd fnameescape(item.text)
enddef

def PickFiles()
  Start('Files', [], OpenFile, {command: FilesCommand(), parse: ParseFile, sort: true})
enddef

# --- buffers ---
def Buffers(): list<dict<any>>
  return getbufinfo({buflisted: 1})
    ->filter((_, b) => b.bufnr != bufnr() && b.name != '')
    ->sort((a, b) => b.lastused - a.lastused)
    ->mapnew((_, b) => ({text: fnamemodify(b.name, ':~:.'), bufnr: b.bufnr, file: b.name}))
enddef

def OpenBuffer(item: dict<any>, cmd: string)
  const map = {edit: 'buffer', split: 'sbuffer', vsplit: 'vertical sbuffer', tabedit: 'tab sbuffer'}
  execute map[cmd] item.bufnr
enddef

def PickBuffers()
  const bufs = Buffers()
  if empty(bufs)
    echohl WarningMsg | echomsg 'No other buffers' | echohl None
    return
  endif
  Start('Buffers', bufs, OpenBuffer)
enddef

# --- grep ---
def GrepCommand(pattern: string): list<string>
  if executable('rg')
    return ['rg', '--line-number', '--column', '--no-heading', '--color=never',
      '--smart-case', '--hidden', '--glob=!.git', '--sort=path', '--', pattern]
  endif
  return ['grep', '-rnI', '--exclude-dir=.git', '-e', pattern, '.']
enddef

# rg gives file:line:col:text, grep gives file:line:text
def ParseGrep(line: string): dict<any>
  const m = matchlist(line, '^\(.\{-}\):\(\d\+\):\%(\(\d\+\):\)\=\(.*\)$')
  if empty(m)
    return {}
  endif
  const file = substitute(m[1], '^\./', '', '')
  if Ignored(file)
    return {}
  endif
  const prefix = $'{file}:{m[2]}:'
  # One line per result: drop surrounding blanks, squeeze tabs and runs of spaces
  const content = m[4]->trim()->substitute('\s\+', ' ', 'g')
  return {
    text: $'{prefix} {content}', prefix: len(prefix),
    file: file, lnum: str2nr(m[2]), col: m[3] == '' ? 1 : str2nr(m[3]), line: m[4],
  }
enddef

def OpenGrep(item: dict<any>, cmd: string)
  execute cmd fnameescape(item.file)
  cursor(item.lnum, item.col)
  normal! zvzz
enddef

def PickGrep()
  Start('Grep', [], OpenGrep, {command: GrepCommand, parse: ParseGrep})
enddef

# ---------------------------------------------------------------------------
# Command and mappings
# ---------------------------------------------------------------------------
def PickCommand(source: string)
  if source ==# 'files' || source == ''
    PickFiles()
  elseif source ==# 'buffers'
    PickBuffers()
  elseif source ==# 'grep'
    PickGrep()
  else
    echohl ErrorMsg | echomsg $'Unknown source: {source}' | echohl None
  endif
enddef

def PickComplete(arglead: string, cmdline: string, cursorpos: number): list<string>
  return ['files', 'buffers', 'grep']->filter((_, s) => s =~# '^' .. arglead)
enddef

command -nargs=? -complete=customlist,s:PickComplete Pick PickCommand(<q-args>)
nnoremap <Plug>(micro-pick-files) <ScriptCmd>PickFiles()<CR>
nnoremap <Plug>(micro-pick-buffers) <ScriptCmd>PickBuffers()<CR>
nnoremap <Plug>(micro-pick-grep) <ScriptCmd>PickGrep()<CR>
