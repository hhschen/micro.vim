vim9script
# Shared setup for the tests: every test starts in a fresh, empty buffer.

def g:SetUp()
  enew!
  setlocal buftype=nofile
enddef

def g:TearDown()
  bwipe!
enddef

# Fill the buffer with lines and put the cursor at (lnum, col)
def g:SetBuf(lines: list<string>, lnum = 1, col = 1)
  setline(1, lines)
  cursor(lnum, col)
enddef

# Type keys as if the user typed them (mappings apply).
# Note: Vim inserts a run of plain characters from typeahead in one go, so
# an <expr> mapping in the middle of a run does not yet see the characters
# before it. Put the text before the cursor with SetBuf() and type only the
# key under test, e.g. SetBuf(['don']) then Type("A'").
def g:Type(keys: string)
  feedkeys(keys, 'xt')
enddef
