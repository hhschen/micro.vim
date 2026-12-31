vim9script
# Tests for autoload/micro/pairs.vim

def g:Test_pairs_open_inserts_pair()
  g:Type("i(x\<Esc>")
  assert_equal('(x)', getline(1))
  g:SetBuf([''])
  g:Type("i[{x\<Esc>")
  assert_equal('[{x}]', getline(1))
enddef

def g:Test_pairs_close_jumps_over()
  g:Type("i(x)y\<Esc>")
  assert_equal('(x)y', getline(1))
enddef

def g:Test_pairs_close_without_pair_inserts()
  g:Type("ix)\<Esc>")
  assert_equal('x)', getline(1))
enddef

def g:Test_pairs_quotes()
  g:Type("i\"x\"y\<Esc>")
  assert_equal('"x"y', getline(1))
enddef

def g:Test_pairs_no_quote_after_letter()
  g:SetBuf(['don'])
  g:Type("A'\<Esc>")
  assert_equal("don'", getline(1))
enddef

def g:Test_pairs_no_pair_after_backslash()
  g:SetBuf(['\'])
  g:Type("A(\<Esc>")
  assert_equal('\(', getline(1))
enddef

def g:Test_pairs_bs_deletes_empty_pair()
  g:Type("ia(\<BS>b\<Esc>")
  assert_equal('ab', getline(1))
enddef

def g:Test_pairs_cr_opens_line_between()
  g:Type("i{\<CR>x\<Esc>")
  assert_equal(['{', 'x', '}'], getline(1, '$')->map((_, l) => trim(l)))
enddef

def g:Test_pairs_disable()
  b:micropairs_disable = true
  g:Type("i(x\<Esc>")
  assert_equal('(x', getline(1))
  unlet b:micropairs_disable
enddef

# After a backslash the closing character is text, not the end of the pair
def g:Test_pairs_no_jump_after_backslash()
  g:SetBuf(['"a\"'], 1, 4)
  g:Type("i\"\<Esc>")
  assert_equal('"a\""', getline(1))
  g:SetBuf(['(a\)'], 1, 4)
  g:Type("i)\<Esc>")
  assert_equal('(a\))', getline(1))
enddef
