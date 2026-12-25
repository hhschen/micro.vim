vim9script
# micro.vim/test/run.vim: run the automated tests headless
#
#   test/run.sh            (or: TEST_OUT=out.txt vim -Nu NONE -i NONE --not-a-term -S test/run.vim)
#
# Sources every test/test_*.vim, calls each global function whose name
# starts with Test_, and collects the failures from the assert_*()
# functions (v:errors). Exits with status 1 if any test failed.
# Run a subset with $TEST_FILTER, a regex matched against the test names.

const test_dir = expand('<sfile>:p:h')
const root = fnamemodify(test_dir, ':h')

set nocompatible nomore shortmess+=I
&runtimepath = root .. ',' .. &runtimepath
&packpath = ''
set noswapfile hidden

# Enable every module before the plugins are sourced
g:micro = {pairs: {}, surround: {}, pick: {}, files: {}, misc: {}, cmp: {}}
runtime plugin/micro.vim
# micro.cmp waits for InsertEnter: load it now, before VimEnter is sent below
runtime autoload/micro/cmp.vim
# -S runs before VimEnter: send it, as Vim does once startup is done (some
# setup waits for it, e.g. micro.cmp's set_vim_settings)
doautocmd <nomodeline> VimEnter

var out: list<string> = []
var failed = 0
var total = 0

execute 'source' fnameescape(test_dir .. '/helpers.vim')
for file in glob(test_dir .. '/test_*.vim', true, true)
  execute 'source' fnameescape(file)
endfor

const filter = $TEST_FILTER
for name in getcompletion('Test_', 'function')->map((_, v) => substitute(v, '()$', '', ''))->sort()
  if filter != '' && name !~ filter
    continue
  endif
  total += 1
  v:errors = []
  try
    if exists('*g:SetUp')
      g:SetUp()
    endif
    call('g:' .. name, [])
  catch
    add(v:errors, $'{v:exception} @ {v:throwpoint}')
  finally
    if exists('*g:TearDown')
      g:TearDown()
    endif
  endtry
  if empty(v:errors)
    out->add($'  ok    {name}')
  else
    failed += 1
    out->add($'  FAIL  {name}')
    out->extend(v:errors->mapnew((_, e) => '        ' .. e))
  endif
endfor

out->add('')
out->add($'{total - failed}/{total} passed')
writefile(out, empty($TEST_OUT) ? test_dir .. '/.result' : $TEST_OUT)
if failed > 0 || total == 0
  cquit!
endif
qall!
