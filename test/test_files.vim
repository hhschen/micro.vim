vim9script
# Tests for micro.files: directory buffers, the sidebar, the file
# operations that :w applies (create, rename, delete, copy, move) and
# editing directories instead of netrw. They run in a fixture directory:
#   a.txt  b.txt  .hidden  sub/c.txt  sub/deep/d.txt

var root = ''
var saved: dict<any> = {}

def FilesSetUp()
  root = fnamemodify(tempname(), ':p')
  mkdir(root .. '/sub/deep', 'p')
  # Without links: on macOS the temp dir is under /var, a link to
  # /private/var, and Vim names files by the real path once we cd there
  root = resolve(root)
  writefile(['a'], root .. '/a.txt')
  writefile(['b'], root .. '/b.txt')
  writefile(['h'], root .. '/.hidden')
  writefile(['c'], root .. '/sub/c.txt')
  writefile(['d'], root .. '/sub/deep/d.txt')
  saved = {cwd: getcwd(), files: copy(g:micro.files)}
  execute 'cd' fnameescape(root)
  # Most tests apply :w at once; the confirmation has its own tests
  g:micro.files.confirm = false
enddef

def FilesTearDown()
  for id in popup_list()
    popup_close(id)
  endfor
  only!
  # Drop every directory buffer, edits included
  for b in getbufinfo()
    if b.name =~# '^microfiles://' || stridx(b.name, root) == 0
      execute 'bwipeout!' b.bufnr
    endif
  endfor
  execute 'cd' fnameescape(saved.cwd)
  # The plugin keeps a reference to this dict: change it in place
  filter(g:micro.files, (_, _) => false)
  extend(g:micro.files, saved.files)
  delete(root, 'rf')
enddef

def WithFixture(F: func())
  FilesSetUp()
  try
    F()
  finally
    FilesTearDown()
  endtry
enddef

# Edit directory dir (relative to the fixture) in this window
def EditDir(dir = '')
  execute 'edit' fnameescape(root .. '/' .. dir)
  assert_match('^microfiles://', bufname(), 'not a directory buffer')
enddef

# Names in the buffer, without the hidden ids
def Names(): list<string>
  return getline(1, '$')->map((_, l) => substitute(l, '^/\d\+ ', '', ''))
enddef

def Current(): string
  return Names()[line('.') - 1]
enddef

# Put the cursor on the entry named name
def Go(name: string)
  const n = index(Names(), name)
  assert_true(n >= 0, $'no entry {name}')
  cursor(n + 1, 1)
  doautocmd CursorMoved
enddef

# Replace the name on the cursor line, keeping its id
def Rename(name: string)
  setline('.', matchstr(getline('.'), '^/\d\+ ') .. name)
enddef

def Ls(dir = ''): list<string>
  return readdir(root .. '/' .. dir)->sort()
enddef

def Popup(role: string): number
  for id in popup_list()
    if getwinvar(id, 'micro_files', '') == role
      return id
    endif
  endfor
  return 0
enddef

def g:Test_files_command_exists()
  assert_equal(2, exists(':Files'))
  assert_notequal('', maparg('<Plug>(micro-files)', 'n'))
  assert_notequal('', maparg('<Plug>(micro-files-parent)', 'n'))
enddef

def g:Test_files_lists_dirs_first_without_dotfiles()
  WithFixture(() => {
    EditDir()
    assert_equal(['sub/', 'a.txt', 'b.txt'], Names())
    assert_match('^/\d\+ sub/$', getline(1), 'no hidden id')
    assert_equal('acwrite', &buftype)
    assert_false(&modified)
    g:Type('g.')
    assert_equal(['sub/', '.hidden', 'a.txt', 'b.txt'], Names())
    g:Type('g.')
    assert_equal(['sub/', 'a.txt', 'b.txt'], Names())
  })
enddef

def g:Test_files_cursor_stays_after_id()
  WithFixture(() => {
    EditDir()
    g:Type('j0')
    # (CursorMoved does not fire by itself while keys are fed)
    doautocmd CursorMoved
    assert_equal(matchend(getline('.'), '^/\d\+ ') + 1, col('.'))
  })
enddef

def g:Test_files_enter_and_leave_directories()
  WithFixture(() => {
    EditDir()
    Go('sub/')
    g:Type("\<CR>")
    assert_equal(['deep/', 'c.txt'], Names())
    g:Type('-')
    assert_equal(['sub/', 'a.txt', 'b.txt'], Names())
    assert_equal('sub/', Current(), 'parent does not put the cursor on the directory left')
  })
enddef

def g:Test_files_parent_of_file()
  WithFixture(() => {
    execute 'edit' fnameescape(root .. '/sub/c.txt')
    execute "normal \<Plug>(micro-files-parent)"
    assert_equal(['deep/', 'c.txt'], Names())
    assert_equal('c.txt', Current())
  })
enddef

def g:Test_files_open_file()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type("\<CR>")
    assert_equal(root .. '/a.txt', expand('%:p'))
  })
enddef

def g:Test_files_sidebar_toggles_and_opens_beside()
  WithFixture(() => {
    execute 'edit' fnameescape(root .. '/b.txt')
    const main = win_getid()
    Files
    assert_equal(2, winnr('$'))
    assert_equal(1, winnr(), 'sidebar not on the left')
    assert_equal(30, winwidth(0))
    assert_equal(['sub/', 'a.txt', 'b.txt'], Names())
    assert_equal('b.txt', Current(), 'current file not under the cursor')
    Go('a.txt')
    g:Type("\<CR>")
    assert_equal(main, win_getid(), 'file not opened in the window beside')
    assert_equal(root .. '/a.txt', expand('%:p'))
    Files
    assert_equal(1, winnr('$'), 'sidebar did not close')
  })
enddef

# With 'nohidden' a modified file is hidden, not E37 (as with 'hidden')
def g:Test_files_modified_file_is_hidden()
  WithFixture(() => {
    const save_hidden = &hidden
    set nohidden
    try
      execute 'edit' fnameescape(root .. '/b.txt')
      setline(1, 'changed')
      Files
      Go('a.txt')
      g:Type("\<CR>")
      assert_equal(root .. '/a.txt', expand('%:p'))
      execute 'edit' fnameescape(root .. '/sub/c.txt')
      setline(1, 'changed')
      execute "normal \<Plug>(micro-files-parent)"
      assert_equal('c.txt', Current())
      assert_true(getbufvar(root .. '/b.txt', '&modified'), 'b.txt edit lost')
      assert_true(getbufvar(root .. '/sub/c.txt', '&modified'), 'c.txt edit lost')
    finally
      &hidden = save_hidden
      for f in ['/b.txt', '/sub/c.txt']
        if bufnr(root .. f) > 0
          execute 'bwipeout!' bufnr(root .. f)
        endif
      endfor
    endtry
  })
enddef

def g:Test_files_sidebar_q_closes()
  WithFixture(() => {
    Files
    assert_equal(2, winnr('$'))
    g:Type('q')
    assert_equal(1, winnr('$'))
  })
enddef

def g:Test_files_create_file_and_directory()
  WithFixture(() => {
    EditDir()
    append('$', ['new.txt', 'newdir/', 'x/y/z.txt'])
    assert_true(&modified)
    write
    assert_true(filereadable(root .. '/new.txt'))
    assert_true(isdirectory(root .. '/newdir'))
    assert_true(filereadable(root .. '/x/y/z.txt'))
    assert_false(&modified)
    assert_equal(['newdir/', 'sub/', 'x/', 'a.txt', 'b.txt', 'new.txt'], Names())
  })
enddef

def g:Test_files_rename_with_normal_commands()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type("cWrenamed.txt\<Esc>")
    Go('b.txt')
    g:Type("A.bak\<Esc>")
    write
    assert_equal(['.hidden', 'b.txt.bak', 'renamed.txt', 'sub'], Ls())
    assert_equal(['a'], readfile(root .. '/renamed.txt'))
  })
enddef

def g:Test_files_rename_into_subdirectory()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    Rename('sub/deep/a.txt')
    write
    assert_equal(['a'], readfile(root .. '/sub/deep/a.txt'))
    assert_false(filereadable(root .. '/a.txt'))
  })
enddef

def g:Test_files_delete()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type('2dd')
    write
    assert_equal(['.hidden', 'sub'], Ls())
  })
enddef

def g:Test_files_copy_in_same_directory()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type('yyp')
    Rename('copy.txt')
    write
    assert_equal(['a'], readfile(root .. '/copy.txt'))
    assert_true(filereadable(root .. '/a.txt'))
  })
enddef

def g:Test_files_copy_directory_to_other_directory()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type('yy')
    Go('sub/')
    g:Type("\<CR>")
    Go('deep/')
    g:Type("\<CR>p")
    assert_equal(['d.txt', 'a.txt'], Names())
    g:Type('-')
    Go('c.txt')
    g:Type('yy-')
    Go('a.txt')
    g:Type('p')
    write
    assert_equal(['a'], readfile(root .. '/sub/deep/a.txt'))
    assert_equal(['c'], readfile(root .. '/c.txt'))
    assert_true(filereadable(root .. '/a.txt'))
    assert_true(filereadable(root .. '/sub/c.txt'))
  })
enddef

def g:Test_files_copy_whole_directory()
  WithFixture(() => {
    EditDir('sub')
    Go('deep/')
    g:Type('yy-p')
    write
    assert_equal(['d'], readfile(root .. '/deep/d.txt'))
    assert_true(filereadable(root .. '/sub/deep/d.txt'))
  })
enddef

def g:Test_files_move_to_other_directory()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type('dd')
    Go('sub/')
    g:Type("\<CR>p")
    write
    assert_equal(['.hidden', 'b.txt', 'sub'], Ls())
    assert_equal(['a'], readfile(root .. '/sub/a.txt'))
  })
enddef

def g:Test_files_move_out_then_delete_directory()
  WithFixture(() => {
    EditDir('sub')
    Go('c.txt')
    g:Type('dd-p')
    Go('sub/')
    g:Type('"_dd')
    assert_equal(['c.txt', 'a.txt', 'b.txt'], Names())
    write
    assert_equal(['.hidden', 'a.txt', 'b.txt', 'c.txt'], Ls())
    assert_equal(['c'], readfile(root .. '/c.txt'))
  })
enddef

def g:Test_files_rename_directory_with_changes_inside()
  WithFixture(() => {
    EditDir('sub')
    append('$', 'new.txt')
    g:Type('-')
    Go('sub/')
    Rename('renamed/')
    write
    assert_equal(['.hidden', 'a.txt', 'b.txt', 'renamed'], Ls())
    assert_equal(['c.txt', 'deep', 'new.txt'], Ls('renamed'))
    # The buffer of the old directory is gone
    assert_equal([], getbufinfo()->filter((_, b) => b.name =~# '/sub/$'))
  })
enddef

def g:Test_files_delete_then_reuse_name()
  WithFixture(() => {
    EditDir()
    # delete a.txt and rename b.txt to a.txt
    Go('a.txt')
    g:Type('dd')
    Go('b.txt')
    Rename('a.txt')
    write
    assert_equal(['.hidden', 'a.txt', 'sub'], Ls())
    assert_equal(['b'], readfile(root .. '/a.txt'))
  })
enddef

def g:Test_files_conflict_changes_nothing()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    Rename('b.txt')
    silent! write
    assert_equal(['.hidden', 'a.txt', 'b.txt', 'sub'], Ls())
    assert_true(&modified, 'edits lost after a conflict')
    # an existing file that is hidden from the list
    edit!
    append('$', '.hidden')
    silent! write
    assert_equal(['h'], readfile(root .. '/.hidden'))
  })
enddef

def g:Test_files_copy_into_itself_is_an_error()
  WithFixture(() => {
    EditDir()
    Go('sub/')
    g:Type("yy\<CR>p")
    silent! write
    assert_equal(['c.txt', 'deep'], Ls('sub'))
  })
enddef

def g:Test_files_confirm_then_apply()
  WithFixture(() => {
    g:micro.files.confirm = true
    EditDir()
    Go('a.txt')
    g:Type('dd')
    write
    assert_notequal(0, Popup('confirm'), 'no confirmation')
    assert_true(filereadable(root .. '/a.txt'))
    g:Type('y')
    assert_equal(0, Popup('confirm'))
    assert_false(filereadable(root .. '/a.txt'))
    assert_false(&modified)
  })
enddef

def g:Test_files_confirm_cancel_keeps_edits()
  WithFixture(() => {
    g:micro.files.confirm = true
    EditDir()
    Go('a.txt')
    g:Type('dd')
    write
    g:Type('n')
    assert_equal(0, Popup('confirm'))
    assert_true(filereadable(root .. '/a.txt'))
    assert_equal(['sub/', 'b.txt'], Names())
    assert_true(&modified)
  })
enddef

def g:Test_files_undo()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type('dd')
    g:Type('u')
    assert_equal(['sub/', 'a.txt', 'b.txt'], Names())
    # Reading the directory is not an undo step
    g:Type('u')
    assert_equal(['sub/', 'a.txt', 'b.txt'], Names())
  })
enddef

def g:Test_files_undo_after_write_does_nothing()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type('dd')
    write
    const after = getline(1, '$')
    g:Type('u')
    assert_equal(after, getline(1, '$'), 'undo went back to before :w')
    assert_false(&modified)
  })
enddef

def g:Test_files_cursor_column_same_on_every_line()
  WithFixture(() => {
    EditDir()
    # Ids of the same width: the names start in the same column
    const starts = getline(1, '$')->mapnew((_, l) => matchend(l, '^/\d\+ '))
    assert_equal([starts[0]], uniq(copy(starts)))
  })
enddef

def g:Test_files_edits_kept_while_moving_around()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type('dd')
    Go('sub/')
    g:Type("\<CR>-")
    assert_equal(['sub/', 'b.txt'], Names())
    assert_true(&modified)
  })
enddef

def g:Test_files_hijacks_netrw()
  WithFixture(() => {
    assert_false(exists('#FileExplorer#BufEnter'), 'netrw still handles directories')
    execute 'edit' fnameescape(root .. '/sub')
    assert_equal('microfiles://' .. root .. '/sub/', bufname())
    assert_equal(['deep/', 'c.txt'], Names())
    assert_equal(-1, bufnr('^' .. root .. '/sub$'), 'directory buffer left')
  })
enddef

def g:Test_files_default_keys()
  WithFixture(() => {
    EditDir()
    Go('sub/')
    g:Type('l')
    assert_equal(['deep/', 'c.txt'], Names(), 'l did not go in')
    g:Type('h')
    assert_equal(['sub/', 'a.txt', 'b.txt'], Names(), 'h did not go out')
    assert_equal('sub/', Current())
  })
enddef

def g:Test_files_go_in_plus_closes_sidebar()
  WithFixture(() => {
    execute 'edit' fnameescape(root .. '/b.txt')
    Files
    Go('a.txt')
    g:Type('l')
    assert_equal(1, winnr('$'), 'sidebar left open')
    assert_equal(root .. '/a.txt', expand('%:p'))
  })
enddef

def g:Test_files_mappings_option()
  WithFixture(() => {
    g:micro.files.mappings = {go_in_plus: 'L', go_out_plus: ''}
    EditDir()
    assert_equal('', maparg('l', 'n', false, true)->get('buffer', 0) ? 'mapped' : '')
    assert_equal('', maparg('h', 'n', false, true)->get('buffer', 0) ? 'mapped' : '')
    assert_match('go-in-plus', maparg('L', 'n'))
    assert_match('go-in)', maparg('<CR>', 'n'))
  })
enddef

# The deleted entry comes after the renamed one: it still goes first
def g:Test_files_rename_onto_later_deleted_name()
  WithFixture(() => {
    EditDir()
    Go('b.txt')
    g:Type('dd')
    Go('a.txt')
    Rename('b.txt')
    write
    assert_equal(['.hidden', 'b.txt', 'sub'], Ls())
    assert_equal(['a'], readfile(root .. '/b.txt'))
  })
enddef

# A line deleted and typed again is a new, empty file
def g:Test_files_delete_and_create_same_name()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type("ccb2.txt\<Esc>")
    setline('.', 'a.txt')
    write
    assert_equal(['.hidden', 'a.txt', 'b.txt', 'sub'], Ls())
    assert_equal([], readfile(root .. '/a.txt'))
  })
enddef

# Names that differ only in case are two files, except where the file system
# ignores case
def g:Test_files_case_swap_keeps_both()
  WithFixture(() => {
    writefile(['upper'], root .. '/A.txt')
    if readfile(root .. '/a.txt') == ['upper']
      return
    endif
    EditDir()
    Go('a.txt')
    Rename('tmp')
    Go('A.txt')
    Rename('a.txt')
    Go('tmp')
    Rename('A.txt')
    silent! write
    assert_equal(['a', 'upper'], (readfile(root .. '/a.txt') + readfile(root .. '/A.txt'))->sort())
  })
enddef

def g:Test_files_names_with_outer_blanks_are_kept()
  WithFixture(() => {
    writefile(['x'], root .. '/ lead')
    writefile(['x'], root .. '/trail ')
    EditDir()
    append('$', 'new.txt')
    write
    assert_equal([' lead', '.hidden', 'a.txt', 'b.txt', 'new.txt', 'sub', 'trail '], Ls())
  })
enddef

# A line yanked before the last :w: its id must not be taken for the entry
# that has that number now
def g:Test_files_put_from_before_write()
  WithFixture(() => {
    EditDir()
    const line = getline(index(Names(), 'a.txt') + 1)
    # From here on the lists are longer or shorter: other ids
    append('$', 'aa/')
    write
    append('$', line->substitute('a.txt$', 'copy.txt', ''))
    silent! write
    assert_equal('', getftype(root .. '/copy.txt'), 'copied another entry')
  })
enddef

# A yanked line stays a copy of its entry when its directory is read again
def g:Test_files_put_after_reload()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type('yy')
    edit!
    g:Type('p')
    Rename('copy.txt')
    write
    assert_true(filereadable(root .. '/copy.txt'), 'the copy was ignored')
  })
enddef

# Nothing is done when one of the operations cannot be
def g:Test_files_move_into_itself_changes_nothing()
  WithFixture(() => {
    EditDir()
    Go('a.txt')
    g:Type('dd')
    Go('sub/')
    Rename('sub/deep/sub/')
    silent! write
    assert_equal(['.hidden', 'a.txt', 'b.txt', 'sub'], Ls())
    assert_true(&modified, 'edits lost')
  })
enddef

# Copying a directory keeps the links in it (one may point to its parent)
def g:Test_files_copy_directory_with_link()
  WithFixture(() => {
    system($'ln -s .. {shellescape(root .. "/sub/up")}')
    EditDir()
    Go('sub/')
    g:Type('yyp')
    Rename('copy/')
    silent! write
    assert_equal(['c.txt', 'deep', 'up'], Ls('copy'))
    assert_match('^link', getftype(root .. '/copy/up'))
  })
enddef

def g:Test_files_directory_with_wildcards_in_name()
  WithFixture(() => {
    mkdir(root .. '/x[ab]/in', 'p')
    mkdir(root .. '/xa')
    EditDir('x[ab]')
    assert_equal(['in/'], Names())
    Go('in/')
    g:Type("\<CR>-")
    assert_equal(['in/'], Names())
  })
enddef

# Something put in a directory whose line is deleted is not deleted with it
def g:Test_files_move_into_deleted_directory()
  WithFixture(() => {
    EditDir()
    Go('sub/')
    g:Type('dd')
    Go('a.txt')
    Rename('sub/a.txt')
    write
    assert_equal(['.hidden', 'b.txt', 'sub'], Ls())
    assert_equal(['a.txt'], Ls('sub'))
    assert_equal(['a'], readfile(root .. '/sub/a.txt'))
  })
enddef

# Copy the links rel (to a.txt), abs (to root/a.txt) and broken into another
# directory, and rel in its own: each copy leads where the original does
def g:Test_files_copy_link_keeps_target()
  WithFixture(() => {
    system($'cd {shellescape(root)} && ln -s a.txt rel && ln -s {shellescape(root)}/a.txt abs && ln -s gone broken && ln -s sub/deep dirlink')
    EditDir()
    const lines = ['rel', 'abs', 'broken', 'dirlink/']->mapnew((_, n) => getline(index(Names(), n) + 1))
    append('$', lines[0] .. '2')
    EditDir('sub')
    append('$', lines)
    write
    for f in ['rel2', 'sub/rel', 'sub/abs']
      assert_equal('link', getftype($'{root}/{f}'), f)
      assert_equal(root .. '/a.txt', resolve($'{root}/{f}'), f)
    endfor
    assert_equal('link', getftype(root .. '/sub/broken'))
    assert_equal(root .. '/gone', resolve(root .. '/sub/broken'))
    assert_equal(root .. '/sub/deep', resolve(root .. '/sub/dirlink'))
  })
enddef

# In a copied directory, links out of it keep their target; links to
# something in it lead to the copy of that
def g:Test_files_copy_directory_keeps_link_targets()
  WithFixture(() => {
    system($'cd {shellescape(root)}/sub && ln -s ../a.txt out && ln -s c.txt in && ln -s ../c.txt deep/in')
    mkdir(root .. '/x/y', 'p')
    EditDir()
    const line = getline(index(Names(), 'sub/') + 1)
    EditDir('x/y')
    append('$', line)
    write
    const copy = root .. '/x/y/sub'
    assert_equal(root .. '/a.txt', resolve(copy .. '/out'))
    assert_equal(copy .. '/c.txt', resolve(copy .. '/in'))
    assert_equal(copy .. '/c.txt', resolve(copy .. '/deep/in'))
  })
enddef
