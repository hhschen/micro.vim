vim9script noclear
# micro.vim/autoload/micro/cmp.vim
# micro.cmp: completion and signature help (modelled after mini.completion)
#
# Two-stage completion, as in mini.completion: after a short pause in typing,
# ask the LSP servers of the buffer for completion items; if there are none
# (or no server), run the fallback action, keyword completion <C-n> by
# default. The menu is Vim's own popup menu and Vim's own matching.
#
# micro.cmp is not an LSP client: it sends its requests through the servers
# that yegappan/lsp runs. Without yegappan/lsp only the fallback is used.
#
#   typing       completion menu after delay.completion ms, right away after
#                a trigger character of the server ("." ...)
#   item         its documentation in an info window after delay.info ms
#                (completionItem/resolve)
#   ( ,          signature help after delay.signature ms, active parameter
#                highlighted; updated as you type, closed on leaving Insert
#   <C-Space>    force two-stage completion     <A-Space>  force fallback
#   <C-f> <C-b>  scroll the info/signature window
#   <Tab> <S-Tab> next/previous item; in a snippet, next/previous field
#   <CR>         accept the selected item (micro.pairs' <CR> does the same)
#
# Accepting an LSP item also applies its additionalTextEdits (auto-imports)
# and command, and inserts a snippet item as a snippet ($1, ${1:x},
# ${1|a,b|}, $0), whose fields <Tab>/<S-Tab> jump between.
#
# With yegappan/lsp, turn off what micro.cmp does instead:
#   LspOptionsSet({autoComplete: false, omniComplete: false,
#                  showSignature: false, snippetSupport: true})
#
# Enable with g:micro.cmp = {...}; b:microcmp_config overrides it for one
# buffer. See :help micro-cmp for the options. Turn off at runtime with
# g:microcmp_disable = true (b:microcmp_disable for one buffer).

if exists('g:loaded_micro_cmp') || !has_key(get(g:, 'micro', {}), 'cmp')
  finish
endif
g:loaded_micro_cmp = 1

const defaults: dict<any> = {
  # Delay (debounce, in ms) before each automatic action
  delay: {completion: 100, info: 100, signature: 50},
  # Info and signature windows: maximum size; border: false (none), true
  # or a list of 'borderchars'
  window: {
    info: {height: 25, width: 80, border: false},
    signature: {height: 25, width: 80, border: false},
  },
  lsp_completion: {
    # 'completefunc' or 'omnifunc': the option micro.cmp sets to its LSP
    # complete function (so <C-x><C-u> or <C-x><C-o> also uses it)
    source_func: 'completefunc',
    # Set that option on every BufEnter
    auto_setup: true,
    # Funcref(items, base): list of LSP items, replaces the processing below
    process_items: null,
    # Default processing: 'prefix', 'fuzzy' or 'none' ('' = 'fuzzy' when
    # 'completeopt' has "fuzzy", else 'prefix'), and kind priorities like
    # {Text: -1, Snippet: 99} (negative: drop, missing: 100)
    filtersort: '',
    kind_priority: {},
    # Kind names to icons shown in place of the name, like {Function: 'f'},
    # or 'nerd' for Nerd Font codicons ({} = the names)
    kind_icons: {},
    # Funcref(body): insert a snippet at the cursor (default: micro.cmp's)
    snippet_insert: null,
  },
  # Keys (like '<C-n>' or '<C-x><C-l>') or a Funcref, run in Insert mode
  fallback_action: '<C-n>',
  # '' skips a mapping
  mappings: {
    force_twostep: '<C-Space>',
    force_fallback: '<A-Space>',
    scroll_down: '<C-f>',
    scroll_up: '<C-b>',
    next: '<Tab>',
    prev: '<S-Tab>',
    accept: '<CR>',
  },
  # Set 'completeopt', 'shortmess' and 'complete' when not set before
  set_vim_settings: true,
}

def DeepExtend(a: dict<any>, b: dict<any>): dict<any>
  var res = copy(a)
  for [k, v] in items(b)
    res[k] = type(v) == v:t_dict && type(get(a, k)) == v:t_dict ? DeepExtend(a[k], v) : v
  endfor
  return res
enddef

var config: dict<any> = DeepExtend(defaults, g:micro.cmp)

def GetConfig(): dict<any>
  var local = get(b:, 'microcmp_config', {})
  return empty(local) ? config : DeepExtend(config, local)
enddef

def Disabled(): bool
  return get(g:, 'microcmp_disable', false) || get(b:, 'microcmp_disable', false)
enddef

# '<C-n>' -> the key itself
def Keys(s: string): string
  return substitute(s, '<[^<>]\+>', (m) => eval('"\' .. m[0] .. '"'), 'g')
enddef

# Like Neovim's was_set: true when the option was set by the user. A set in
# Vim's own runtime files (defaults.vim, a system vimrc) does not count.
def UserSet(name: string): bool
  var m = matchlist(execute('verbose set ' .. name .. '?'), 'Last set from \(.\{-}\)\%( line \d\+\)\=\%(\n\|$\)')
  if empty(m)
    return false
  endif
  var file = resolve(fnamemodify(expand(m[1]), ':p'))
  for dir in [$VIMRUNTIME, $VIM]
    var d = resolve(fnamemodify(dir, ':p'))
    if dir != '' && stridx(file, d) == 0
      return false
    endif
  endfor
  return true
enddef

def SetVimSettings()
  if !UserSet('completeopt')
    &completeopt = 'menuone,noselect'
  endif
  if !UserSet('shortmess')
    set shortmess+=c
  endif
  # Icons read best first: icon, label, details
  if exists('+completeitemalign') && !empty(config.lsp_completion.kind_icons) && !UserSet('completeitemalign')
    # (execute: the option name fails to compile in older Vim)
    execute 'set completeitemalign=kind,abbr,menu'
  endif
  # 't' (tags) makes <C-n> visibly slow
  if !UserSet('complete') && type(config.fallback_action) == v:t_string && config.fallback_action ==# '<C-n>'
    set complete-=t
  endif
enddef
if config.set_vim_settings
  # Not before VimEnter: ':set {option}?' (in UserSet) before the terminal
  # is set up moves the cursor of the main screen to its last line, and the
  # shell prompt shows there after Vim exits
  if v:vim_did_enter
    SetVimSettings()
  else
    autocmd VimEnter * ++once SetVimSettings()
  endif
endif

highlight default link MicroCmpActiveParameter PmenuSel
highlight default MicroCmpDeprecated term=strikethrough cterm=strikethrough gui=strikethrough
highlight default link MicroCmpInfoBorderOutdated WarningMsg
highlight default link MicroCmpSnippet Underlined
# Kind icons (only where 'completeitemalign' exists): MicroCmpKind<Kind>
for [k, group] in items({Text: 'String', Method: 'Function', Function: 'Function',
    Constructor: 'Function', Field: 'Identifier', Variable: 'Identifier',
    Class: 'Type', Interface: 'Type', Module: 'Include', Property: 'Identifier',
    Unit: 'Number', Value: 'Number', Enum: 'Type', Keyword: 'Keyword',
    Snippet: 'Special', Color: 'Special', File: 'Directory', Reference: 'Special',
    Folder: 'Directory', EnumMember: 'Constant', Constant: 'Constant',
    Struct: 'Structure', Event: 'Special', Operator: 'Operator',
    TypeParameter: 'Type', Unknown: 'Pmenu'})
  execute $'highlight default link MicroCmpKind{k} {group}'
endfor
for [name, opts] in items({
    MicroCmpActiveParameter: {highlight: 'MicroCmpActiveParameter'},
    MicroCmpStop: {highlight: 'MicroCmpSnippet'},
    # Grows with text typed at it: the key that ended completion
    MicroCmpTrack: {start_incl: true, end_incl: true},
  })
  if empty(prop_type_get(name))
    prop_type_add(name, opts)
  endif
endfor

# ---------------------------------------------------------------------------
# State (as in mini.completion)
# ---------------------------------------------------------------------------
# lsp.status: '' | 'sent' | 'received' | 'done' | 'canceled'
def NewLsp(): dict<any>
  return {id: 0, status: '', result: {}, reqs: []}
enddef

var completion: dict<any> = {
  fallback: true, force: false, source: '', text_changed_id: 0, timer: 0,
  lsp: NewLsp()->extend({is_incomplete: false, resolved: {}, context: {}}),
  init_base: {},
}
var info: dict<any> = {id: 0, timer: 0, winid: 0, event: {}, lsp: NewLsp()}
var signature: dict<any> = {text: '', timer: 0, winid: 0, lsp: NewLsp()}
var text_changed_id = 0

const sid = expand('<SID>')
const lsp_func = sid .. 'CompleteFunc'
const kind_names = ['', 'Text', 'Method', 'Function', 'Constructor', 'Field',
  'Variable', 'Class', 'Interface', 'Module', 'Property', 'Unit', 'Value',
  'Enum', 'Keyword', 'Snippet', 'Color', 'File', 'Reference', 'Folder',
  'EnumMember', 'Constant', 'Struct', 'Event', 'Operator', 'TypeParameter']
# Nerd Font codicons for kind_icons: 'nerd'
const nerd_icons = {
  Text: "\uea93", Method: "\uea8c", Function: "\uea8c", Constructor: "\uea8c",
  Field: "\ueb5f", Variable: "\uea88", Class: "\ueb5b", Interface: "\ueb61",
  Module: "\uea8b", Property: "\ueb65", Unit: "\uea96", Value: "\uea95",
  Enum: "\uea95", Keyword: "\ueb62", Snippet: "\ueb66", Color: "\ueb5c",
  File: "\ueb60", Reference: "\ueb36", Folder: "\uea83", EnumMember: "\ueb5e",
  Constant: "\ueb5d", Struct: "\uea91", Event: "\uea86", Operator: "\ueb64",
  TypeParameter: "\uea92"}

def StopTimer(cache: dict<any>)
  if cache.timer != 0
    timer_stop(cache.timer)
    cache.timer = 0
  endif
enddef

def StartTimer(cache: dict<any>, ms: number, F: func)
  StopTimer(cache)
  cache.timer = timer_start(ms, (_) => {
    cache.timer = 0
    F()
  })
enddef

# ---------------------------------------------------------------------------
# LSP, through yegappan/lsp's servers
# ---------------------------------------------------------------------------
const capability = {completion: 'isCompletionProvider', signature: 'isSignatureHelpProvider'}

def Servers(kind = ''): list<dict<any>>
  if !get(g:, 'loaded_lsp', false)
    return []
  endif
  var res: list<dict<any>> = []
  try
    for s in call('lsp#buffer#CurbufGetServers', [])
      if get(s, 'running', false) && get(s, 'ready', false)
          && (kind == '' || get(s, capability[kind], false))
        res->add(s)
      endif
    endfor
  catch
  endtry
  return res
enddef

def TriggerChars(s: dict<any>, kind: string): list<any>
  if kind == 'completion'
    return get(s, 'completionTriggerChars', [])
  endif
  var p = get(get(s, 'caps', {}), 'signatureHelpProvider', {})
  return type(p) == v:t_dict ? get(p, 'triggerCharacters', []) : []
enddef

def IsTrigger(char: string, kind: string): bool
  if char == ''
    return false
  endif
  for s in Servers(kind)
    if index(TriggerChars(s, kind), char) >= 0
      return true
    endif
  endfor
  return false
enddef

def CancelLsp(caches: list<dict<any>>)
  for c in caches
    if c.lsp.status ==# 'sent'
      for [s, rid] in c.lsp.reqs
        try
          s.sendNotification('$/cancelRequest', {id: rid})
        catch
        endtry
      endfor
    endif
    if c.lsp.status ==# 'sent' || c.lsp.status ==# 'received'
      c.lsp.status = 'canceled'
    endif
    c.lsp.result = {}
    c.lsp.reqs = []
  endfor
enddef

# Send "method" to every server; Done() runs once all have answered.
# cache.lsp.result: {server id: {server, result, error}}
def Request(cache: dict<any>, servers: list<dict<any>>, method: string, Params: func(dict<any>): any, Done: func())
  cache.lsp.id += 1
  var id = cache.lsp.id
  cache.lsp.status = 'sent'
  cache.lsp.reqs = []
  var results: dict<any> = {}
  var Finish = () => {
    if cache.lsp.id == id && cache.lsp.status ==# 'sent' && len(results) == len(servers)
      cache.lsp.status = 'received'
      cache.lsp.result = results
      Done()
    endif
  }
  try
    listener_flush()
  catch
  endtry
  for s in servers
    var key = string(get(s, 'id', len(results)))
    var rid = -1
    try
      rid = s.rpc_a(method, Params(s), (srv: dict<any>, result: any, err: any = {}) => {
        if cache.lsp.id == id
          results[key] = {server: s, result: result, error: err}
          Finish()
        endif
      })
    catch
    endtry
    if rid < 0
      results[key] = {server: s, result: null, error: {message: 'not sent'}}
    elseif !has_key(results, key)
      cache.lsp.reqs->add([s, rid])
    endif
  endfor
  Finish()
enddef

# A decoded LSP position -> [lnum, byte col (0-based)]
def DecodePos(s: dict<any>, pos: dict<any>): list<number>
  var p = copy(pos)
  try
    s.decodePosition(bufnr(), p)
  catch
  endtry
  var lnum = p.line + 1
  var text = getline(lnum)
  var b = byteidx(text, p.character)
  return [lnum, b < 0 ? len(text) : b]
enddef

# ---------------------------------------------------------------------------
# Completion
# ---------------------------------------------------------------------------
def AutoCompletion()
  if Disabled()
    return
  endif
  StopTimer(completion)
  var char = v:char
  var is_incomplete = completion.lsp.is_incomplete
  var is_trigger = IsTrigger(char, 'completion')
  var force = is_trigger || is_incomplete
  if force
    StopCompletion(false, is_incomplete)
  elseif pumvisible()
    # Vim narrows the menu itself
    StopCompletion(true, false, true)
    return
  elseif char !~ '\k'
    StopCompletion(false)
    return
  endif

  completion.fallback = !force
  completion.force = force
  completion.text_changed_id = text_changed_id + 1
  # The LSP menu was closed by typing: no new request, use the fallback
  if completion.source ==# 'lsp'
    TriggerFallback()
    return
  endif

  # CompletionTriggerKind: 1 Invoked, 2 TriggerCharacter, 3 Incomplete
  completion.lsp.context = is_trigger ? {triggerKind: 2, triggerCharacter: char}
    : {triggerKind: is_incomplete ? 3 : 1}
  var ms = is_incomplete ? 0 : GetConfig().delay.completion
  StartTimer(completion, ms, TriggerTwostep)
enddef

def TriggerTwostep()
  var allow = mode() ==# 'i'
    && (completion.force || completion.text_changed_id == text_changed_id)
  if !allow
    return
  endif
  if !empty(Servers('completion')) && HasLspCompletion()
    TriggerLsp()
  elseif completion.fallback
    TriggerFallback()
  endif
enddef

def HasLspCompletion(): bool
  return getbufvar('', '&' .. GetConfig().lsp_completion.source_func) ==# lsp_func
enddef

def TriggerLsp()
  if mode() !=# 'i' || (pumvisible() && !completion.force)
    return
  endif
  if completion.lsp.status !=# 'received'
    MakeCompletionRequest()
    return
  endif
  var source = GetConfig().lsp_completion.source_func
  feedkeys(source ==# 'omnifunc' ? "\<C-x>\<C-o>" : "\<C-x>\<C-u>", 'ni')
enddef

def TriggerFallback()
  if (pumvisible() && !completion.force) || mode() !=# 'i'
    return
  endif
  completion.source = 'fallback'
  var Action = GetConfig().fallback_action
  if type(Action) == v:t_func
    Action()
  elseif type(Action) == v:t_string && Action != ''
    # <C-g><C-g> leaves any CTRL-X mode first (as in mini.completion). The
    # second <C-g> is an unknown key and rings the bell unless 'belloff'
    # has "ctrlg" (Neovim's default is "all"): turn that off meanwhile.
    feedkeys($"\<Cmd>call {sid}BellOff(1)\<CR>\<C-g>\<C-g>"
      .. $"\<Cmd>call {sid}BellOff(0)\<CR>" .. Keys(Action), 'ni')
  endif
enddef

var saved_belloff: any = null
def BellOff(on: number)
  if on
    saved_belloff = &belloff
    if &belloff !~ 'all\|ctrlg'
      &belloff = &belloff == '' ? 'ctrlg' : &belloff .. ',ctrlg'
    endif
  elseif type(saved_belloff) == v:t_string
    &belloff = saved_belloff
    saved_belloff = null
  endif
enddef

def StopCompletion(keep_source = false, keep_incomplete = false, keep_resolved = false)
  StopTimer(completion)
  CancelLsp([completion])
  completion.lsp.context = {}
  completion.fallback = true
  completion.force = false
  if !keep_source
    completion.source = ''
  endif
  if !keep_incomplete
    completion.lsp.is_incomplete = false
  endif
  if !keep_resolved
    completion.lsp.resolved = {}
  endif
enddef

def MakeCompletionRequest()
  var context = empty(completion.lsp.context) ? {triggerKind: 1} : completion.lsp.context
  Request(completion, Servers('completion'), 'textDocument/completion',
    (s) => s.getTextDocPosition(false)->extend({context: context}),
    TriggerLsp)
enddef

# The complete function ('completefunc' or 'omnifunc'). As in
# mini.completion: the first call sends the request and cancels (-3); the
# answer calls it again with the items.
def CompleteFunc(findstart: number, base: string): any
  if empty(Servers('completion')) || completion.lsp.status ==# 'sent'
    return findstart ? -3 : []
  endif
  if completion.lsp.status !=# 'received'
    MakeCompletionRequest()
    return findstart ? -3 : []
  endif

  if findstart
    var [lnum, col] = CompletionStart()
    completion.init_base = {lnum: lnum, col: col, length: max([col('.') - 1 - col, 0])}
    return col
  endif

  var is_incomplete = false
  var all: list<any> = []
  for r in values(completion.lsp.result)
    var resp = r.result
    if !empty(r.error) || (type(resp) != v:t_dict && type(resp) != v:t_list)
      continue
    endif
    var list = type(resp) == v:t_dict ? get(resp, 'items', []) : resp
    if type(resp) == v:t_dict
      is_incomplete = is_incomplete || get(resp, 'isIncomplete', false) == true
      list = ApplyItemDefaults(list, get(resp, 'itemDefaults', {}))
    endif
    for item in list
      all->add(extend(item, {server_id: get(r.server, 'id', 0)}))
    endfor
  endfor

  var lc = GetConfig().lsp_completion
  if type(lc.process_items) == v:t_func
    all = lc.process_items(all, base)
  else
    all = DefaultProcessItems(all, base, lc)
  endif
  var candidates = ToCompleteItems(all)
  completion.lsp.status = 'done'
  completion.lsp.is_incomplete = is_incomplete

  if empty(candidates) && completion.fallback
    TriggerFallback()
    return []
  endif
  completion.source = 'lsp'
  return candidates
enddef

# Start of the text to complete: from the server's edit range if it has one
def CompletionStart(): list<number>
  for r in values(completion.lsp.result)
    var range = EditRange(r.result)
    if !empty(range) && range.start.line == line('.') - 1
      return DecodePos(r.server, range.start)
    endif
  endfor
  var text = strpart(getline('.'), 0, col('.') - 1)
  return [line('.'), match(text, '\k*$')]
enddef

def EditRange(resp: any): dict<any>
  if type(resp) != v:t_dict && type(resp) != v:t_list
    return {}
  endif
  if type(resp) == v:t_dict
    var er = get(get(resp, 'itemDefaults', {}), 'editRange', {})
    if type(er) == v:t_dict && !empty(er)
      return get(er, 'insert', er)
    endif
  endif
  for item in type(resp) == v:t_dict ? get(resp, 'items', []) : resp
    var te = get(item, 'textEdit', {})
    if type(te) == v:t_dict && !empty(te)
      return get(te, 'range', get(te, 'insert', {}))
    endif
  endfor
  return {}
enddef

def ApplyItemDefaults(list_: list<any>, defs: any): list<any>
  if type(defs) != v:t_dict || empty(defs)
    return list_
  endif
  var er = get(defs, 'editRange', null)
  for item in list_
    for k in ['commitCharacters', 'data', 'insertTextFormat', 'insertTextMode']
      if !has_key(item, k) && has_key(defs, k)
        item[k] = defs[k]
      endif
    endfor
    if type(er) == v:t_dict
      var te = get(item, 'textEdit', {})
      te.newText = get(te, 'newText', get(item, 'textEditText', item.label))
      if has_key(er, 'start')
        te.range = get(te, 'range', er)
      else
        te.insert = get(te, 'insert', er.insert)
        te.replace = get(te, 'replace', er.replace)
      endif
      item.textEdit = te
    endif
  endfor
  return list_
enddef

def FilterWord(item: dict<any>): string
  var f = get(item, 'filterText', '')
  return type(f) == v:t_string && f != '' ? f : item.label
enddef

def SortKey(item: dict<any>): string
  var s = get(item, 'sortText', '')
  return type(s) == v:t_string && s != '' ? s : item.label
enddef

# Text the item inserts (snippet syntax when it is a snippet)
def CompletionWord(item: dict<any>): string
  var te = get(item, 'textEdit', {})
  if type(te) == v:t_dict && type(get(te, 'newText', 0)) == v:t_string
    return te.newText
  endif
  var it = get(item, 'insertText', 0)
  return type(it) == v:t_string && it != '' ? it : FilterWord(item)
enddef

# Filter and sort; arrange by kind; mark deprecated items
def DefaultProcessItems(list_: list<any>, base: string, opts: dict<any>): list<any>
  var Fs: any = get(opts, 'filtersort', '')
  if type(Fs) == v:t_string && Fs == ''
    Fs = &completeopt =~ 'fuzzy' ? 'fuzzy' : 'prefix'
  endif
  var res: list<any>
  if type(Fs) == v:t_func
    res = Fs(list_, base)
  elseif Fs ==# 'fuzzy'
    res = base == '' ? copy(list_) : matchfuzzy(list_, base, {text_cb: (x) => FilterWord(x)})
  elseif Fs ==# 'none'
    res = copy(list_)
  else
    res = list_->copy()->filter((_, x) => stridx(FilterWord(x), base) == 0)
    res->sort((a, b) => {
      var [ka, kb] = [SortKey(a), SortKey(b)]
      return ka <# kb ? -1 : ka ># kb ? 1 : 0
    })
  endif

  var prio = get(opts, 'kind_priority', {})
  if !empty(prio)
    var ranked: list<list<any>> = []
    for [i, item] in items(res)
      var p = get(prio, get(kind_names, get(item, 'kind', 0), ''), 100)
      if p >= 0
        ranked->add([p, i, item])
      endif
    endfor
    ranked->sort((a, b) => a[0] != b[0] ? b[0] - a[0] : a[1] - b[1])
    res = ranked->mapnew((_, x) => x[2])
  endif

  for item in res
    if get(item, 'deprecated', false) == true || index(get(item, 'tags', []), 1) >= 0
      item.abbr_hlgroup = 'MicroCmpDeprecated'
    endif
  endfor
  return res
enddef

def ToCompleteItems(list_: list<any>): list<dict<any>>
  var res: list<dict<any>> = []
  var icons = GetConfig().lsp_completion.kind_icons
  if type(icons) == v:t_string
    icons = icons ==# 'nerd' ? nerd_icons : {}
  endif
  # Without 'completeitemalign' the kind column can't come first: put the
  # icon in front of the label instead
  var icon_in_abbr = !empty(icons) && !exists('+completeitemalign')
  for [i, item] in items(list_)
    var word = CompletionWord(item)
    var is_snippet = get(item, 'kind', 0) == 15 || get(item, 'insertTextFormat', 1) == 2
    var needs_snippet = is_snippet && word =~ '\%(^\|[^\\]\)\${\=\w\|[\n\t]'
    var details = get(item, 'labelDetails', {})
    var detail = type(details) == v:t_dict ? get(details, 'detail', '') : ''
    var desc = type(details) == v:t_dict ? get(details, 'description', '') : ''
    # labelDetails.detail goes right after the label (as the LSP spec says),
    # so it shows in the first column: include <header>
    var menu = join(filter([needs_snippet ? 'S' : '', desc], (_, v) => type(v) == v:t_string && v != ''), ' ')
    var kind = get(kind_names, get(item, 'kind', 0), '') ?? 'Unknown'
    var icon = get(icons, kind, '')
    var abbr = item.label .. (type(detail) == v:t_string ? detail : '')
    var ci: dict<any> = {
      word: needs_snippet ? FilterWord(item) : word,
      abbr: icon_in_abbr && icon != '' ? icon .. ' ' .. abbr : abbr,
      kind: icon_in_abbr ? '' : icon ?? kind,
      menu: menu,
      icase: 1, dup: 1, empty: 1,
      user_data: {lsp: {item: item, item_id: i, needs_snippet_insert: needs_snippet}},
    }
    if needs_snippet
      ci.info = word
    endif
    if has_key(item, 'abbr_hlgroup')
      ci.abbr_hlgroup = item.abbr_hlgroup
    endif
    if has_key(item, 'kind_hlgroup')
      ci.kind_hlgroup = item.kind_hlgroup
    elseif icon != '' && !icon_in_abbr
      ci.kind_hlgroup = 'MicroCmpKind' .. kind
    endif
    res->add(ci)
  endfor
  return res
enddef

# ---------------------------------------------------------------------------
# After an item is accepted: additionalTextEdits, command, snippet
# ---------------------------------------------------------------------------
var extra: dict<any> = {}

def OnCompleteDonePre()
  if completion.lsp.status ==# 'received'
    return
  endif
  var ci = v:completed_item
  var ud = type(ci) == v:t_dict ? get(ci, 'user_data', {}) : {}
  if type(ud) == v:t_dict && type(get(ud, 'lsp', 0)) == v:t_dict
    MakeLspExtraActions(ud.lsp)
  endif
  Stop(['completion', 'info'])
enddef

def MakeLspExtraActions(data: dict<any>)
  var item = get(completion.lsp.resolved, data.item_id, data.item)
  if !has_key(item, 'additionalTextEdits') && !has_key(item, 'command') && !data.needs_snippet_insert
    return
  endif
  # Text typed at the cursor from now on (the key that ended completion) is
  # tracked: for a snippet it is removed
  var track = NewId()
  prop_add(line('.'), col('.'), {type: 'MicroCmpTrack', id: track, length: 0})
  extra = {
    item: item,
    snippet: data.needs_snippet_insert ? CompletionWord(item) : null,
    cur: [line('.'), col('.')],
    track: track,
    init_base: copy(completion.init_base),
    bufnr: bufnr(),
  }
  timer_start(0, (_) => LspExtraActions())
enddef

var next_id = 1
def NewId(): number
  next_id += 1
  return next_id
enddef

# Where the text property "id" is now; removes it
def TakeMark(id: number, type: string): dict<any>
  var p = prop_find({id: id, type: type, both: true, lnum: 1, col: 1}, 'f')
  prop_remove({id: id, type: type, both: true, all: true})
  return p
enddef

# Replace [l1, c1) .. [l2, c2) (byte columns, 1-based) with "text"
def SetText(l1: number, c1: number, l2: number, c2: number, text: list<string>)
  var head = strpart(getline(l1), 0, c1 - 1)
  var tail = strpart(getline(l2), c2 - 1)
  var lines = copy(text)
  lines[0] = head .. lines[0]
  lines[-1] ..= tail
  if l2 > l1
    deletebufline('', l1 + 1, l2)
  endif
  setline(l1, lines[0])
  if len(lines) > 1
    append(l1, lines[1 :])
  endif
enddef

def LspExtraActions()
  var e = extra
  extra = {}
  if empty(e) || bufnr() != e.bufnr
    return
  endif
  var tracked = TakeMark(e.track, 'MicroCmpTrack')
  if mode() !=# 'i'
    return
  endif
  var item = e.item
  var server = ServerById(get(item, 'server_id', 0))
  if type(e.snippet) != v:t_string
    var cur = ApplyTextEdits(server, get(item, 'additionalTextEdits', []), [[line('.'), col('.')]])[0]
    cursor(cur[0], cur[1])
    ExecCommand(server, get(item, 'command', {}))
    return
  endif

  # Remove the text typed after the item, back to where it was accepted
  if !empty(tracked) && tracked.length > 0
    SetText(tracked.lnum, tracked.col, tracked.lnum, tracked.col + tracked.length, [''])
  endif
  cursor(e.cur[0], e.cur[1])
  # Put back as many characters as the completed text had, so that the
  # server's edit range fits again
  var ib = e.init_base
  var [fl, fc] = [ib.lnum, ib.col + 1]
  SetText(fl, fc, e.cur[0], e.cur[1], [repeat('x', ib.length)])
  var [tl, tc] = [fl, fc + ib.length]
  var range = EditRange([item])
  if !empty(range) && !empty(server)
    var n = line('$')
    var [sl, sc] = DecodePos(server, {line: min([range.start.line, n - 1]), character: range.start.character})
    var [el, ec] = DecodePos(server, {line: min([range.end.line, n - 1]), character: range.end.character})
    [fl, fc, tl, tc] = [sl, sc + 1, el, ec + 1]
  endif
  # additionalTextEdits may move the range
  var moved = ApplyTextEdits(server, get(item, 'additionalTextEdits', []), [[fl, fc], [tl, tc]])
  [fl, fc, tl, tc] = moved[0] + moved[1]
  SetText(fl, fc, tl, tc, [''])
  cursor(fl, fc)
  var Insert = GetConfig().lsp_completion.snippet_insert
  if type(Insert) == v:t_func
    Insert(e.snippet)
  else
    SnippetInsert(e.snippet)
  endif
enddef

def ServerById(id: any): dict<any>
  for s in Servers()
    if get(s, 'id', 0) == id
      return s
    endif
  endfor
  return {}
enddef

# Apply LSP text edits (auto-imports ...) and return "positions" ([lnum,
# col] each) moved by the lines the edits added or removed above them
def ApplyTextEdits(server: dict<any>, edits: any, positions: list<list<number>>): list<list<number>>
  if type(edits) != v:t_list || empty(edits)
    return positions
  endif
  var view = winsaveview()
  try
    call('lsp#textedit#ApplyTextEdits', [bufnr(), edits])
  catch
  endtry
  winrestview(view)
  return positions->mapnew((_, p) => MovedBy(edits, p))
enddef

# Where [lnum, col] is after "edits" (all before it, as auto-imports are);
# a position with an edit after it stays
def MovedBy(edits: list<any>, pos: list<number>): list<number>
  var [l, c] = pos
  for e in edits->copy()->sort((a, b) => a.range.start.line != b.range.start.line
      ? b.range.start.line - a.range.start.line
      : b.range.start.character - a.range.start.character)
    var [s, t] = [e.range.start, e.range.end]
    if t.line + 1 > l || (t.line + 1 == l && t.character >= c)
      return pos
    endif
    var new = split(e.newText, "\n", true)
    if t.line + 1 == l
      # Ends on the position's line: the rest of that line follows the text
      c = (len(new) > 1 ? 0 : s.character) + len(new[-1]) + c - t.character
    endif
    l += len(new) - 1 - (t.line - s.line)
  endfor
  return [l, c]
enddef

def ExecCommand(server: dict<any>, cmd: any)
  if type(cmd) != v:t_dict || empty(cmd) || empty(server)
    return
  endif
  try
    call('lsp#codeaction#DoCommand', [server, cmd])
  catch
  endtry
enddef

# ---------------------------------------------------------------------------
# Windows: item info and signature help
# ---------------------------------------------------------------------------
# [height, width] of "lines" wrapped at max_width
def FloatingDims(lines: list<string>, max_height: number, max_width: number): list<number>
  var mw = max([max_width, 1])
  var height = 0
  var width = 0
  for l in lines
    var w = strdisplaywidth(l)
    height += max([1, (w + mw - 1) / mw])
    width = max([width, min([w, mw])])
  endfor
  return [max([min([height, max_height]), 1]), max([width, 1])]
enddef

def PopupOpts(cfg: dict<any>, title: string): dict<any>
  var opts: dict<any> = {
    highlight: 'Pmenu', wrap: true, zindex: 200, scrollbar: 1,
    padding: [0, 1, 0, 1],
  }
  var b = cfg.border
  if type(b) == v:t_list || (type(b) == v:t_bool && b)
    opts.border = []
    opts.padding = [0, 0, 0, 0]
    opts.title = title
    opts.borderhighlight = ['Pmenu']
    if type(b) == v:t_list
      opts.borderchars = b
    endif
  else
    opts.border = [0, 0, 0, 0]
  endif
  return opts
enddef

def HasBorder(cfg: dict<any>): bool
  return type(cfg.border) == v:t_list || (type(cfg.border) == v:t_bool && cfg.border)
enddef

def IsShown(winid: number): bool
  return winid != 0 && !empty(popup_getpos(winid))
enddef

def ClosePopup(cache: dict<any>)
  StopTimer(cache)
  if IsShown(cache.winid)
    popup_close(cache.winid)
  endif
  cache.winid = 0
enddef

# Open or update the window of "kind" ('info' or 'signature')
def EnsureWindow(cache: dict<any>, kind: string, text: list<any>, opts: dict<any>, ft: string)
  var shown = IsShown(cache.winid)
  if shown
    popup_settext(cache.winid, text)
    popup_setoptions(cache.winid, opts)
  else
    cache.winid = popup_create(text, opts)
    setbufvar(winbufnr(cache.winid), '&filetype', ft)
    win_execute(cache.winid, 'setlocal linebreak nobreakindent conceallevel=3 nofoldenable')
  endif
  g:microcmp_window = {kind: kind, winid: cache.winid}
  var event = 'MicroCmpWindow' .. (shown ? 'Update' : 'Open')
  if exists('#User#' .. event)
    execute 'doautocmd <nomodeline> User' event
  endif
enddef

def AutoInfo()
  if Disabled()
    return
  endif
  CancelLsp([info])
  StopTimer(info)
  info.event = deepcopy(v:event)
  info.id += 1
  var item = get(info.event, 'completed_item', {})
  if type(item) != v:t_dict || !has_key(item, 'word')
    var closing = info.id
    timer_start(0, (_) => {
      if info.id == closing
        ClosePopup(info)
      endif
    })
    return
  endif
  var data = get(get(item, 'user_data', {}) ?? {}, 'lsp', {})
  var resolved = type(data) != v:t_dict || !has_key(data, 'item_id')
    || has_key(completion.lsp.resolved, data.item_id)
  var ms = resolved ? 0 : GetConfig().delay.info
  if IsShown(info.winid) && ms > 0 && HasBorder(GetConfig().window.info)
    popup_setoptions(info.winid, {borderhighlight: ['MicroCmpInfoBorderOutdated']})
  endif
  var id = info.id
  StartTimer(info, ms, () => ShowInfoWindow(id))
enddef

def ShowInfoWindow(id: number)
  if info.id != id
    return
  endif
  var lines = InfoLines(id)
  if type(lines) == v:t_bool
    return
  endif
  if empty(lines) || join(lines, '') =~ '^\s*$'
    lines = ['-No-info-']
  endif
  if !pumvisible() || mode() !=# 'i'
    return
  endif
  var cfg = GetConfig().window.info
  var ev = info.event
  var b = HasBorder(cfg) ? 2 : 2
  var scroll = get(ev, 'scrollbar', false) ? 1 : 0
  var left = ev.col
  var right = ev.col + ev.width + scroll
  var space_left = left - b
  var space_right = &columns - right - b
  var [h, w] = FloatingDims(lines, cfg.height, cfg.width)
  var opts = PopupOpts(cfg, ' Info ')
  var space = 0
  if w <= space_right || space_left <= space_right
    opts->extend({pos: 'topleft', col: right + 1})
    space = space_right
  else
    opts->extend({pos: 'topright', col: left})
    space = space_left
  endif
  if space < w
    [h, w] = FloatingDims(lines, cfg.height, max([space, 1]))
  endif
  lines = lines->mapnew((_, l) => l =~ '^---\+$' ? repeat('─', w) : l)
  opts->extend({line: ev.row + 1, minwidth: w, maxwidth: w, minheight: 1, maxheight: h, firstline: 1})
  EnsureWindow(info, 'info', lines, opts, 'markdown')
enddef

# false: waiting for completionItem/resolve
def InfoLines(id: number): any
  var ci = info.event.completed_item
  var text = get(ci, 'info', '')
  var ud = get(ci, 'user_data', {})
  var data = type(ud) == v:t_dict ? get(ud, 'lsp', {}) : {}
  if type(data) != v:t_dict || empty(data)
    return split(text, "\n")
  endif
  var resolved = completion.lsp.resolved
  if has_key(resolved, data.item_id)
    return NormalizeDoc(resolved[data.item_id], text)
  endif
  if info.lsp.status ==# 'received'
    info.lsp.status = 'done'
    var r = values(info.lsp.result)
    var res = empty(r) || type(r[0].result) != v:t_dict ? data.item : r[0].result
    return NormalizeDoc(res, text)
  endif
  var server = ServerById(get(data.item, 'server_id', 0))
  if empty(server) || !get(server, 'isCompletionResolveProvider', false)
    resolved[data.item_id] = data.item
    return NormalizeDoc(data.item, text)
  endif
  var item = copy(data.item)
  remove(item, 'server_id')
  Request(info, [server], 'completionItem/resolve', (_) => item, () => {
    if info.id == id
      var r = values(info.lsp.result)[0]
      var res = type(r.result) == v:t_dict ? r.result : data.item
      res.server_id = data.item.server_id
      resolved[data.item_id] = res
      ShowInfoWindow(id)
    endif
  })
  return false
enddef

# detail (as a code block, unless the documentation has it) + documentation
def NormalizeDoc(item: dict<any>, fallback: string): list<string>
  var detail: any = get(item, 'detail', v:none)
  var doc: any = get(item, 'documentation', v:none)
  if type(detail) != v:t_string && type(doc) != v:t_string && type(doc) != v:t_dict
    detail = fallback
  endif
  detail = type(detail) == v:t_string ? detail : ''
  doc = type(doc) == v:t_dict ? get(doc, 'value', '') : (type(doc) == v:t_string ? doc : '')
  detail = detail =~ '^\s*$' || stridx(doc, detail) >= 0 ? '' : detail .. "\n\n"
  var text = substitute(detail .. doc, '\r\n\=', '\n', 'g')
  text = substitute(text, '[ \t]\+\n', '\n', 'g')
  text = substitute(text, '\n\n\+', '\n\n', 'g')
  text = substitute(text, '^\n\+\|\n\+$', '', 'g')
  if text == '' && fallback != ''
    text = fallback
  endif
  # Code fences: Vim's markdown syntax shows them as text
  return split(text, "\n", true)->filter((_, l) => l !~ '^\s*```')
enddef

def AutoSignature()
  if Disabled()
    return
  endif
  StopTimer(signature)
  if empty(Servers('signature'))
    return
  endif
  var shown = IsShown(signature.winid)
  var left = strpart(getline('.'), col('.') - 2, 1)
  if !shown && !IsTrigger(left, 'signature')
    return
  endif
  StartTimer(signature, shown ? 0 : GetConfig().delay.signature, ShowSignatureWindow)
enddef

def ShowSignatureWindow()
  if signature.lsp.status !=# 'received'
    Request(signature, Servers('signature'), 'textDocument/signatureHelp',
      (s) => s.getTextDocPosition(false), ShowSignatureWindow)
    return
  endif
  var text = SignatureLines()
  signature.lsp.status = 'done'
  if empty(text) || join(text->mapnew((_, t) => t.text), '') =~ '^\s*$'
    StopSignature()
    return
  endif
  var joined = join(text->mapnew((_, t) => t.text), "\n")
  if IsShown(signature.winid) && joined ==# signature.text
    return
  endif
  signature.text = joined
  if mode() !=# 'i'
    return
  endif

  var cfg = GetConfig().window.signature
  var lines = text->mapnew((_, t) => t.text)
  var [h, w] = FloatingDims(lines, cfg.height, cfg.width)
  var b = HasBorder(cfg) ? 2 : 0
  var wl = winline()
  var above = wl - 1 - b
  var below = winheight(0) - wl - b
  var opts = PopupOpts(cfg, ' Signature ')
  var space = 0
  if h <= above || below <= above
    opts->extend({line: 'cursor-1', pos: 'botleft'})
    space = above
  else
    opts->extend({line: 'cursor+1', pos: 'topleft'})
    space = below
  endif
  if space < h
    [h, w] = FloatingDims(lines, max([space, 1]), cfg.width)
  endif
  opts->extend({col: 'cursor', minwidth: w, maxwidth: w, maxheight: h, firstline: 1})
  ClosePopup(signature)
  EnsureWindow(signature, 'signature', text, opts, &filetype)
enddef

# Active signature of each server, active parameter highlighted
def SignatureLines(): list<dict<any>>
  var res: list<dict<any>> = []
  for r in values(signature.lsp.result)
    var resp = r.result
    if !empty(r.error) || type(resp) != v:t_dict || type(get(resp, 'signatures', 0)) != v:t_list
        || empty(resp.signatures)
      continue
    endif
    var sid_ = get(resp, 'activeSignature', 0)
    sid_ = type(sid_) == v:t_number && sid_ >= 0 && sid_ < len(resp.signatures) ? sid_ : 0
    var sig = resp.signatures[sid_]
    var label = substitute(sig.label, '\n', ' ', 'g')
    var line: dict<any> = {text: label}
    var params = get(sig, 'parameters', [])
    var pid = get(sig, 'activeParameter', get(resp, 'activeParameter', 0))
    pid = type(pid) == v:t_number ? pid : 0
    if type(params) == v:t_list && pid >= 0 && pid < len(params)
      var pl = params[pid].label
      var [s, e] = [-1, -1]
      if type(pl) == v:t_string
        s = stridx(label, pl)
        e = s < 0 ? -1 : s + len(pl)
      elseif type(pl) == v:t_list && len(pl) == 2
        # UTF-16 offsets
        try
          [s, e] = [byteidx(label, pl[0], true), byteidx(label, pl[1], true)]
        catch
          [s, e] = [byteidx(label, pl[0]), byteidx(label, pl[1])]
        endtry
      endif
      if s >= 0 && e > s
        line.props = [{col: s + 1, length: e - s, type: 'MicroCmpActiveParameter'}]
      endif
    endif
    res->add(line)
  endfor
  return res
enddef

# Scroll the info window, else the signature window, by a page
def Scroll(direction: string): bool
  for cache in [info, signature]
    if IsShown(cache.winid)
      var pos = popup_getpos(cache.winid)
      var page = max([pos.core_height, 1])
      var last = line('$', cache.winid)
      var first = pos.firstline + (direction ==# 'down' ? page : -page)
      first = max([1, min([first, last - page + 1])])
      popup_setoptions(cache.winid, {firstline: first})
      return true
    endif
  endfor
  return false
enddef

def StopInfo()
  info.id += 1
  StopTimer(info)
  CancelLsp([info])
  ClosePopup(info)
enddef

def StopSignature()
  signature.text = ''
  StopTimer(signature)
  CancelLsp([signature])
  ClosePopup(signature)
enddef

# Stop "actions": 'completion', 'info', 'signature' (default all)
def Stop(actions = ['completion', 'info', 'signature'])
  for a in actions
    if a ==# 'completion'
      StopCompletion()
    elseif a ==# 'info'
      StopInfo()
    elseif a ==# 'signature'
      StopSignature()
    endif
  endfor
enddef

# Force two-stage completion (<C-Space>) or the fallback (<A-Space>)
def CompleteTwostage(fallback = true, force = true)
  if Disabled()
    return
  endif
  StopCompletion()
  completion.fallback = fallback
  completion.force = force
  TriggerTwostep()
enddef

def CompleteFallback()
  if Disabled()
    return
  endif
  StopCompletion()
  completion.fallback = true
  completion.force = true
  TriggerFallback()
enddef

# ---------------------------------------------------------------------------
# Snippets
# ---------------------------------------------------------------------------
# The active snippet: its fields as text property ids, in jump order
# ($1, $2, ..., $0 last), and the index of the current field
var session: dict<any> = {}

# Parse a snippet body (LSP snippet syntax) into its text and fields.
# Offsets are bytes (strpart), not characters as in s[i].
# st.text collects the text, st.stops the fields as
# {n: number, start: byte offset in text, len: bytes}.
def ParseInto(st: dict<any>, s: string, i0: number, in_brace: bool): number
  var i = i0
  var n = len(s)
  while i < n
    var c = strpart(s, i, 1)
    if c ==# '\' && i + 1 < n && stridx('$}\,|', strpart(s, i + 1, 1)) >= 0
      st.text ..= strpart(s, i + 1, 1)
      i += 2
    elseif c ==# '}' && in_brace
      return i + 1
    elseif c ==# '$' && strpart(s, i + 1) =~ '^\d'
      # $1
      var num = matchstr(s, '^\d\+', i + 1)
      st.stops->add({n: str2nr(num), start: len(st.text), len: 0})
      i += 1 + len(num)
    elseif c ==# '$' && strpart(s, i + 1) =~ '^{\d'
      var num = matchstr(s, '^\d\+', i + 2)
      var stop = {n: str2nr(num), start: len(st.text), len: 0}
      st.stops->add(stop)
      i += 2 + len(num)
      if strpart(s, i, 1) ==# ':'
        # ${1:default}, the default may hold fields of its own
        i = ParseInto(st, s, i + 1, true)
      elseif strpart(s, i, 1) ==# '|'
        # ${1|one,two|}: insert the first choice
        var end = stridx(s, '|}', i + 1)
        var choices = end < 0 ? '' : strpart(s, i + 1, end - i - 1)
        st.text ..= split(choices, '\\\@<!,', true)[0]->substitute('\\\(.\)', '\1', 'g')
        i = end < 0 ? n : end + 2
      else
        i += 1
      endif
      stop.len = len(st.text) - stop.start
    elseif c ==# '$' && strpart(s, i + 1) =~ '^{\h'
      # ${VAR} or ${VAR:default}: variables are not resolved, keep the default
      var name = matchstr(s, '^\w\+', i + 2)
      i += 2 + len(name)
      if strpart(s, i, 1) ==# ':'
        i = ParseInto(st, s, i + 1, true)
      else
        i = stridx(s, '}', i) + 1
        i = i == 0 ? n : i
      endif
    elseif c ==# '$' && strpart(s, i + 1) =~ '^\h'
      # $VAR
      i += 1 + len(matchstr(s, '^\w\+', i + 1))
    else
      st.text ..= c
      i += 1
    endif
  endwhile
  return i
enddef

def Parse(body: string): dict<any>
  var st: dict<any> = {text: '', stops: []}
  ParseInto(st, body, 0, false)
  return st
enddef

def EndSession()
  if !empty(session) && bufexists(session.bufnr)
    for id in session.ids
      prop_remove({id: id, type: 'MicroCmpStop', bufnr: session.bufnr, both: true, all: true})
    endfor
    # Unmapping is not allowed while an <expr> mapping runs: do it next
    const buf = session.bufnr
    timer_start(0, (_) => SelectKeys(buf, false))
  endif
  session = {}
enddef

# Typing over a selected field in Select mode deletes it into the unnamed
# register (and the clipboard with 'clipboard' unnamed). While a snippet is
# active, its buffer gets Select mode maps that delete into "_ instead.
const select_keys = range(32, 126)->mapnew((_, n) => nr2char(n))
  ->map((_, c) => get({' ': '<Space>', '|': '<Bar>', '<': '<lt>', '\': '<Bslash>'}, c, c))
  + ['<BS>', '<C-h>', '<Del>']
var select_mapped: dict<list<string>> = {}

def SelectKeys(buf: number, on: bool)
  if on && !has_key(select_mapped, buf)
    var keys: list<string> = []
    for k in select_keys
      # Leave a buffer-local Select mode map of the user alone
      if get(maparg(k, 's', false, true), 'buffer', 0) != 1
        const rhs = index(['<BS>', '<C-h>', '<Del>'], k) >= 0 ? '' : k
        execute $'smap <buffer> <nowait> {k} <Plug>(micro-cmp-delete){rhs}'
        keys->add(k)
      endif
    endfor
    select_mapped[buf] = keys
  elseif !on && has_key(select_mapped, buf) && bufnr() == buf
      && (empty(session) || session.bufnr != buf)
    for k in remove(select_mapped, buf)
      execute $'silent! sunmap <buffer> {k}'
    endfor
  endif
enddef

def StopPos(id: number): dict<any>
  return prop_find({id: id, type: 'MicroCmpStop', both: true, lnum: 1, col: 1}, 'f')
enddef

# Keys that move to field "idx" of the session: put the cursor there in
# Insert mode, or select the field's text in Select mode
def JumpKeys(idx: number): string
  var pos = StopPos(session.ids[idx])
  session.cur = idx
  if idx == len(session.ids) - 1
    # The last field ($0) ends the snippet
    EndSession()
  endif
  if empty(pos)
    return ''
  endif
  var [l, c, length] = [pos.lnum, pos.col, pos.length]
  if length > 0
    var e = &selection ==# 'exclusive' ? c + length : c + length - 1
    return $"\<C-\>\<C-n>\<Cmd>call cursor({l}, {c})\<CR>v\<Cmd>call cursor({l}, {e})\<CR>\<C-g>"
  endif
  if mode() ==# 'i'
    return $"\<Cmd>call cursor({l}, {c})\<CR>"
  endif
  # From Select mode back to Insert mode at the field
  return c > len(getline(l))
    ? $"\<C-\>\<C-n>\<Cmd>call cursor({l}, 1)\<CR>A"
    : $"\<C-\>\<C-n>\<Cmd>call cursor({l}, {c})\<CR>i"
enddef

def InSession(): bool
  return !empty(session) && session.bufnr == bufnr()
enddef


# Insert a snippet body at the cursor (LSP snippet syntax)
def SnippetInsert(body: string)
  EndSession()
  var lnum = line('.')
  var line = getline('.')
  var col = col('.')
  var tab = &expandtab ? repeat(' ', shiftwidth()) : "\t"
  var st = Parse(substitute(body, "\t", tab, 'g'))
  var before = strpart(line, 0, col - 1)
  var after = strpart(line, col - 1)
  var indent = matchstr(line, '^\s*')
  var lines = split(st.text, "\n", true)
  # Later lines get the indent of the current line
  for k in range(1, len(lines) - 1)
    lines[k] = indent .. lines[k]
  endfor
  # Byte offset in st.text -> [lnum, col]
  var Pos = (off: number): list<number> => {
    var head = split(strpart(st.text, 0, off), "\n", true)
    var k = len(head) - 1
    return [lnum + k, (k == 0 ? len(before) : len(indent)) + len(head[-1]) + 1]
  }
  SetText(lnum, col, lnum, col, lines)

  # Fields in jump order: $1, $2, ... then $0 (end of the snippet if none);
  # a number used twice jumps to its first place only
  var seen: dict<bool> = {}
  var stops: list<dict<any>> = []
  for s in st.stops
    if !has_key(seen, s.n)
      seen[s.n] = true
      stops->add(s)
    endif
  endfor
  stops->sort((a, b) => (a.n == 0 ? 1000000 : a.n) - (b.n == 0 ? 1000000 : b.n))
  if !has_key(seen, 0)
    stops->add({n: 0, start: len(st.text), len: 0})
  endif

  session = {bufnr: bufnr(), ids: [], cur: -1}
  SelectKeys(bufnr(), true)
  for s in stops
    var [l, c] = Pos(s.start)
    # A field that spans lines is cut at the end of its first line
    var length = min([s.len, len(getline(l)) - c + 1])
    var id = NewId()
    prop_add(l, c, {type: 'MicroCmpStop', id: id, length: max([length, 0])})
    session.ids->add(id)
  endfor
  feedkeys(JumpKeys(0), 'ni')
enddef

# ---------------------------------------------------------------------------
# Keys and autocommands
# ---------------------------------------------------------------------------
# In a snippet, a menu that shows by itself (no item picked yet) does not
# take <Tab>: it is closed and the next field is jumped to
def Picking(): bool
  return pumvisible() && (!InSession() || complete_info(['selected']).selected != -1)
enddef

def Next(): string
  if Picking()
    return "\<C-n>"
  elseif InSession() && session.cur + 1 < len(session.ids)
    return (pumvisible() ? "\<C-e>" : '') .. JumpKeys(session.cur + 1)
  endif
  return pumvisible() ? "\<C-n>" : mode() ==# 'i' ? "\<Tab>" : ''
enddef

def Prev(): string
  if Picking()
    return "\<C-p>"
  elseif InSession() && session.cur > 0
    return (pumvisible() ? "\<C-e>" : '') .. JumpKeys(session.cur - 1)
  endif
  return pumvisible() ? "\<C-p>" : mode() ==# 'i' ? "\<S-Tab>" : ''
enddef

def CR(): string
  if pumvisible() && complete_info(['selected']).selected != -1
    return "\<C-y>"
  endif
  return (pumvisible() ? "\<C-e>" : '') .. "\<CR>"
enddef

def ScrollKey(direction: string, lhs: string): string
  return Scroll(direction) ? '' : Keys(lhs)
enddef

def SetupBuffer()
  var lc = GetConfig().lsp_completion
  if lc.auto_setup
    setbufvar('', '&' .. lc.source_func, lsp_func)
  endif
enddef

augroup micro_cmp
  autocmd!
  autocmd InsertCharPre * AutoCompletion()
  autocmd CompleteChanged * AutoInfo()
  autocmd CursorMovedI * AutoSignature()
  autocmd ModeChanged i*:[^i]* Stop()
  autocmd CompleteDonePre * OnCompleteDonePre()
  autocmd TextChangedI * text_changed_id += 1 | StopInfo()
  autocmd TextChangedP * text_changed_id += 1
  autocmd BufEnter * SetupBuffer()
  autocmd BufWipeout * if !empty(session) && session.bufnr == str2nr(expand('<abuf>')) | session = {} | endif
augroup END
SetupBuffer()

inoremap <Plug>(micro-cmp-twostep) <ScriptCmd>CompleteTwostage()<CR>
inoremap <Plug>(micro-cmp-fallback) <ScriptCmd>CompleteFallback()<CR>
inoremap <expr> <Plug>(micro-cmp-next) Next()
inoremap <expr> <Plug>(micro-cmp-prev) Prev()
snoremap <expr> <Plug>(micro-cmp-next) Next()
snoremap <expr> <Plug>(micro-cmp-prev) Prev()
# Replace the selection, deleting it into the black hole register
snoremap <Plug>(micro-cmp-delete) <C-g>"_c
inoremap <expr> <Plug>(micro-cmp-cr) CR()

def Map()
  var m = config.mappings
  var Imap = (lhs: string, rhs: string) => {
    if lhs != ''
      execute 'imap' lhs rhs
    endif
  }
  Imap(m.force_twostep, '<Plug>(micro-cmp-twostep)')
  if m.force_twostep ==? '<C-Space>'
    Imap('<C-@>', '<Plug>(micro-cmp-twostep)')
  endif
  Imap(m.force_fallback, '<Plug>(micro-cmp-fallback)')
  for [dir, lhs] in [['down', m.scroll_down], ['up', m.scroll_up]]
    if lhs != ''
      execute $'inoremap <expr> {lhs} {sid}ScrollKey({string(dir)}, {string(substitute(lhs, "<", "<lt>", "g"))})'
    endif
  endfor
  for [lhs, rhs] in [[m.next, '<Plug>(micro-cmp-next)'], [m.prev, '<Plug>(micro-cmp-prev)']]
    if lhs != ''
      execute 'imap' lhs rhs
      execute 'smap' lhs rhs
    endif
  endfor
  # micro.pairs maps <CR> itself and handles the menu the same way
  if m.accept != '' && (m.accept !=? '<CR>' || !has_key(g:micro, 'pairs')
      || !get(g:micro.pairs, 'mappings', true))
    Imap(m.accept, '<Plug>(micro-cmp-cr)')
  endif
enddef
Map()
