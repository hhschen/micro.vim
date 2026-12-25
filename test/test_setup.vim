vim9script
# Tests for where g:micro may go in a vimrc. Each one starts a child Vim
# with its own vimrc, in which micro.vim is an opt package added before
# g:micro is set, and reports which modules got enabled.

const setup_root = fnamemodify(expand('<sfile>:p:h'), ':h')

# Start a child Vim with the vimrc `lines` (after a header that puts
# micro.vim in an opt package), run the commands `after` once it has
# started, and return what `report` evaluated to there
def RunVimrc(lines: list<string>, report: string, after: list<string> = []): string
  const dir = tempname()
  mkdir(dir .. '/pack/test/opt', 'p')
  # A copy of the plugin/ and autoload/ files is enough: symlinks are not
  # portable
  for sub in ['plugin', 'autoload/micro']
    const to = $'{dir}/pack/test/opt/micro.vim/{sub}'
    mkdir(to, 'p')
    for f in glob($'{setup_root}/{sub}/*.vim', true, true)
      writefile(readfile(f), $'{to}/{fnamemodify(f, ":t")}')
    endfor
  endfor
  const out = dir .. '/out'
  const msgs = dir .. '/messages'
  # Only Vim's own runtime files: none of the user's plugins or settings.
  # Keep $VIMRUNTIME in 'packpath': newer Vims load netrw from pack/dist/opt
  writefile(['vim9script', '&runtimepath = $VIMRUNTIME', $'&packpath = {string(dir)} .. "," .. $VIMRUNTIME'] + lines, dir .. '/vimrc')
  writefile(['vim9script'] + after + [$'writefile([string({report})], {string(out)})'] + ['qall!'], dir .. '/report.vim')
  const output = system($'{shellescape(v:progpath)} -Nu {shellescape(dir .. "/vimrc")} -i NONE --not-a-term'
    .. $' --cmd {shellescape("redir! > " .. msgs)} -c {shellescape("source " .. dir .. "/report.vim")} </dev/null 2>&1')
  # Without a result, say why: exit status, messages and terminal output
  const result = filereadable(out) ? readfile(out)->join()
    : $'no output (exit {v:shell_error}): '
      .. (filereadable(msgs) ? readfile(msgs) : [])->join(' | ')
      .. ' | ' .. output->substitute('\e\[[0-9;?]*[a-zA-Z]', '', 'g')->split("\n")->join(' | ')
  delete(dir, 'rf')
  return result
enddef

const enabled = '[exists("g:loaded_micro_pairs"), exists("g:loaded_micro_surround"), exists(":Pick") == 2]'

def g:Test_setup_after_packadd_bang()
  assert_equal('[1, 0, true]', RunVimrc(['packadd! micro.vim', 'g:micro = {pairs: {}, pick: {}}'], enabled))
enddef

def g:Test_setup_after_packadd()
  # :packadd sources the plugin files at once, when g:micro does not exist
  # yet; Vim sources them again after the vimrc
  assert_equal('[1, 0, true]', RunVimrc(['packadd micro.vim', 'g:micro = {pairs: {}, pick: {}}'], enabled))
enddef

def g:Test_setup_before_packadd()
  assert_equal('[1, 0, true]', RunVimrc(['g:micro = {pairs: {}, pick: {}}', 'packadd micro.vim'], enabled))
enddef

def g:Test_setup_after_startup()
  # A module left out at startup can be enabled later by sourcing plugin/micro.vim
  assert_equal('[1, 1, true]', RunVimrc(['packadd! micro.vim', 'g:micro = {pairs: {}, pick: {}}'], enabled,
    ['g:micro.surround = {}', 'runtime plugin/micro.vim']))
enddef

def g:Test_setup_lazy_modules()
  # micro.cmp is sourced on the first InsertEnter, micro.pick on first use
  # (getscriptinfo() lists a script that is only imported, with autoload set)
  const vimrc = ['packadd! micro.vim', 'g:micro = {pick: {}, cmp: {}}']
  const sourced = 'getscriptinfo({name: "autoload/micro/"})->filter((_, s) => !s.autoload)->map((_, s) => fnamemodify(s.name, ":t:r"))'
  assert_equal('[]', RunVimrc(vimrc, sourced))
  assert_equal("['cmp']", RunVimrc(vimrc, sourced, ['normal! ix']))
  assert_equal("['pick']", RunVimrc(vimrc, sourced, ['getcompletion("Pick ", "cmdline")']))
enddef

def g:Test_setup_without_netrw()
  # netrw turned off in the vimrc: micro.files has no FileExplorer group
  # to clear, and must not give an error for it
  assert_equal("['', 2]", RunVimrc(['g:loaded_netrwPlugin = 1', 'packadd! micro.vim', 'g:micro = {files: {}}'],
    '[v:errmsg, exists(":Files")]'))
enddef
