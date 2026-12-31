vim9script
# Tests for autoload/micro/misc.vim
# The options act when Vim starts or opens files, so each test runs a child
# Vim with its own vimrc.

const misc_root = fnamemodify(expand('<sfile>:p:h'), ':h')

# Start a child Vim in dir with g:micro.misc = misc and the extra Vim
# arguments args; return the lines it wrote to dir/out
def RunChild(dir: string, misc: string, args: list<string>): list<string>
  writefile(['vim9script', $'&runtimepath = {string(misc_root)} .. "," .. $VIMRUNTIME', '&packpath = $VIMRUNTIME',
    $'&directory = {string(dir)}', $'g:micro = {{misc: {misc}}}', 'filetype on'], dir .. '/vimrc')
  const cmd = [v:progpath, '-Nu', dir .. '/vimrc', '--not-a-term'] + args
  const output = system(cmd->mapnew((_, v) => shellescape(v))->join(' ') .. ' </dev/null 2>&1')
  const out = dir .. '/out'
  return filereadable(out) ? readfile(out)
    : [$'no output (exit {v:shell_error})', output->substitute('\e\[[0-9;?]*[a-zA-Z]', '', 'g')]
enddef

def g:Test_misc_auto_root()
  const dir = tempname()
  mkdir(dir .. '/proj/.git', 'p')
  mkdir(dir .. '/proj/src/deep', 'p')
  mkdir(dir .. '/other', 'p')
  writefile(['x'], dir .. '/proj/src/deep/a.txt')
  writefile(['x'], dir .. '/other/b.txt')
  const res = RunChild(dir, '{auto_root: true}', ['-i', 'NONE',
    '-c', $'cd {dir}/other',
    '-c', $'edit {dir}/proj/src/deep/a.txt',
    '-c', $'call writefile([getcwd()], "{dir}/out")', '-c', 'qall!'])
  # No root above other/: the directory stays
  assert_equal([resolve(dir .. '/proj')], res->mapnew((_, v) => resolve(v)))
  delete(dir, 'rf')
enddef

def g:Test_misc_auto_root_names()
  const dir = tempname()
  mkdir(dir .. '/proj/sub', 'p')
  writefile([], dir .. '/proj/x.sln')
  writefile(['x'], dir .. '/proj/sub/a.txt')
  const res = RunChild(dir, "{auto_root: ['*.sln']}", ['-i', 'NONE',
    $'{dir}/proj/sub/a.txt',
    '-c', $'call writefile([getcwd()], "{dir}/out")', '-c', 'qall!'])
  assert_equal([resolve(dir .. '/proj')], res->mapnew((_, v) => resolve(v)))
  delete(dir, 'rf')
enddef

def g:Test_misc_restore_cursor()
  const dir = tempname()
  mkdir(dir, 'p')
  const file = dir .. '/a.txt'
  writefile(range(1, 100)->mapnew((_, v) => string(v)), file)
  const viminfo = ['-i', dir .. '/viminfo']
  # First Vim: leave the cursor on line 60 (saved in the viminfo file)
  RunChild(dir, '{restore_cursor: true}', viminfo + [file, '-c', 'normal! 60G', '-c', 'qall'])
  var res = RunChild(dir, '{restore_cursor: true}', viminfo + [file,
    '-c', $'call writefile([line(".")], "{dir}/out")', '-c', 'qall!'])
  assert_equal(['60'], res)
  # Ignored filetype
  delete(dir .. '/out')
  # (without a terminal, line(".") is 0 before the first redraw)
  res = RunChild(dir, '{restore_cursor: {ignore_filetype: ["text"]}}', viminfo + [file,
    '-c', $'call writefile([max([line("."), 1])], "{dir}/out")', '-c', 'qall!'])
  assert_equal(['1'], res)
  delete(dir, 'rf')
enddef

# A stand-in for sudo: makes the target writable for you, then runs the
# command (tee), and notes that it was called
def FakeSudo(dir: string): string
  const path = dir .. '/fakesudo'
  writefile(['#!/bin/sh', 'echo "$@" >> "$(dirname "$0")/used"', 'for last; do :; done',
    'chmod u+w "$last" 2>/dev/null || chmod u+w "$(dirname "$last")"', 'exec "$@"'], path)
  setfperm(path, 'rwx------')
  return path
enddef

def g:Test_misc_sudo_write()
  const dir = tempname()
  mkdir(dir, 'p')
  const file = dir .. '/ro.txt'
  writefile(['old'], file)
  setfperm(file, 'r--r--r--')
  const res = RunChild(dir, $'{{sudo_write: {string(FakeSudo(dir))}}}', ['-i', 'NONE', file,
    '-c', 'call setline(1, "new")', '-c', 'call feedkeys(":w\r", "xt")',
    '-c', $'call writefile([&modified, filereadable("{dir}/used")], "{dir}/out")', '-c', 'qall!'])
  assert_equal(['new'], readfile(file))
  assert_equal(['0', '1'], res)
  delete(dir, 'rf')
enddef

def g:Test_misc_sudo_write_new_file()
  const dir = tempname()
  mkdir(dir .. '/locked', 'p')
  setfperm(dir .. '/locked', 'r-xr-xr-x')
  const file = dir .. '/locked/new.txt'
  const res = RunChild(dir, $'{{sudo_write: {string(FakeSudo(dir))}}}', ['-i', 'NONE', file,
    '-c', 'call setline(1, "x")', '-c', 'call feedkeys(":w\r", "xt")',
    '-c', $'call writefile([&modified, filereadable("{dir}/used")], "{dir}/out")', '-c', 'qall!'])
  assert_equal(['x'], readfile(file))
  assert_equal(['0', '1'], res)
  setfperm(dir .. '/locked', 'rwxr-xr-x')
  delete(dir, 'rf')
enddef

def g:Test_misc_sudo_write_writable_file()
  # A file you can write is written by Vim; sudo is not called
  const dir = tempname()
  mkdir(dir, 'p')
  const file = dir .. '/a.txt'
  writefile(['old'], file)
  const res = RunChild(dir, $'{{sudo_write: {string(FakeSudo(dir))}}}', ['-i', 'NONE', file,
    '-c', 'call setline(1, "new")', '-c', 'call feedkeys(":w\r", "xt")',
    '-c', $'call writefile([&modified, filereadable("{dir}/used")], "{dir}/out")', '-c', 'qall!'])
  assert_equal(['new'], readfile(file))
  assert_equal(['0', '0'], res)
  delete(dir, 'rf')
enddef

def g:Test_misc_sudo_write_fails()
  # The command fails: the buffer stays modified, the file unchanged
  const dir = tempname()
  mkdir(dir, 'p')
  const file = dir .. '/ro.txt'
  writefile(['old'], file)
  setfperm(file, 'r--r--r--')
  const res = RunChild(dir, '{sudo_write: "false"}', ['-i', 'NONE', file,
    '-c', 'call setline(1, "new")', '-c', 'silent! call feedkeys(":w\r", "xt")',
    '-c', $'call writefile([&modified], "{dir}/out")', '-c', 'qall!'])
  assert_equal(['old'], readfile(file))
  assert_equal(['1'], res)
  setfperm(file, 'rw-r--r--')
  delete(dir, 'rf')
enddef

# A BufWritePre autocommand that adds or removes lines: all of the result is
# written
def g:Test_misc_sudo_write_after_bufwritepre_changes_lines()
  for [change, want] in [['call append("$", "added")', ['new', 'b', 'added']], ['$delete', ['new']]]
    const dir = tempname()
    mkdir(dir, 'p')
    const file = dir .. '/ro.txt'
    writefile(['old', 'b'], file)
    setfperm(file, 'r--r--r--')
    RunChild(dir, $'{{sudo_write: {string(FakeSudo(dir))}}}', ['-i', 'NONE', file,
      '-c', $'autocmd BufWritePre * {change}',
      '-c', 'call setline(1, "new")', '-c', 'silent! call feedkeys(":w\r", "xt")',
      '-c', $'call writefile([&modified], "{dir}/out")', '-c', 'qall!'])
    assert_equal(want, readfile(file))
    delete(dir, 'rf')
  endfor
enddef
