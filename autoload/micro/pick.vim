vim9script noclear
# micro.vim/autoload/micro/pick.vim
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
#   limit: 500          number of best matches kept (and grep results)
#   ignore: '...'       regex of paths to leave out, checked by Vim ('' for
#                       none). Unset: node_modules .git .cache dist build
#                       *.tmp *.log are left out by rg/find/grep themselves
#   interval: 50        ms between screen updates while results come in
#   grep_delay: 150     ms to wait after the last key before running grep
#   budget: 8           ms of matching work between two looks at the keyboard
#
# Highlight groups:
#   MicroPickMatch (default: Special)    matched characters
#   MicroPickPath  (default: Directory)  file:line part of grep results
#   MicroPickPreviewLine (default: Visual) grep line in the preview
#   MicroPickLineNr (default: LineNr)    line numbers of a scrolled preview
#
# How it stays fast on large projects:
#   - Matching runs in slices of a few ms on a timer, so a key is never stuck
#     behind a whole pass over the list; the result is the best `limit`
#     matches of the whole list (matchfuzzy()'s own limit stops at the first
#     ones it finds instead).
#   - A longer query only searches what the shorter one matched, and the
#     last 32 queries keep their matches (<BS> is instant).
#   - Command output is read in blocks, and the default ignore list is given
#     to the command, so Vim does no work per line while files load.
#   - Only the visible lines get their match positions; the preview waits
#     for a pause in the keys and reuses filetype and syntax where it can.

# Options for this module: the dict at g:micro.pick
const config: dict<any> = get(get(g:, 'micro', {}), 'pick', {})

# Highlights are re-linked after :colorscheme clears them
def DefineHighlights()
  highlight default link MicroPickMatch Special
  highlight default link MicroPickPath Directory
  highlight default link MicroPickPreviewLine Visual
  highlight default link MicroPickLineNr LineNr
enddef
DefineHighlights()
augroup MicroPickHighlight
  autocmd!
  autocmd ColorScheme * DefineHighlights()
augroup END

for name in ['MicroPickMatch', 'MicroPickPath', 'MicroPickLineNr']
  if empty(prop_type_get(name))
    prop_type_add(name, {highlight: name})
  endif
endfor

# Left out unless g:micro.pick.ignore is set; given to the commands as globs
const ignore_dirs = ['.git', 'node_modules', '.cache', 'dist', 'build']
const ignore_exts = ['tmp', 'log']

# Remembered queries per picker (their matches are kept)
const max_cache = 32
# Most items one matchfuzzy() call gets
const max_chunk = 16384
# find output is sorted at the end only up to this many files (~30 ms)
const sort_max = 50000
# Preview: files bigger than this are read only up to preview_bytes
const preview_max = 1024 * 1024
const preview_bytes = 64 * 1024
# Preview lines are cut to this many bytes (the popup does not wrap)
const preview_line_max = 1000
# A grep match deeper than this is previewed from a window of lines around it
const preview_window_after = 2000

# State of the open picker (only one at a time)
var state: dict<any> = {}
# The big things of the open picker live in typed variables, not in `state`:
# a value of unknown type (like a member of `state`) is walked whole to
# check its type when a builtin gets it, which costs milliseconds here.
#   itemlist     everything to pick from
#   curjob       the matching job of the current query (see SetJob())
#   jobcache     query -> its job, cache_order oldest first
var itemlist: list<string> = []
var curjob: dict<any> = {}
var jobcache: dict<dict<any>> = {}
var cache_order: list<string> = []
#   outq         command output not yet turned into items
var outq: list<string> = []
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
  return max([1, get(config, 'limit', 500)])
enddef

def Interval(): number
  return get(config, 'interval', 50)
enddef

def Ms(start: list<any>): float
  return reltimefloat(reltime(start)) * 1000
enddef

# The user's ignore regex, or '' when unset (then the commands skip the defaults)
def CustomIgnore(): string
  return get(config, 'ignore', '')
enddef

def UseDefaultIgnore(): bool
  return !has_key(config, 'ignore')
enddef

# Drop the lines that match the user's ignore regex
def DropIgnored(lines: list<string>): list<string>
  const pat = state.ignore
  if pat == '' || empty(lines)
    return lines
  endif
  if exists('*matchstrlist')
    # One call in C; usually only a few lines match. Called by name: a
    # :def function naming a builtin that this Vim lacks (before 9.1.0009)
    # does not compile at all, whatever exists() says.
    const hits = call('matchstrlist', [lines, pat])
    var last = -1
    for i in range(len(hits) - 1, 0, -1)
      # A line that matches more than once has more than one hit
      if hits[i].idx != last
        last = hits[i].idx
        remove(lines, last)
      endif
    endfor
    return lines
  endif
  return filter(lines, (_, v) => v !~# pat)
enddef

# The empty query (or only blanks) shows everything
def Blank(query: string): bool
  return query =~ '^\s*$'
enddef

# ---------------------------------------------------------------------------
# Matching
#
# A matching job finds the matches of one query in slices. It reads "parts":
# [list, position, end] (end -1: up to the current end of the list, which is
# how items still loading are covered). It keeps:
#   cand    every match found so far (unsorted between slices)
#   top     the best matches, at most Limit(), best first; scores alongside
# A job for a longer query starts from a shorter query's job: its matches so
# far plus what that job had not read yet. Every match of "abc" is a match of
# "ab", so nothing is missed.
# ---------------------------------------------------------------------------
# A note on speed: when a value whose type Vim does not know at compile time
# (a member of `state`, an argument of type `any`) is handed to a :def
# function or a builtin, it can be walked whole to find its type; with lists
# of 100000 items that is milliseconds per call. So the big lists only live
# in the typed variables at the top, and functions take and return small
# values (an index, a string), never a big list.

# Make curjob the job for query: a remembered one, one that starts from
# the longest remembered query it extends, or a new one over all items
def SetJob(query: string)
  if has_key(jobcache, query)
    curjob = jobcache[query]
    return
  endif
  var base = ''
  for q in keys(jobcache)
    if len(q) < len(query) && len(q) > len(base) && strpart(query, 0, len(q)) ==# q
      base = q
    endif
  endfor
  var parts = []
  if base == ''
    parts = [[itemlist, 0, -1]]
  else
    # Copies of the parts: the base job may go on reading its own later
    const b = jobcache[base]
    parts = [[b.cand, 0, len(b.cand)]]
    for part in b.parts
      parts->add(copy(part))
    endfor
  endif
  # chunk: items per matchfuzzy() call; starts small, see Work()
  curjob = {query: query, parts: parts, cand: [], top: [], scores: [],
    done: false, started: false, chunk: 512}
  # Remember it, forgetting the oldest beyond max_cache
  jobcache[query] = curjob
  cache_order->add(query)
  while len(cache_order) > max_cache
    const old = remove(cache_order, 0)
    if old !=# query && has_key(jobcache, old)
      remove(jobcache, old)
    endif
  endwhile
enddef

# Forget every job: the items changed in place (sorted)
def ResetJobs()
  jobcache = {}
  cache_order = []
  curjob = {}
  if !Blank(state.query) && !state.live
    SetJob(state.query)
  endif
enddef

# Can the current job read anything right now?
def HasWork(): bool
  for part in curjob.parts
    if part[1] < (part[2] < 0 ? len(part[0]) : part[2])
      return true
    endif
  endfor
  return false
enddef

# No job (empty query, grep), or its matches are complete
def JobDone(): bool
  return empty(curjob) || curjob.done
enddef

# Within each run of equal scores, put the texts in order. Ties then come
# out the same whichever way the query was typed (a longer query reads the
# shorter one's matches, which are in a different order than the items).
def SortTies(texts: list<string>, scores: list<number>)
  const n = len(scores)
  var s = 0
  while s < n
    var e = s + 1
    while e < n && scores[e] == scores[s]
      e += 1
    endwhile
    if e - s > 1
      const run = sort(texts[s : e - 1])
      for i in range(e - s)
        texts[s + i] = run[i]
      endfor
    endif
    s = e
  endwhile
enddef

# Merge a chunk's matches (best first) into the job's top list. Order: score,
# then text, so the result does not depend on the order items were read in.
def MergeTop(found: list<string>)
  const k = Limit()
  var best = found[: k - 1]
  if len(curjob.top) >= k
    # Nothing in this chunk beats the current worst: skip scoring the rest
    if matchfuzzypos([best[0]], curjob.query)[2][0] < curjob.scores[-1]
      return
    endif
  endif
  # Scores only for the few that can enter the top (cheaper than
  # matchfuzzypos() on the whole chunk). The order stays the same.
  var scores: list<number> = matchfuzzypos(best, curjob.query)[2]
  SortTies(best, scores)
  if empty(curjob.top)
    curjob.top = best
    curjob.scores = scores
    return
  endif
  var merged: list<string> = []
  var merged_sc: list<number> = []
  var old = curjob.top
  var old_sc = curjob.scores
  var i = 0
  var j = 0
  const na = len(old)
  const nb = len(best)
  while len(merged) < k && (i < na || j < nb)
    if j >= nb || (i < na && (old_sc[i] > scores[j]
        || (old_sc[i] == scores[j] && old[i] <= best[j])))
      merged->add(old[i])
      merged_sc->add(old_sc[i])
      i += 1
    else
      merged->add(best[j])
      merged_sc->add(scores[j])
      j += 1
    endif
  endwhile
  curjob.top = merged
  curjob.scores = merged_sc
enddef

# Run the current job for about `budget` ms, then give the keyboard a turn
def Work()
  if empty(state)
    return
  endif
  if has_key(state, 'wtimer')
    remove(state, 'wtimer')
  endif
  if JobDone()
    return
  endif
  const first = !curjob.started
  curjob.started = true
  const start = reltime()
  const budget = get(config, 'budget', 8)
  while !empty(curjob.parts)
    var part = curjob.parts[0]
    const stop = part[2] < 0 ? len(part[0]) : part[2]
    if part[1] >= stop
      if part[2] < 0 && state.loading
        break   # wait for more items
      endif
      remove(curjob.parts, 0)
      continue
    endif
    const n = min([curjob.chunk, stop - part[1]])
    const t = reltime()
    var found = matchfuzzy(part[0][part[1] : part[1] + n - 1], curjob.query)
    part[1] += n
    if !empty(found)
      curjob.cand->extend(found)
      MergeTop(found)
    endif
    # Size the chunks so that one takes about a third of the budget. The
    # cost per item depends on the query, so every curjob starts small and at
    # most doubles the chunk each time: one chunk can't blow the budget.
    const per_item = Ms(t) / n
    const want = per_item > 0 ? float2nr(budget / 3.0 / per_item) : max_chunk
    curjob.chunk = max([256, min([max_chunk, want, curjob.chunk * 2])])
    if Ms(start) >= budget
      break
    endif
  endwhile
  # Drop the parts read to the end (the loop may stop right after one)
  var i = len(curjob.parts) - 1
  while i >= 0
    const part = curjob.parts[i]
    if part[1] >= (part[2] < 0 ? len(part[0]) : part[2]) && !(part[2] < 0 && state.loading)
      remove(curjob.parts, i)
    endif
    i -= 1
  endwhile
  curjob.done = empty(curjob.parts)
  if first || curjob.done
    Render()
  else
    Dirty()
  endif
  if !curjob.done && HasWork()
    # A short delay lets typed keys in before the next slice
    state.wtimer = timer_start(1, (_) => Work())
  endif
enddef

# Make sure the current job is running (after a new query or new items)
def Kick()
  if !JobDone() && !has_key(state, 'wtimer')
    state.wtimer = timer_start(0, (_) => Work())
  endif
enddef

# ---------------------------------------------------------------------------
# Drawing
# ---------------------------------------------------------------------------
# What the list shows: everything (empty query, grep) or the best matches.
# Read through these, not as a list (see the note on speed above SetJob()).
def ViewLen(): number
  return state.live || empty(curjob) ? len(itemlist) : len(curjob.top)
enddef

def ViewText(i: number): string
  return state.live || empty(curjob) ? itemlist[i] : curjob.top[i]
enddef

def Busy(): bool
  return state.loading || has_key(state, 'debounce') || !JobDone()
enddef

def EmptyMessage(): string
  if Busy()
    return state.live ? ' (searching…)' : ' (loading…)'
  elseif state.live && state.query == ''
    return ' (type a pattern to search)'
  endif
  return ' (no matches)'
enddef

# Item i of the view as a dict: {text: ...} plus what the source keeps for it
def Item(i: number): dict<any>
  const text = ViewText(i)
  return extend({text: text}, get(state.info, text, {}))
enddef

def UpdateTitle()
  var count: string
  if state.live
    count = $'{len(itemlist)}{state.truncated ? "+" : ""}'
  elseif empty(curjob)
    count = $'{len(itemlist)}/{len(itemlist)}'
  else
    count = $'{len(curjob.cand)}/{len(itemlist)}'
  endif
  if Busy()
    count ..= '…'
  endif
  popup_setoptions(state.id, {title: $' {state.title} ({count}) > {state.query}▏'})
enddef

# Redraw later, at most once per interval (while results stream in)
def Dirty()
  if has_key(state, 'rtimer')
    return
  endif
  const wait = max([0, Interval() - float2nr(Ms(state.rendered))])
  state.rtimer = timer_start(wait, (_) => {
    if !empty(state)
      Render()
    endif
  })
enddef

# Draw the visible slice of the view, the prompt and the selection
def Render()
  if has_key(state, 'rtimer')
    timer_stop(state.rtimer)
    remove(state, 'rtimer')
  endif
  state.rendered = reltime()
  const n = ViewLen()
  const h = Height()

  # Keep the item the user moved to selected while the list changes
  if state.moved && state.sel_text != ''
    if state.sel >= n || ViewText(state.sel) !=# state.sel_text
      const i = empty(curjob) || state.live
        ? index(itemlist, state.sel_text) : index(curjob.top, state.sel_text)
      state.sel = i >= 0 ? i : min([state.sel, max([0, n - 1])])
    endif
  else
    state.sel = 0
    state.offset = 0
  endif
  # Keep the selection inside the visible window
  if state.sel < state.offset
    state.offset = state.sel
  elseif state.sel >= state.offset + h
    state.offset = state.sel - h + 1
  endif

  const fuzzy = !state.live && !empty(curjob)
  var lines: list<dict<any>> = []
  for i in range(state.offset, min([state.offset + h, n]) - 1)
    const item = Item(i)
    const text = item.text
    var props: list<dict<any>> = []
    # Match positions for the visible lines only
    if fuzzy
      const pos = matchfuzzypos([text], curjob.query)[1]
      # +2 below: one for 1-based columns, one for the leading space
      for charpos in empty(pos) ? [] : pos[0]
        const b = byteidx(text, charpos)
        props->add({col: b + 2, length: byteidx(text, charpos + 1) - b, type: 'MicroPickMatch'})
      endfor
    endif
    if has_key(item, 'prefix')
      props->add({col: 2, length: item.prefix, type: 'MicroPickPath'})
    endif
    lines->add({text: ' ' .. text, props: props})
  endfor
  if empty(lines)
    lines = [{text: EmptyMessage(), props: []}]
  endif
  popup_settext(state.id, lines)
  UpdateTitle()
  # Move the popup cursor with an Ex range: keys from :normal would go
  # through KeyFilter and end up in the query
  win_execute(state.id, $':{state.sel - state.offset + 1}')
  SchedulePreview()
enddef

# ---------------------------------------------------------------------------
# Preview
# ---------------------------------------------------------------------------

# Filetype of path, detected inside the preview buffer, which already holds
# its first lines. FileType is ignored so no ftplugin or indent script runs
# in the popup; only the syntax is loaded afterwards. Kept per path while
# the picker is open.
def DetectFiletype(path: string): string
  if has_key(state.ft_cache, path)
    return state.ft_cache[path]
  endif
  const save = &eventignore
  &eventignore = 'FileType'
  try
    win_execute(state.pid, 'setlocal filetype=')
    win_execute(state.pid, $'silent! doautocmd filetypedetect BufRead {fnameescape(path)}')
  finally
    &eventignore = save
  endtry
  const ft = getbufvar(winbufnr(state.pid), '&filetype')
  state.ft_cache[path] = ft
  return ft
enddef

# first: line number of lines[0]; lnum: line to show in the middle
def SetPreview(title: string, lines: list<string>, ft: string, lnum: number, first = 1)
  const pid = state.pid
  # Long lines are cut: the popup does not wrap, and syntax stays cheap
  const text = lines->mapnew((_, l) => len(l) > preview_line_max ? strpart(l, 0, preview_line_max) : l)
  const numbered = first > 1
  if numbered
    # Not the start of the file: show the real line numbers as virtual text
    const w = len(string(first + len(text) - 1))
    popup_settext(pid, text->mapnew((i, l) => ({text: l, props: [{
      col: 1, type: 'MicroPickLineNr', text: printf('%*d ', w, first + i)}]})))
  else
    popup_settext(pid, text)
  endif
  setwinvar(pid, '&number', !numbered)
  clearmatches(pid)
  const h = Height()
  const row = lnum - first + 1
  popup_setoptions(pid, {
    title: title == '' ? '' : $' {title} ',
    firstline: lnum > 0 ? max([1, row - h / 2]) : 1,
  })
  # Loading a syntax file again costs more than everything above: only when it changes
  const syn = ft == '' ? 'OFF' : ft
  if syn !=# state.preview_syntax
    state.preview_syntax = syn
    win_execute(pid, $'setlocal syntax={syn}')
  endif
  if lnum > 0
    matchaddpos('MicroPickPreviewLine', [row], 10, -1, {window: pid})
  endif
enddef

# The start of a big file: read at most preview_bytes of it
def ReadHead(path: string, max_lines: number): list<string>
  const blob = readblob(path, 0, preview_bytes)
  if index(blob, 0) >= 0
    return ["\n"]   # binary
  endif
  writefile(blob, state.tmp)
  return readfile(state.tmp, '', max_lines)
enddef

def SchedulePreview()
  if !has_key(state, 'pid') || has_key(state, 'ptimer')
    return
  endif
  # On a timer: keys already typed (holding <C-n>) are handled first
  state.ptimer = timer_start(0, (_) => {
    if !empty(state)
      remove(state, 'ptimer')
      UpdatePreview()
    endif
  })
enddef

def UpdatePreview()
  if !has_key(state, 'pid')
    return
  endif
  const n = ViewLen()
  if n == 0
    if state.previewed != ''
      state.previewed = ''
      SetPreview('', [], '', 0)
    endif
    return
  endif

  const item = Item(min([state.sel, n - 1]))
  const path = get(item, 'file', item.text)
  const lnum = get(item, 'lnum', 0)
  const key = $'{path}:{lnum}'
  if key == state.previewed
    return
  endif
  state.previewed = key

  const h = Height()
  # Lines lnum - h .. lnum + h are enough to show lnum in the middle
  const first = lnum > preview_window_after ? lnum - h : 1
  const last = lnum + h
  const bnr = get(item, 'bufnr', 0)
  if bnr > 0 && bufloaded(bnr)
    # A loaded buffer may have unsaved changes: show those
    SetPreview(path, getbufline(bnr, first, last), getbufvar(bnr, '&filetype'), lnum, first)
    return
  elseif !filereadable(path)
    SetPreview(path, [' (cannot read file)'], '', 0)
    return
  endif
  var lines: list<string>
  if lnum == 0 && getfsize(path) > preview_max
    lines = ReadHead(path, last)
  else
    lines = readfile(path, '', last)
  endif
  # readfile() turns NUL bytes into newlines
  if indexof(lines, (_, l) => stridx(l, "\n") >= 0) >= 0
    SetPreview(path, [' (binary file)'], '', 0)
    return
  endif
  if first > 1
    lines = lines[first - 1 :]
  endif
  var ft: string
  if has_key(state.ft_cache, path)
    ft = state.ft_cache[path]
  else
    # Content-based detection (shebang, modeline...) needs the text in place first
    popup_settext(state.pid, lines[: 99])
    ft = DetectFiletype(path)
  endif
  SetPreview(path, lines, ft, lnum, first)
enddef

# ---------------------------------------------------------------------------
# Closing and choosing
# ---------------------------------------------------------------------------
# Stop the background command, if any
def StopLoading()
  if empty(state)
    return
  endif
  if has_key(state, 'proc') && job_status(state.proc) == 'run'
    job_stop(state.proc)
  endif
  if has_key(state, 'debounce')
    timer_stop(state.debounce)
    remove(state, 'debounce')
  endif
  state.loading = false
enddef

def StopTimers()
  for t in ['wtimer', 'rtimer', 'ptimer', 'dtimer', 'debounce']
    if has_key(state, t)
      timer_stop(state[t])
      remove(state, t)
    endif
  endfor
enddef

def Close()
  if !empty(state)
    popup_close(state.id)
  endif
enddef

def Choose(cmd: string)
  if ViewLen() == 0
    return
  endif
  const item = Item(state.sel)
  const Callback = state.callback
  Close()
  Callback(item, cmd)
enddef

# Put every current result that has a position into the quickfix list
def ToQuickfix()
  const entries = range(ViewLen())
    ->mapnew((_, i) => Item(i))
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

# ---------------------------------------------------------------------------
# Keys
# ---------------------------------------------------------------------------
# The query changed: start (or resume) matching, or for live sources rerun
# the command soon
def QueryChanged()
  state.moved = false
  state.sel_text = ''
  if state.live
    if has_key(state, 'debounce')
      timer_stop(state.debounce)
    endif
    state.debounce = timer_start(get(config, 'grep_delay', 150), (_) => Restart())
    # Show the new query right away; results follow when the command runs
    Render()
    return
  endif
  if Blank(state.query)
    curjob = {}
    Render()
    return
  endif
  SetJob(state.query)
  if JobDone()
    Render()       # remembered: nothing to do
  else
    # Matching starts on a timer, so a burst of typed keys makes one job,
    # not one per key. Until its first slice the old list stays up.
    UpdateTitle()
    Kick()
  endif
enddef

def Move(delta: number)
  const n = ViewLen()
  state.sel = n == 0 ? 0 : (state.sel + delta + n) % n
  state.moved = true
  state.sel_text = n == 0 ? '' : ViewText(state.sel)
  Render()
enddef

# Key handler for the popup; returns true so no key leaks into the buffer
def KeyFilter(id: number, key: string): bool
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
    Move(1)
  elseif index(["\<C-p>", "\<C-k>", "\<Up>"], key) >= 0
    Move(-1)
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

# Lines from the command, a block at a time
def AddLines(lines: list<string>)
  if state.truncated || empty(lines)
    return
  endif
  if state.live
    # Live results are not filtered afterwards: stop once there are enough
    for line in lines
      const item = state.parse(line)
      if empty(item)
        continue
      endif
      itemlist->add(item.text)
      state.info[item.text] = item
      if len(itemlist) >= Limit()
        state.truncated = true
        job_stop(state.proc)
        break
      endif
    endfor
  else
    itemlist->extend(DropIgnored(lines))
  endif
  Kick()
  Dirty()
enddef

# A fast command can hand Vim megabytes at once: output is queued and turned
# into items a slice at a time, so a big block never holds the keyboard.
const drain_bytes = 64 * 1024

def OnOut(gen: number, chunk: string)
  if Stale(gen)
    return
  endif
  outq->add(chunk)
  ScheduleDrain()
enddef

def OnDone(gen: number)
  if Stale(gen)
    return
  endif
  state.closed = true
  ScheduleDrain()
enddef

def ScheduleDrain()
  if !has_key(state, 'dtimer')
    state.dtimer = timer_start(0, (_) => Drain())
  endif
enddef

# Turn queued output into items for about `budget` ms
def Drain()
  if empty(state)
    return
  endif
  remove(state, 'dtimer')
  const start = reltime()
  const budget = get(config, 'budget', 8)
  while !empty(outq) && Ms(start) < budget && !state.truncated
    const c: string = outq[0]
    const from = state.qoff
    # Up to drain_bytes, ending at a newline
    var cut = strridx(c, "\n", from + drain_bytes - 1)
    if cut < from
      cut = stridx(c, "\n", from)
    endif
    if cut < 0
      # No newline left in this chunk: keep the tail for the next one
      state.partial ..= strpart(c, from)
      remove(outq, 0)
      state.qoff = 0
      continue
    endif
    var block = state.partial .. strpart(c, from, cut - from)
    state.partial = ''
    state.qoff = cut + 1
    if state.qoff >= len(c)
      remove(outq, 0)
      state.qoff = 0
    endif
    if state.strip_dot
      # find prints ./path: splitting on newline + ./ drops it from every
      # line but the first (a substitute() here is 10 times slower)
      var lines = split(block, "\n\\./")
      if !empty(lines) && lines[0][: 1] == './'
        lines[0] = lines[0][2 :]
      endif
      AddLines(lines)
    else
      AddLines(split(block, "\n"))
    endif
  endwhile
  if !empty(outq) && !state.truncated
    state.dtimer = timer_start(1, (_) => Drain())
  elseif state.closed
    Finish()
  endif
enddef

# The command is done and its output read
def Finish()
  state.closed = false
  if state.partial != '' && !state.truncated
    var last = state.partial
    if state.strip_dot
      last = substitute(last, '^\./', '', '')
    endif
    AddLines([last])
  endif
  state.partial = ''
  StopLoading()
  if state.sort && len(itemlist) <= sort_max
    # Output came in whatever order the command produced (find): sort once.
    # Above sort_max that would stall Vim, so the find order stays (it only
    # shows with an empty query: matches are ordered by score, then text).
    # The items change in place, so matching starts over.
    sort(itemlist)
    ResetJobs()
  endif
  Kick()
  Render()
enddef

def Load(cmd: list<string>)
  generation += 1
  state.gen = generation
  const gen = state.gen
  state.loading = true
  state.partial = ''
  outq = []
  state.qoff = 0
  state.closed = false
  # raw: one callback per block of output instead of one per line
  state.proc = job_start(cmd, {
    in_io: 'null',
    err_io: 'null',
    out_mode: 'raw',
    out_cb: (_, chunk) => OnOut(gen, chunk),
    close_cb: (_) => OnDone(gen),
  })
  if job_status(state.proc) != 'run'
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
  if has_key(state, 'dtimer')
    timer_stop(state.dtimer)
    remove(state, 'dtimer')
  endif
  # Output of the previous command still queued is dropped
  outq = []
  state.qoff = 0
  state.partial = ''
  state.closed = false
  itemlist = []
  state.info = {}
  state.truncated = false
  if state.query != ''
    Load(state.command(state.query))
  endif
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
  # Syntax looks no further than this into long lines
  setbufvar(winbufnr(state.pid), '&synmaxcol', 300)
  state.previewed = ''
  state.preview_syntax = ''
enddef

def ClosePreview()
  if has_key(state, 'pid')
    popup_close(state.pid)
    remove(state, 'pid')
  endif
  if has_key(state, 'ptimer')
    timer_stop(state.ptimer)
    remove(state, 'ptimer')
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
#   items:    list of strings to pick from
#   Callback: called as Callback(item, cmd); item is {text: ...} plus the
#             item's entry in opts.info; cmd is edit/split/vsplit/tabedit
#   opts:     info:    dict  text -> extra keys of that item
#             command: list<string>   stream the output lines in as items
#                    or func(string): list<string>   live: build the command
#                                                    from the query
#             parse:   live only: func(string): dict turn an output line into
#                      an item with a 'text' key ({} to skip it)
#             sort:    bool  sort the items once the command is done
#             strip_dot: bool  drop a leading ./ from every line
# ---------------------------------------------------------------------------
def Start(title: string, list: list<string>, Callback: func(dict<any>, string), opts: dict<any> = {})
  Close()
  const live = type(get(opts, 'command', [])) == v:t_func
  state = {
    title: title, info: get(opts, 'info', {}), callback: Callback,
    query: '', sel: 0, offset: 0, moved: false, sel_text: '',
    loading: false, truncated: false, gen: 0, partial: '',
    qoff: 0, closed: false,
    live: live, command: get(opts, 'command', []),
    parse: get(opts, 'parse', (line) => ({text: line})),
    sort: get(opts, 'sort', false),
    strip_dot: get(opts, 'strip_dot', false),
    ignore: CustomIgnore(),
    rendered: reltime(),
    previewed: '', preview_syntax: '', ft_cache: {}, tmp: tempname(),
    show_preview: get(config, 'preview', true),
  }
  itemlist = copy(list)
  outq = []
  curjob = {}
  jobcache = {}
  cache_order = []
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
      StopTimers()
      ClosePreview()
      delete(state.tmp)
      state = {}
      # Let the big lists go
      itemlist = []
      outq = []
      curjob = {}
      jobcache = {}
      cache_order = []
    },
  }, PopupOptions(lay)))
  if !live && !empty(state.command)
    Load(state.command)
  endif
  Render()
enddef

# ---------------------------------------------------------------------------
# Sources
# ---------------------------------------------------------------------------

# --- files ---
# [command, whether it prints ./path, whether its output needs sorting]
def FilesCommand(): list<any>
  const defaults = UseDefaultIgnore()
  if executable('rg')
    # rg also skips whatever .gitignore lists. --sort=path lists in order as
    # it goes (in one thread), so Vim never has to sort the whole list.
    var cmd = ['rg', '--files', '--hidden', '--sort=path', '--glob=!.git']
    if defaults
      cmd += [$'--glob=!{{{ignore_dirs->join(",")}}}', $'--glob=!*.{{{ignore_exts->join(",")}}}']
    endif
    return [cmd, false, false]
  endif
  var cmd = ['find', '.']
  # Prune the ignored directories instead of walking them
  const dirs = defaults ? ignore_dirs : ['.git']
  cmd += ['-type', 'd', '(']
  for i in range(len(dirs))
    cmd += (i > 0 ? ['-o'] : []) + ['-name', dirs[i]]
  endfor
  cmd += [')', '-prune', '-o', '-type', 'f']
  if defaults
    for ext in ignore_exts
      cmd += ['!', '-name', $'*.{ext}']
    endfor
  endif
  return [cmd + ['-print'], true, true]
enddef

def OpenFile(item: dict<any>, cmd: string)
  execute cmd fnameescape(item.text)
enddef

export def PickFiles()
  const [cmd, strip_dot, sort] = FilesCommand()
  Start('Files', [], OpenFile, {command: cmd, strip_dot: strip_dot, sort: sort})
enddef

# --- buffers ---
export def PickBuffers()
  const bufs = getbufinfo({buflisted: 1})
    ->filter((_, b) => b.bufnr != bufnr() && b.name != '')
    ->sort((a, b) => b.lastused - a.lastused)
  if empty(bufs)
    echohl WarningMsg | echomsg 'No other buffers' | echohl None
    return
  endif
  var names: list<string> = []
  var info: dict<any> = {}
  for b in bufs
    const text = fnamemodify(b.name, ':~:.')
    names->add(text)
    info[text] = {bufnr: b.bufnr, file: b.name}
  endfor
  Start('Buffers', names, OpenBuffer, {info: info})
enddef

def OpenBuffer(item: dict<any>, cmd: string)
  const map = {edit: 'buffer', split: 'sbuffer', vsplit: 'vertical sbuffer', tabedit: 'tab sbuffer'}
  execute map[cmd] item.bufnr
enddef

# --- grep ---
# Does the command print the column? rg does, grep does not
var grep_column = true

def GrepCommand(pattern: string): list<string>
  const defaults = UseDefaultIgnore()
  grep_column = executable('rg') == 1
  if grep_column
    # No --sort: rg searches in parallel and the first `limit` results come fast
    var cmd = ['rg', '--line-number', '--column', '--no-heading', '--color=never',
      '--smart-case', '--hidden', '--glob=!.git']
    if defaults
      cmd += [$'--glob=!{{{ignore_dirs->join(",")}}}', $'--glob=!*.{{{ignore_exts->join(",")}}}']
    endif
    return cmd + ['--', pattern]
  endif
  var cmd = ['grep', '-rnI']
  for dir in defaults ? ignore_dirs : ['.git']
    cmd->add($'--exclude-dir={dir}')
  endfor
  if defaults
    for ext in ignore_exts
      cmd->add($'--exclude=*.{ext}')
    endfor
  endif
  return cmd + ['-e', pattern, '.']
enddef

# rg gives file:line:col:text, grep gives file:line:text
def ParseGrep(line: string): dict<any>
  const m = matchlist(line, grep_column ? '^\(.\{-}\):\(\d\+\):\(\d\+\):\(.*\)$'
    : '^\(.\{-}\):\(\d\+\):\(\)\(.*\)$')
  if empty(m)
    return {}
  endif
  const file = substitute(m[1], '^\./', '', '')
  if state.ignore != '' && file =~# state.ignore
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

export def PickGrep()
  Start('Grep', [], OpenGrep, {command: GrepCommand, parse: ParseGrep})
enddef

# ---------------------------------------------------------------------------
# For the :Pick command (defined in plugin/micro.vim)
# ---------------------------------------------------------------------------
export def PickCommand(source: string)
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

export def PickComplete(arglead: string, cmdline: string, cursorpos: number): list<string>
  return ['files', 'buffers', 'grep']->filter((_, s) => s =~# '^' .. arglead)
enddef
