vim9script
# Tests for autoload/micro/cmp.vim
#
# LSP: a fake yegappan/lsp server (test/stub) answers from g:fake_lsp,
# right away. Timers (delays, the actions after accepting an item) do not
# run while feedkeys() runs the keys: W (a :sleep) lets them run.

&runtimepath ..= ',' .. expand('<sfile>:p:h') .. '/stub'

def g:FakeServer(): dict<any>
  var s: dict<any> = {
    id: 1, running: true, ready: true,
    isCompletionProvider: true, isCompletionResolveProvider: true,
    isSignatureHelpProvider: true, completionTriggerChars: ['.'],
    caps: {signatureHelpProvider: {triggerCharacters: ['(', ',']}},
  }
  s.getTextDocPosition = (_) => ({textDocument: {uri: 'x'}, position: {line: line('.') - 1, character: col('.') - 1}})
  s.decodePosition = (bnr, pos) => 0
  s.sendNotification = (m, p) => 0
  s.rpc_a = (method: string, params: any, Cb: func): number => {
    g:fake_lsp_requests->add([method, params])
    Cb(s, get(g:fake_lsp, method, null), {})
    return 1
  }
  return s
enddef

def Lsp(answers: dict<any>)
  g:loaded_lsp = true
  g:fake_lsp_on = true
  g:fake_lsp = answers
  g:fake_lsp_requests = []
enddef

def NoLsp()
  g:fake_lsp_on = false
enddef

def Item(label: string, extra: dict<any> = {}): dict<any>
  return {label: label}->extend(extra)
enddef

def Completion(items: list<dict<any>>): dict<any>
  return {'textDocument/completion': {isIncomplete: false, items: items}}
enddef

def W(ms = 20): string
  return $"\<Cmd>sleep {ms}m\<CR>"
enddef

const C = "\<Plug>(micro-cmp-twostep)"

# Keys that store what is shown right now in g:snap: the menu items, and
# the text and text properties of micro.cmp's info/signature window
def Snap(): string
  return "\<Cmd>call g:CmpSnap()\<CR>"
enddef

def g:CmpSnap()
  const popups = popup_list()->filter((_, id) => popup_getoptions(id).zindex == 200)
  const buf = empty(popups) ? 0 : winbufnr(popups[0])
  g:snap = {
    items: complete_info(['items']).items,
    text: buf == 0 ? [] : getbufline(buf, 1, '$'),
    props: buf == 0 ? [] : prop_list(1, {bufnr: buf}),
  }
enddef

def Windows(): list<number>
  return popup_list()->filter((_, id) => popup_getoptions(id).zindex == 200)
enddef

def g:Test_cmp_lsp_items_prefix_sorted()
  Lsp(Completion([Item('GeneratorExit'), Item('greet', {sortText: 'b'}), Item('grep', {sortText: 'a'})]))
  g:SetBuf(['gre'])
  g:Type($"A{C}" .. "\<Tab>\<C-y>\<Esc>")
  assert_equal('grep', getline(1))
  NoLsp()
enddef

def g:Test_cmp_lsp_menu_fields()
  Lsp(Completion([Item('foo', {kind: 3, labelDetails: {detail: '(x)', description: 'mod'}})]))
  g:SetBuf(['f'])
  g:Type($"A{C}" .. Snap() .. "\<C-e>\<Esc>")
  const items = g:snap.items
  assert_equal(1, len(items))
  assert_equal(['foo(x)', 'Function', 'mod'], [items[0].abbr, items[0].kind, items[0].menu])
  NoLsp()
enddef

def g:Test_cmp_fallback_without_lsp()
  NoLsp()
  g:SetBuf(['foobar', 'fo'], 2)
  g:Type($"A{C}" .. "\<Tab>\<C-y>\<Esc>")
  assert_equal('foobar', getline(2))
enddef

def g:Test_cmp_fallback_when_lsp_empty()
  Lsp(Completion([]))
  g:SetBuf(['foobar', 'fo'], 2)
  g:Type($"A{C}" .. "\<Tab>\<C-y>\<Esc>")
  assert_equal('foobar', getline(2))
  NoLsp()
enddef

def g:Test_cmp_force_fallback()
  Lsp(Completion([Item('fox')]))
  g:SetBuf(['foobar', 'fo'], 2)
  g:Type("A\<Plug>(micro-cmp-fallback)" .. "\<Tab>\<C-y>\<Esc>")
  assert_equal('foobar', getline(2))
  NoLsp()
enddef

def g:Test_cmp_cr_without_selection_is_newline()
  Lsp(Completion([Item('foobar')]))
  g:SetBuf(['foo'])
  g:Type($"A{C}" .. "\<CR>x\<Esc>")
  assert_equal(['foo', 'x'], getline(1, '$'))
  NoLsp()
enddef

def g:Test_cmp_tab_without_menu()
  g:Type("i\<Tab>x\<Esc>")
  assert_equal("\tx", getline(1))
enddef

def g:Test_cmp_snippet_fields()
  Lsp(Completion([Item('printf', {insertTextFormat: 2, insertText: 'printf(${1:fmt}, $2)$0'})]))
  g:SetBuf(['pri'])
  g:Type($"A{C}" .. "\<Tab>\<C-y>" .. W() .. "x\<Tab>y\<Tab>z\<Esc>")
  assert_equal('printf(x, y)z', getline(1))
  NoLsp()
enddef

def g:Test_cmp_snippet_marked_and_info()
  Lsp(Completion([Item('f', {insertTextFormat: 2, insertText: 'f($1)'}), Item('fa', {insertTextFormat: 2, insertText: 'fa'})]))
  g:SetBuf(['f'])
  g:Type($"A{C}" .. Snap() .. "\<C-e>\<Esc>")
  const items = g:snap.items
  assert_equal(['S', ''], items->mapnew((_, v) => v.menu))
  assert_equal('f($1)', items[0].info)
  NoLsp()
enddef

def g:Test_cmp_snippet_typed_key_removed()
  # The key that ended completion is dropped, as in mini.completion
  Lsp(Completion([Item('foo', {insertTextFormat: 2, insertText: 'foo($1)'})]))
  g:SetBuf(['fo'])
  g:Type($"A{C}" .. "\<Tab>(" .. W() .. "1\<Tab>;\<Esc>")
  assert_equal('foo(1);', getline(1))
  NoLsp()
enddef

def g:Test_cmp_snippet_text_edit_range()
  # The server replaces "x.fo" from its "." on
  const te = {range: {start: {line: 0, character: 1}, end: {line: 0, character: 4}}, newText: '.foo($1)'}
  Lsp(Completion([Item('foo', {insertTextFormat: 2, filterText: '.foo', textEdit: te})]))
  g:SetBuf(['x.fo'])
  g:Type($"A{C}" .. "\<Tab>\<C-y>" .. W() .. "1\<Esc>")
  assert_equal('x.foo(1)', getline(1))
  NoLsp()
enddef

def g:Test_cmp_snippet_multiline_indent()
  Lsp(Completion([Item('if', {insertTextFormat: 2, insertText: "if ${1:cond} {\n\t$0\n}"})]))
  setlocal expandtab shiftwidth=4
  g:SetBuf(['  if'])
  g:Type($"A{C}" .. "\<Tab>\<C-y>" .. W() .. "x\<Tab>y\<Esc>")
  assert_equal(['  if x {', '      y', '  }'], getline(1, '$'))
  NoLsp()
enddef

def g:Test_cmp_snippet_keep_default_and_go_back()
  Lsp(Completion([Item('f', {insertTextFormat: 2, insertText: 'f(${1:a}, ${2:b})'})]))
  g:SetBuf(['x = f'])
  g:Type($"A{C}" .. "\<Tab>\<C-y>" .. W() .. "\<Tab>\<S-Tab>c\<Tab>\<Tab>;\<Esc>")
  assert_equal('x = f(c, b);', getline(1))
  NoLsp()
enddef

def g:Test_cmp_snippet_choice_escape_nested()
  Lsp(Completion([Item('g', {insertTextFormat: 2, insertText: 'g(${1|one,two|}, \$x, ${2:k${3:v}})'})]))
  g:SetBuf(['g'])
  g:Type($"A{C}" .. "\<Tab>\<C-y>" .. W() .. "\<Tab>\<Tab>w\<Esc>")
  assert_equal('g(one, $x, kw)', getline(1))
  NoLsp()
enddef

def g:Test_cmp_additional_text_edits_and_command()
  const edit = {range: {start: {line: 0, character: 0}, end: {line: 0, character: 0}}, newText: "import os\n"}
  Lsp(Completion([Item('path', {additionalTextEdits: [edit], command: {command: 'x'}})]))
  g:fake_lsp_command = {}
  g:SetBuf(['p'])
  g:Type($"A{C}" .. "\<Tab>\<C-y>" .. W() .. "()\<Esc>")
  assert_equal(['import os', 'path()'], getline(1, '$'))
  assert_equal({command: 'x'}, g:fake_lsp_command)
  NoLsp()
enddef

def g:Test_cmp_info_window_resolves()
  Lsp(Completion([Item('foo')])->extend({'completionItem/resolve': Item('foo', {detail: 'int foo()', documentation: {kind: 'markdown', value: 'Does foo.'}})}))
  g:SetBuf(['f'])
  g:Type($"A{C}" .. "\<Tab>" .. W(200) .. Snap() .. "\<C-e>\<Esc>")
  assert_equal(['int foo()', '', 'Does foo.'], g:snap.text)
  assert_equal('completionItem/resolve', g:fake_lsp_requests[-1][0])
  assert_equal([], Windows())
  NoLsp()
enddef

def g:Test_cmp_signature_window()
  const sig = {signatures: [{label: 'f(a, b)', parameters: [{label: 'a'}, {label: [5, 6]}]}], activeParameter: 1}
  Lsp({'textDocument/signatureHelp': sig})
  g:SetBuf(['f'])
  # CursorMovedI waits for an empty typeahead: trigger it here
  g:Type("A(\<Cmd>doautocmd CursorMovedI\<CR>" .. W(200) .. Snap() .. "\<Esc>")
  assert_equal(['f(a, b)'], g:snap.text)
  assert_equal(1, len(g:snap.props))
  assert_equal([6, 1], [g:snap.props[0].col, g:snap.props[0].length])
  assert_equal([], Windows())
  NoLsp()
enddef

def g:Test_cmp_disable()
  b:microcmp_disable = true
  Lsp(Completion([Item('foobar')]))
  g:SetBuf(['foo'])
  g:Type($"A{C}x\<Esc>")
  assert_equal('foox', getline(1))
  unlet b:microcmp_disable
  NoLsp()
enddef

def g:Test_cmp_scroll_info_window()
  const doc = range(1, 60)->mapnew((_, i) => 'line ' .. i)->join("\n")
  Lsp(Completion([Item('foo', {documentation: doc})]))
  b:microcmp_config = {window: {info: {height: 10}}}
  g:SetBuf(['f'])
  g:Type($"A{C}" .. "\<Tab>" .. W(200) .. "\<C-f>\<Cmd>g:first = popup_getpos(g:CmpWindows()[0]).firstline\<CR>\<C-e>\<Esc>")
  assert_equal(11, g:first)
  unlet b:microcmp_config
  NoLsp()
enddef

def g:CmpWindows(): list<number>
  return Windows()
enddef

def g:Test_cmp_kind_priority_and_fuzzy()
  Lsp(Completion([Item('fbar', {kind: 1}), Item('foobar', {kind: 6}), Item('fob', {kind: 15})]))
  b:microcmp_config = {lsp_completion: {filtersort: 'fuzzy', kind_priority: {Text: -1, Variable: 1}}}
  g:SetBuf(['fb'])
  g:Type($"A{C}" .. Snap() .. "\<C-e>\<Esc>")
  assert_equal(['fob', 'foobar'], g:snap.items->mapnew((_, v) => v.word))
  unlet b:microcmp_config
  NoLsp()
enddef

def g:Test_cmp_no_border_by_default()
  Lsp(Completion([Item('foo', {documentation: 'doc'})]))
  g:SetBuf(['f'])
  g:Type($"A{C}" .. "\<Tab>" .. W(200) .. "\<Cmd>g:border = get(popup_getoptions(g:CmpWindows()[0]), 'border', [0, 0, 0, 0])\<CR>\<C-e>\<Esc>")
  assert_equal([0, 0, 0, 0], g:border)
  NoLsp()
enddef

def g:Test_cmp_snippet_field_not_in_registers()
  Lsp(Completion([Item('f', {insertTextFormat: 2, insertText: 'f(${1:abc}, ${2:d})'})]))
  g:SetBuf(['f'])
  @" = 'keep'
  @- = 'keep-'
  # A global Select mode map of the user does not get in the way
  smap q <Nop>
  g:Type($"A{C}" .. "\<Tab>\<C-y>" .. W() .. "(\<Tab>\<BS>y\<Tab>\<Esc>")
  assert_equal('f((), y)', getline(1))
  assert_equal(['keep', 'keep-'], [@", @-])
  # The Select mode maps are gone with the snippet
  g:Type("\<Cmd>sleep 10m\<CR>")
  assert_equal('', maparg('a', 's'))
  assert_equal('<Nop>', maparg('q', 's'))
  sunmap q
  NoLsp()
enddef

def g:Test_cmp_kind_icons()
  Lsp(Completion([Item('foo', {kind: 3, labelDetails: {detail: '(x)'}}), Item('fx', {kind: 99})]))
  b:microcmp_config = {lsp_completion: {kind_icons: {Function: 'F'}}}
  g:SetBuf(['f'])
  g:Type($"A{C}" .. Snap() .. "\<C-e>\<Esc>")
  const items = g:snap.items->mapnew((_, v) => [v.abbr, v.kind])
  if exists('+completeitemalign')
    assert_equal([['foo(x)', 'F'], ['fx', 'Unknown']], items)
  else
    # Older Vim: the icon goes in front of the label
    assert_equal([['F foo(x)', ''], ['fx', '']], items)
  endif
  unlet b:microcmp_config
  NoLsp()
enddef

# Edits above and below the item: it is moved by those above
def g:Test_cmp_additional_text_edits_above_and_below()
  const Edit = (line: number, text: string) => ({newText: text,
    range: {start: {line: line, character: 0}, end: {line: line, character: 0}}})
  Lsp(Completion([Item('name', {additionalTextEdits: [Edit(0, "import name\n"), Edit(2, "tail\n")]})]))
  g:SetBuf(['top', 'na', 'end'], 2)
  g:Type($"A{C}\<Tab>\<C-y>" .. W() .. "X\<Esc>")
  assert_equal(['import name', 'top', 'nameX', 'tail', 'end'], getline(1, '$'))
  NoLsp()
enddef
