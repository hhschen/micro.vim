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
    assert_equal([' (binary file)'], PreviewLines())
  })
enddef

def g:Test_pick_grep_one_line_and_preview()
  WithFixture(() => {
    execute "normal \<Plug>(micro-pick-grep)"
    g:Type('bar')
    WaitFor(() => Title() =~ '(1)' && Title() !~ '…')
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
