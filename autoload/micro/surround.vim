vim9script noclear
# micro.vim/autoload/micro/surround.vim
# micro.surround: add, delete and replace surroundings (modelled after mini.surround)
#
#   sa{motion}{id}   add surrounding       saiw)  -> (word)    in Visual mode: sa{id}
#   sd{id}           delete surrounding    sd"    -> remove the nearest pair of "
#   sr{old}{new}     replace surrounding   sr)]   -> turn ( ) into [ ]
#   sh{id}           briefly highlight the surrounding
#   All of them can be repeated with .
#
# Surrounding ids:
#   ( [ { <      add with inner spaces: ( x ); delete also removes inner spaces
#   ) ] } >      no spaces: (x)
#   b            delete/replace: nearest of ( [ {; add: same as )
#   q            delete/replace: nearest of ' " `; add: same as "
#   t            HTML/XML tag; asks for the tag name when adding
#   f            function call name(...); asks for the name when adding
#   ?            asks for the left and right strings when adding
#   any other    the same character on both sides, e.g. * _ ' " `
#
# Enable with g:micro.surround = {...}. Options:
#   mappings: false     skip default mappings; map <Plug>(micro-surround-*) yourself
#   n_lines: 20         how many lines up/down to search for a surrounding
#   highlight_ms: 500   how long sh keeps the highlight

if exists('g:loaded_micro_surround') || !has_key(get(g:, 'micro', {}), 'surround')
  finish
endif
g:loaded_micro_surround = 1

# Options for this module: the dict at g:micro.surround
const config: dict<any> = g:micro.surround

const brackets = {
  '(': ['(', ')'], ')': ['(', ')'],
  '[': ['[', ']'], ']': ['[', ']'],
  '{': ['{', '}'], '}': ['{', '}'],
  '<': ['<', '>'], '>': ['<', '>'],
}
const padded = '([{<'

# State for . repeat: ask on the first run, reuse when repeating
var ask = true
var last_add: list<string> = []
var last_find = ''
var last_repl: list<string> = []

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
def Warn(msg: string)
  echohl WarningMsg | echomsg msg | echohl None
enddef

def NLines(): number
  return get(config, 'n_lines', 20)
enddef

# Read one character; return an empty string on <Esc>
def GetId(): string
  const c = getcharstr()
  return c == "\<Esc>" ? '' : c
enddef

# Replace bytes from (l1, c1) to (l2, c2), inclusive, with text
def ReplaceRange(l1: number, c1: number, l2: number, c2: number, text: string)
  const head = strpart(getline(l1), 0, c1 - 1)
  const tail = strpart(getline(l2), c2)
  setline(l1, head .. text .. tail)
  if l2 > l1
    deletebufline('%', l1 + 1, l2)
  endif
enddef

# Position compare: a is before or equal to b
def Le(a: list<number>, b: list<number>): bool
  return a[0] < b[0] || (a[0] == b[0] && a[1] <= b[1])
enddef

# Character at a position (multibyte safe)
def CharAt(lnum: number, col: number): string
  return matchstr(getline(lnum), '\%' .. col .. 'c.')
enddef

# ---------------------------------------------------------------------------
# Left and right strings used when adding
# ---------------------------------------------------------------------------
def Output(id: string): list<string>
  if id == ''
    return []
  elseif has_key(brackets, id)
    const [o, c] = brackets[id]
    return stridx(padded, id) >= 0 ? [o .. ' ', ' ' .. c] : [o, c]
  elseif id ==# 'b'
    return ['(', ')']
  elseif id ==# 'q'
    return ['"', '"']
  elseif id ==# 't'
    const tag = input('Tag name: ')
    if tag == ''
      return []
    endif
    return ['<' .. tag .. '>', '</' .. matchstr(tag, '^\S\+') .. '>']
  elseif id ==# 'f'
    const name = input('Function name: ')
    return name == '' ? [] : [name .. '(', ')']
  elseif id ==# '?'
    const left = input('Left surrounding: ')
    const right = input('Right surrounding: ')
    return left == '' && right == '' ? [] : [left, right]
  endif
  return [id, id]
enddef

# ---------------------------------------------------------------------------
# Find a surrounding: returns {l: [l1, c1, l2, c2], r: [l1, c1, l2, c2]}, or {} if none
# Prefer one that covers the cursor; otherwise the next one after it
# ---------------------------------------------------------------------------
def FindPair(open: string, close: string, pos: list<number>): dict<any>
  const [o, c] = ['\V' .. escape(open, '\'), '\V' .. escape(close, '\')]
  const top = max([1, pos[0] - NLines()])
  const bot = min([line('$'), pos[0] + NLines()])
  const view = winsaveview()
  cursor(pos)

  var op: list<number>
  if CharAt(pos[0], pos[1]) ==# close
    op = searchpairpos(o, '', c, 'bnW', '', top)
  else
    op = searchpairpos(o, '', c, 'bcnW', '', top)
  endif
  if op == [0, 0]
    op = searchpos(o, 'nW', pos[0])
  endif
  if op == [0, 0]
    winrestview(view)
    return {}
  endif
  cursor(op)
  const cp = searchpairpos(o, '', c, 'nW', '', bot)
  winrestview(view)
  if cp == [0, 0]
    return {}
  endif
  return {
    l: [op[0], op[1], op[0], op[1] + len(open) - 1],
    r: [cp[0], cp[1], cp[0], cp[1] + len(close) - 1],
  }
enddef

# Pairs of the same character on the current line (quotes, *, etc.)
def FindSame(ch: string, pos: list<number>): dict<any>
  const line = getline(pos[0])
  var cols: list<number> = []
  var i = stridx(line, ch)
  while i >= 0
    if i == 0 || strpart(line, i - 1, 1) != '\'
      cols->add(i + 1)
    endif
    i = stridx(line, ch, i + len(ch))
  endwhile

  var next: list<number> = []
  var k = 0
  while k + 1 < len(cols)
    const [a, b] = [cols[k], cols[k + 1]]
    if a <= pos[1] && pos[1] <= b + len(ch) - 1
      next = [a, b]
      break
    elseif a > pos[1] && empty(next)
      next = [a, b]
    endif
    k += 2
  endwhile
  if empty(next)
    return {}
  endif
  const n = len(ch) - 1
  return {
    l: [pos[0], next[0], pos[0], next[0] + n],
    r: [pos[0], next[1], pos[0], next[1] + n],
  }
enddef

# HTML/XML tag, using Vim's built-in `at` text object
def FindTag(pos: list<number>): dict<any>
  const view = winsaveview()
  const [vs, ve] = [getpos("'<"), getpos("'>")]
  cursor(pos)
  silent! execute "normal! vat\<Esc>"
  const s = getpos("'<")[1 : 2]
  const e = getpos("'>")[1 : 2]
  var result: dict<any> = {}
  if s != e && CharAt(s[0], s[1]) == '<' && CharAt(e[0], e[1]) == '>'
    cursor(s)
    const gt = searchpos('>', 'nW')
    cursor(e)
    const lt = searchpos('</', 'bnW')
    if gt != [0, 0] && lt != [0, 0] && Le(gt, lt)
      result = {l: [s[0], s[1], gt[0], gt[1]], r: [lt[0], lt[1], e[0], e[1]]}
    endif
  endif
  setpos("'<", vs)
  setpos("'>", ve)
  winrestview(view)
  return result
enddef

# Function call: a name directly before ( )
def FindCall(pos: list<number>): dict<any>
  # On the name: the ( after it, not one around the call
  const paren = matchend(getline(pos[0]), $'\%(\k\|\.\)*\%{pos[1]}c\%(\k\|\.\)\+(')
  var s = FindPair('(', ')', paren > 0 ? [pos[0], paren] : pos)
  if empty(s)
    return {}
  endif
  const before = strpart(getline(s.l[0]), 0, s.l[1] - 1)
  const name = matchstr(before, '\%(\k\|\.\)\+$')
  if name == ''
    return {}
  endif
  s.l[1] -= len(name)
  return s
enddef

# Among candidates, pick the innermost one covering the cursor; otherwise the nearest next one
def Closest(cands: list<dict<any>>, pos: list<number>): dict<any>
  var best: dict<any> = {}
  var best_next: dict<any> = {}
  for s in cands->filter((_, v) => !empty(v))
    const ls = [s.l[0], s.l[1]]
    const re = [s.r[2], s.r[3]]
    if Le(ls, pos) && Le(pos, re)
      if empty(best) || Le([best.l[0], best.l[1]], ls)
        best = s
      endif
    elseif empty(best_next) || Le(ls, [best_next.l[0], best_next.l[1]])
      best_next = s
    endif
  endfor
  return empty(best) ? best_next : best
enddef

def Find(id: string, pos: list<number>): dict<any>
  var s: dict<any> = {}
  if has_key(brackets, id)
    s = FindPair(brackets[id][0], brackets[id][1], pos)
    # ( [ { < also include the inner whitespace
    if !empty(s) && stridx(padded, id) >= 0
      const left_line = getline(s.l[0])
      s.l[3] += len(matchstr(strpart(left_line, s.l[3]), '^\s*'))
      const right_line = getline(s.r[0])
      # On one line, only what the left side has not taken: (   )
      const from = s.l[2] == s.r[0] ? s.l[3] : 0
      s.r[1] -= len(matchstr(strpart(right_line, from, s.r[1] - 1 - from), '\s*$'))
    endif
  elseif id ==# 'b'
    s = Closest([FindPair('(', ')', pos), FindPair('[', ']', pos), FindPair('{', '}', pos)], pos)
  elseif id ==# 'q'
    s = Closest([FindSame("'", pos), FindSame('"', pos), FindSame('`', pos)], pos)
  elseif id ==# 't'
    s = FindTag(pos)
  elseif id ==# 'f'
    s = FindCall(pos)
  elseif id != ''
    s = FindSame(id, pos)
  endif
  return s
enddef

# ---------------------------------------------------------------------------
# Operations
# ---------------------------------------------------------------------------
def AddOp(type: string)
  if ask
    last_add = Output(GetId())
    ask = false
  endif
  if empty(last_add)
    return
  endif
  const [left, right] = last_add
  const [l1, c1] = getpos("'[")[1 : 2]
  const [l2, c2] = getpos("']")[1 : 2]

  if type ==# 'line'
    setline(l2, getline(l2) .. right)
    const first = match(getline(l1), '\S') + 1
    const col = first > 0 ? first : 1
    ReplaceRange(l1, col, l1, col - 1, left)
    cursor(l1, col)
  elseif type ==# 'block'
    for lnum in range(l2, l1, -1)
      const line = getline(lnum)
      const e = min([c2 + len(CharAt(lnum, c2)) - 1, len(line)])
      if c1 <= len(line)
        setline(lnum, strpart(line, 0, c1 - 1) .. left .. strpart(line, c1 - 1, e - c1 + 1) .. right .. strpart(line, e))
      endif
    endfor
    cursor(l1, c1)
  else
    const line2 = getline(l2)
    const e = min([c2 + max([len(CharAt(l2, c2)), 1]) - 1, len(line2)])
    setline(l2, strpart(line2, 0, e) .. right .. strpart(line2, e))
    const line1 = getline(l1)
    setline(l1, strpart(line1, 0, c1 - 1) .. left .. strpart(line1, c1 - 1))
    cursor(l1, c1)
  endif
enddef

def DeleteOp(_: string)
  if ask
    last_find = GetId()
    ask = false
  endif
  if last_find == ''
    return
  endif
  const pos = getpos("'[")[1 : 2]
  const s = Find(last_find, pos)
  if empty(s)
    Warn($'Surrounding "{last_find}" not found')
    return
  endif
  ReplaceRange(s.r[0], s.r[1], s.r[2], s.r[3], '')
  ReplaceRange(s.l[0], s.l[1], s.l[2], s.l[3], '')
  cursor(s.l[0], s.l[1])
enddef

def ReplaceOp(_: string)
  if ask
    last_find = GetId()
    last_repl = last_find == '' ? [] : Output(GetId())
    ask = false
  endif
  if empty(last_repl)
    return
  endif
  const pos = getpos("'[")[1 : 2]
  const s = Find(last_find, pos)
  if empty(s)
    Warn($'Surrounding "{last_find}" not found')
    return
  endif
  ReplaceRange(s.r[0], s.r[1], s.r[2], s.r[3], last_repl[1])
  ReplaceRange(s.l[0], s.l[1], s.l[2], s.l[3], last_repl[0])
  cursor(s.l[0], s.l[1])
enddef

def Highlight()
  const id = GetId()
  if id == ''
    return
  endif
  const s = Find(id, getpos('.')[1 : 2])
  if empty(s)
    Warn($'Surrounding "{id}" not found')
    return
  endif
  var ranges: list<list<number>> = []
  for p in [s.l, s.r]
    if p[0] == p[2]
      ranges->add([p[0], p[1], p[3] - p[1] + 1])
    else
      ranges->add([p[0], p[1], len(getline(p[0])) - p[1] + 1])
      ranges->add([p[2], 1, p[3]])
    endif
  endfor
  const mid = matchaddpos('IncSearch', ranges, 101)
  const win = win_getid()
  timer_start(get(config, 'highlight_ms', 500), (_) => {
    silent! matchdelete(mid, win)
  })
enddef

# Return g@ to enter Operator-pending mode; . repeat skips this, so nothing is asked again
def Operator(Fn: func(string)): string
  ask = true
  &operatorfunc = Fn
  return 'g@'
enddef

# ---------------------------------------------------------------------------
# Mappings
# ---------------------------------------------------------------------------
nnoremap <expr> <Plug>(micro-surround-add)     Operator(AddOp)
xnoremap <expr> <Plug>(micro-surround-add)     Operator(AddOp)
nnoremap <expr> <Plug>(micro-surround-delete)  Operator(DeleteOp) .. 'l'
nnoremap <expr> <Plug>(micro-surround-replace) Operator(ReplaceOp) .. 'l'
nnoremap <Plug>(micro-surround-highlight) <ScriptCmd>Highlight()<CR>

if get(config, 'mappings', true)
  # Make a lone s do nothing (it normally substitutes a character; use cl instead)
  nnoremap s <Nop>
  xnoremap s <Nop>
  nmap sa <Plug>(micro-surround-add)
  xmap sa <Plug>(micro-surround-add)
  nmap sd <Plug>(micro-surround-delete)
  nmap sr <Plug>(micro-surround-replace)
  nmap sh <Plug>(micro-surround-highlight)
endif
