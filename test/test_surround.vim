vim9script
# Tests for autoload/micro/surround.vim

def g:Test_surround_add()
  g:SetBuf(['foo bar'])
  g:Type('saiw)')
  assert_equal('(foo) bar', getline(1))
enddef

def g:Test_surround_add_padded()
  g:SetBuf(['foo bar'])
  g:Type('saiw(')
  assert_equal('( foo ) bar', getline(1))
enddef

def g:Test_surround_add_visual()
  g:SetBuf(['foo bar'])
  g:Type('veesa"')
  assert_equal('"foo bar"', getline(1))
enddef

def g:Test_surround_add_tag()
  g:SetBuf(['foo'])
  g:Type("saiwtdiv class=\"x\"\<CR>")
  assert_equal('<div class="x">foo</div>', getline(1))
enddef

def g:Test_surround_add_function()
  g:SetBuf(['x'])
  g:Type("saiwfprint\<CR>")
  assert_equal('print(x)', getline(1))
enddef

def g:Test_surround_delete()
  g:SetBuf(['a (foo) b'], 1, 5)
  g:Type('sd)')
  assert_equal('a foo b', getline(1))
enddef

def g:Test_surround_delete_padded()
  g:SetBuf(['a ( foo ) b'], 1, 6)
  g:Type('sd(')
  assert_equal('a foo b', getline(1))
enddef

def g:Test_surround_delete_nested_innermost()
  g:SetBuf(['((x))'], 1, 3)
  g:Type('sd)')
  assert_equal('(x)', getline(1))
enddef

def g:Test_surround_delete_quote_alias()
  g:SetBuf(["say 'hi' now"], 1, 6)
  g:Type('sdq')
  assert_equal('say hi now', getline(1))
enddef

def g:Test_surround_delete_tag()
  g:SetBuf(['<b>bold</b>'], 1, 5)
  g:Type('sdt')
  assert_equal('bold', getline(1))
enddef

def g:Test_surround_delete_function()
  g:SetBuf(['print(x)'], 1, 7)
  g:Type('sdf')
  assert_equal('x', getline(1))
enddef

def g:Test_surround_delete_multiline()
  g:SetBuf(['f(', '  x', ')'], 2, 3)
  g:Type('sd)')
  assert_equal(['f', '  x', ''], getline(1, '$'))
enddef

def g:Test_surround_replace()
  g:SetBuf(['(foo)'], 1, 2)
  g:Type('sr)]')
  assert_equal('[foo]', getline(1))
enddef

def g:Test_surround_replace_bracket_alias()
  g:SetBuf(['{foo}'], 1, 2)
  g:Type("srb'")
  assert_equal("'foo'", getline(1))
enddef

def g:Test_surround_not_found_leaves_line()
  g:SetBuf(['foo'])
  silent! g:Type('sd)')
  assert_equal('foo', getline(1))
enddef

def g:Test_surround_dot_repeat()
  g:SetBuf(['a b'])
  g:Type('saiw)W.')
  assert_equal('(a) (b)', getline(1))
enddef

# Only blanks inside: the left and right padding are the same blanks
def g:Test_surround_delete_padded_only_blanks()
  g:SetBuf(['a (   )bcd'], 1, 4)
  g:Type('sd(')
  assert_equal('a bcd', getline(1))
enddef

# An escaped quote is skipped, also after multibyte text
def g:Test_surround_escaped_quote_after_multibyte()
  g:SetBuf(['中文 "a\"b" c'], 1, 9)
  g:Type('sd"')
  assert_equal('中文 a\"b c', getline(1))
enddef

# On the name of a call: that call, not the ( ) around it
def g:Test_surround_delete_function_on_name()
  g:SetBuf(['bar(foo(x))'], 1, 6)
  g:Type('sdf')
  assert_equal('bar(x)', getline(1))
  g:SetBuf(['(a + foo(x))'], 1, 7)
  g:Type('sdf')
  assert_equal('(a + x)', getline(1))
enddef
