vim9script
# Tests for micro.pick: the command and mappings, layout, the preview and
# its <Tab> toggle, and grep results kept to one line. Tests that list or
# grep files run in a small fixture directory.

var fixture = ''
var saved: dict<any> = {}

def PickSetUp()
  fixture = tempname()
  mkdir(fixture, 'p')
  writefile(['vim9script', 'g:x = 1'], fixture .. '/a.vim')
  writefile(range(1, 40)->mapnew((_, n) => n == 30 ? "  foo\t\tbar   baz  " : $'line {n}'),
    fixture .. '/b.txt')
  writefile(0z78007A, fixture .. '/c.bin')
  saved = {cwd: getcwd(), columns: &columns, lines: &lines, pick: copy(g:micro.pick)}
  execute 'cd' fnameescape(fixture)
  set columns=200 lines=50
enddef

def PickTearDown()
  for id in popup_list()
    popup_close(id)
  endfor
  execute 'cd' fnameescape(saved.cwd)
  &columns = saved.columns
  &lines = saved.lines
  # The plugin keeps a reference to this dict: change it in place
  filter(g:micro.pick, (_, _) => false)
  extend(g:micro.pick, saved.pick)
  delete(fixture, 'rf')
enddef

# Run a test body with the fixture set up and always torn down
def WithFixture(F: func())
  PickSetUp()
  try
    F()
  finally
    PickTearDown()
  endtry
enddef

# Wait (processing job and timer callbacks) until Cond() is true
def WaitFor(Cond: func(): bool, ms = 3000)
  const start = reltime()
  while !Cond() && reltimefloat(reltime(start)) * 1000 < ms
    sleep 10m
  endwhile
  assert_true(Cond(), 'timed out waiting')
enddef

# Wait until the picker's timers are done: matching runs in slices and the
# preview is drawn after the keys already typed
def Settle()
  WaitFor(() => empty(timer_info()))
enddef

# The picker's popups: {results: id, preview: id or 0}
def Popups(): dict<number>
  var res = {results: 0, preview: 0}
  for id in popup_list()
    const title = popup_getoptions(id).title
    if title =~ '^ \(Files\|Buffers\|Grep\) ('
      res.results = id
    else
      res.preview = id
    endif
  endfor
  return res
enddef

def Title(): string
  return popup_getoptions(Popups().results).title
enddef

def PreviewLines(): list<string>
  return getbufline(winbufnr(Popups().preview), 1, '$')
enddef

# Open :Pick files and wait until every file is listed
def PickFiles()
  execute "normal \<Plug>(micro-pick-files)"
  WaitFor(() => Title() =~ '(3/3)')
  Settle()
enddef

# Shown when filetype detection in the preview fails: runs the same steps
# as the plugin in a fresh popup, without silent!, and reports what happened
def DetectDiagnostics(): string
  const id = popup_create(['vim9script'], {})
  var err = ''
  const save = &eventignore
  &eventignore = 'FileType'
  try
    win_execute(id, 'setlocal filetype=')
    win_execute(id, 'doautocmd filetypedetect BufRead a.vim')
  catch
    err = v:exception
  finally
    &eventignore = save
  endtry
  const ft = getbufvar(winbufnr(id), '&filetype')
  popup_close(id)
  return $'popup detect: ft="{ft}" err="{err}" v:errmsg="{v:errmsg}"; '
    .. $'filetypedetect for *.vim: {exists("#filetypedetect#BufRead#*.vim")}; '
    .. $'did_load_filetypes: {exists("g:did_load_filetypes")}; '
    .. $'rg: {executable("rg")}; vim: {v:version}.{v:versionlong % 10000}; '
    .. $'VIMRUNTIME: {$VIMRUNTIME}'
enddef

def g:Test_pick_command_exists()
  assert_equal(2, exists(':Pick'))
  assert_notequal('', maparg('<Plug>(micro-pick-files)', 'n'))
enddef

def g:Test_pick_buffers_opens_and_closes()
  badd micro_pick_test_buffer
  const before = len(popup_list())
  execute "normal \<Plug>(micro-pick-buffers)"
  assert_true(len(popup_list()) > before, 'picker popup did not open')
  g:Type("\<Esc>")
  assert_equal(before, len(popup_list()), 'picker popup did not close')
  bwipe! micro_pick_test_buffer
enddef

def g:Test_pick_preview_beside_results()
  WithFixture(() => {
    PickFiles()
    const ids = Popups()
    assert_notequal(0, ids.preview, 'no preview popup')
    const r = popup_getpos(ids.results)
    const p = popup_getpos(ids.preview)
    assert_equal(r.line, p.line)
    assert_equal(r.height, p.height)
    assert_equal(r.col + r.width, p.col, 'preview not right of the results')
    # width 0.8 and height 0.7 of a 200x50 screen
    assert_equal(160, r.width + p.width)
    assert_equal(35, r.core_height)
  })
enddef

def g:Test_pick_height_as_lines()
  WithFixture(() => {
    g:micro.pick.height = 12
    PickFiles()
    assert_equal(12, popup_getpos(Popups().results).core_height)
  })
enddef

def g:Test_pick_tab_toggles_preview()
  WithFixture(() => {
    PickFiles()
    g:Type("\<Tab>")
    assert_equal(0, Popups().preview, 'preview still shown')
    assert_equal(160, popup_getpos(Popups().results).width, 'results did not widen')
    g:Type("\<Tab>")
    Settle()
    assert_notequal(0, Popups().preview, 'preview not shown again')
    assert_equal(['vim9script', 'g:x = 1'], PreviewLines())
    g:Type("\<Esc>")
    assert_equal([], popup_list(), 'popups left open')
  })
enddef

def g:Test_pick_preview_option_off()
  WithFixture(() => {
    g:micro.pick.preview = false
    PickFiles()
    assert_equal(0, Popups().preview)
    g:Type("\<Tab>")
    assert_notequal(0, Popups().preview, '<Tab> did not show the preview')
  })
enddef

def g:Test_pick_no_preview_when_narrow()
  WithFixture(() => {
    set columns=80
    PickFiles()
    assert_equal(0, Popups().preview)
  })
enddef

def g:Test_pick_preview_file_and_syntax()
  WithFixture(() => {
    filetype on
    try
      PickFiles()
      assert_match('a\.vim', popup_getoptions(Popups().preview).title)
      assert_equal('vim9script', PreviewLines()[0])
      assert_equal('vim', getbufvar(winbufnr(Popups().preview), '&syntax'), DetectDiagnostics())
      g:Type("\<C-n>")
      Settle()
      assert_match('b\.txt', popup_getoptions(Popups().preview).title)
      assert_equal('line 1', PreviewLines()[0])
    finally
      filetype off
    endtry
  })
enddef

def g:Test_pick_preview_binary()
  WithFixture(() => {
    PickFiles()
    g:Type('c.bin')
    Settle()
    assert_equal([' (binary file)'], PreviewLines())
  })
enddef

def g:Test_pick_grep_one_line_and_preview()
  WithFixture(() => {
    execute "normal \<Plug>(micro-pick-grep)"
    g:Type('bar')
    WaitFor(() => Title() =~ '(1)' && Title() !~ '…')
    Settle()
    const ids = Popups()
    # Tabs and runs of spaces squeezed, surrounding blanks dropped
    assert_equal([' b.txt:30: foo bar baz'], getbufline(winbufnr(ids.results), 1, '$'))
    # The preview is scrolled to the match and highlights it
    assert_match('b\.txt', popup_getoptions(ids.preview).title)
    assert_equal(30 - 35 / 2, popup_getoptions(ids.preview).firstline)
    const m = getmatches(ids.preview)
    assert_equal(1, len(m))
    assert_equal('MicroPickPreviewLine', m[0].group)
    assert_equal([30], m[0].pos1)
  })
enddef

# Files that arrive out of order (find, not rg) are sorted at the end; the
# selection stays on the first item unless the user moved it, and the
# preview shows the selected item
def g:Test_pick_unsorted_files_keep_first_selected()
  WithFixture(() => {
    const bin = tempname()
    mkdir(bin, 'p')
    writefile(['#!/bin/sh', 'for f in c.bin b.txt a.vim; do echo ./$f; /bin/sleep 0.05; done'],
      bin .. '/find')
    setfperm(bin .. '/find', 'rwxr-xr-x')
    const save_path = $PATH
    $PATH = bin   # no rg here, so :Pick files runs this find
    try
      PickFiles()
      const ids = Popups()
      assert_equal(1, line('.', ids.results), 'selection drifted from the first item')
      assert_equal(' a.vim', getbufline(winbufnr(ids.results), 1)[0])
      assert_match('a\.vim', popup_getoptions(ids.preview).title)
      assert_equal('vim9script', PreviewLines()[0])
    finally
      $PATH = save_path
      delete(bin, 'rf')
    endtry
  })
enddef

# The n best matches of q in list, as the picker orders them: by score, then
# by text
def Best(list: list<string>, q: string, n: number): list<string>
  const [texts, _, scores] = matchfuzzypos(list, q)
  return range(len(texts))
    ->sort((a, b) => scores[a] != scores[b] ? scores[b] - scores[a] : texts[a] < texts[b] ? -1 : texts[a] > texts[b] ? 1 : 0)
    ->mapnew((_, i) => texts[i])[: n - 1]
enddef

# Lines of the results popup, without the leading space
def Results(): list<string>
  return getbufline(winbufnr(Popups().results), 1, '$')->mapnew((_, l) => l[1 :])
enddef

# Run F with a fake `rg` first in $PATH that prints the lines of list (and
# ignores its arguments), so the file list does not depend on the disk
def WithFakeRg(list: list<string>, F: func())
  const bin = tempname()
  mkdir(bin, 'p')
  writefile(list, bin .. '/list')
  writefile(['#!/bin/sh', $'exec /bin/cat {bin}/list'], bin .. '/rg')
  setfperm(bin .. '/rg', 'rwxr-xr-x')
  const save_path = $PATH
  $PATH = bin .. ':' .. $PATH
  try
    F()
  finally
    $PATH = save_path
    delete(bin, 'rf')
  endtry
enddef

# The best matches of the whole list are shown, not the best of the first
# `limit` matches found (which is what matchfuzzy()'s own limit gives)
def g:Test_pick_best_match_late_in_list()
  WithFixture(() => {
    g:micro.pick.limit = 2
    g:micro.pick.preview = false
    var list = range(50)->mapnew((_, i) => $'a/x/b/x/c/{i}.txt')
    list->add('zz/abc.txt')
    WithFakeRg(list, () => {
      execute "normal \<Plug>(micro-pick-files)"
      WaitFor(() => Title() =~ '(51/51)')
      g:Type('abc')
      Settle()
      assert_equal('zz/abc.txt', Results()[0])
      assert_equal(2, len(Results()))
      assert_match('(51/51) > abc', Title())
    })
  })
enddef

# Typing a query one key at a time, all at once, or coming back to it with
# <BS> gives the same result (a longer query searches the shorter one's matches)
def g:Test_pick_narrowing_and_cache_agree()
  WithFixture(() => {
    g:micro.pick.preview = false
    const list = range(3000)->mapnew((i, _) => $'dir{i % 37}/sub{i % 11}/file{i}.{["c", "h", "vim"][i % 3]}')
    WithFakeRg(list, () => {
      execute "normal \<Plug>(micro-pick-files)"
      WaitFor(() => Title() =~ '(3000/3000)')
      const expected = Best(list, 'd1s2', Height())
      for ch in ['d', '1', 's', '2']
        g:Type(ch)
        Settle()
      endfor
      assert_equal(expected, Results(), 'one key at a time')
      g:Type("\<C-u>d1s2")
      Settle()
      assert_equal(expected, Results(), 'all at once')
      g:Type("\<BS>\<BS>")
      Settle()
      assert_equal(Best(list, 'd1', Height()), Results(), 'after <BS>')
      g:Type('s2')
      Settle()
      assert_equal(expected, Results(), 'typed again')
    })
  })
enddef

def Height(): number
  return popup_getpos(Popups().results).core_height
enddef

# With a long list, matching never holds the keyboard for long, and the
# result is still exactly the best matches of the whole list
def g:Test_pick_large_list_stays_responsive()
  WithFixture(() => {
    g:micro.pick.preview = false
    const list = range(50000)->mapnew((i, _) => $'src{i % 97}/mod{i % 13}/name{i}_{i % 7}.txt')
    WithFakeRg(list, () => {
      execute "normal \<Plug>(micro-pick-files)"
      WaitFor(() => Title() =~ '(50000/50000)', 10000)
      var slowest = 0.0
      for ch in ['s', '1', 'm', '3', 'n']
        const start = reltime()
        g:Type(ch)
        const ms = reltimefloat(reltime(start)) * 1000
      if ms > slowest
        slowest = ms
      endif
      endfor
      # A whole pass over 50000 items takes far longer than this
      assert_true(slowest < 20, $'a key took {slowest} ms')
      WaitFor(() => Title() !~ '…', 10000)
      Settle()
      assert_equal(Best(list, 's1m3n', Height()), Results())
      assert_match($'({len(matchfuzzy(list, "s1m3n"))}/50000)', Title())
    })
  })
enddef

# Default ignores go to the command; a custom ignore regex is applied in Vim
def g:Test_pick_ignore()
  WithFixture(() => {
    mkdir('node_modules/x', 'p')
    writefile([], 'node_modules/x/skip.js')
    writefile([], 'keep.log')
    PickFiles()
    assert_equal(-1, index(Results(), 'node_modules/x/skip.js'))
    assert_equal(-1, index(Results(), 'keep.log'))
    g:Type("\<Esc>")
    g:micro.pick.ignore = '\.bin$'
    execute "normal \<Plug>(micro-pick-files)"
    WaitFor(() => Title() !~ '…')
    Settle()
    assert_equal(['a.vim', 'b.txt', 'keep.log', 'node_modules/x/skip.js'], Results())
  })
enddef

# A grep match deep in a big file is previewed from the lines around it,
# numbered as in the file
def g:Test_pick_grep_deep_line_preview()
  WithFixture(() => {
    writefile(range(1, 9000)->mapnew((_, n) => n == 5000 ? 'needle here' : $'line {n}'), 'big.txt')
    execute "normal \<Plug>(micro-pick-grep)"
    g:Type('needle')
    WaitFor(() => Title() =~ '(1)' && Title() !~ '…')
    Settle()
    const pid = Popups().preview
    const lines = PreviewLines()
    assert_true(len(lines) < 100, $'{len(lines)} lines in the preview')
    const row = index(lines, 'needle here') + 1
    assert_true(row > 0)
    assert_equal([row], getmatches(pid)[0].pos1)
    const nr = prop_list(row, {bufnr: winbufnr(pid)})
    assert_equal('5000 ', nr[0].text)
  })
enddef

# A path that matches the ignore regex twice drops only itself
def g:Test_pick_ignore_matches_twice()
  WithFixture(() => {
    mkdir('dist/dist', 'p')
    writefile([], 'dist/dist/x.js')
    writefile([], 'dist/y.js')
    g:micro.pick.ignore = 'dist'
    execute "normal \<Plug>(micro-pick-files)"
    WaitFor(() => Title() !~ '…')
    Settle()
    assert_equal(['a.vim', 'b.txt', 'c.bin'], Results())
  })
enddef

# Without rg there is no column in the output: a number at the start of the
# text is text
def g:Test_pick_grep_without_rg_number_in_text()
  WithFixture(() => {
    writefile(['10:30 meeting'], 'n.txt')
    mkdir('bin')
    system($'ln -s "$(command -v grep)" bin/grep')
    const path = $PATH
    $PATH = getcwd() .. '/bin'
    try
      assert_false(executable('rg') == 1)
      execute "normal \<Plug>(micro-pick-grep)"
      g:Type('meeting')
      WaitFor(() => Title() =~ '(1)' && Title() !~ '…')
      Settle()
      assert_equal(['n.txt:1: 10:30 meeting'], Results())
      g:Type("\<CR>")
      assert_equal(1, col('.'))
    finally
      $PATH = path
    endtry
    enew!
  })
enddef
