vim9script
# micro.vim/autoload/micro/pack.vim
# micro.pack: plugin manager for Vim 9.1+
#
# Modelled on Neovim's vim.pack (Add/Update/Del/Get, lockfile, update
# confirmation buffer, events) plus lazy.nvim-style lazy loading.
#
#   import autoload 'micro/pack.vim'
#   pack.Add([
#     'tpope/vim-fugitive',
#     {src: 'mbbill/undotree', cmd: 'UndotreeToggle'},
#     {src: 'preservim/vim-markdown', ft: 'markdown'},
#   ])
#
# Commands:
#   :MicroPack                                      status window
#   :MicroPackUpdate[!] [++offline] [++lockfile] [name …]
#   :MicroPackDel[!] {name …} | ++all
#
# See :help micro-pack for the full reference.

if v:version < 901
  echoerr 'micro.pack requires Vim 9.1+'
  finish
endif

# ------------------------------------------------------------------ options

const data_home = empty($XDG_DATA_HOME) ? expand('~/.local/share') : $XDG_DATA_HOME
const state_home = empty($XDG_STATE_HOME) ? expand('~/.local/state') : $XDG_STATE_HOME

var opts: dict<any> = {
  root: $'{data_home}/vim/site',            # plugins go to {root}/pack/micro/opt
  lockfile: '',                             # default: micro-pack-lock.json next to vimrc
  log: $'{state_home}/vim/micro-pack.log',  # every applied update is logged here
  jobs: 8,                                  # parallel git jobs
}

# ------------------------------------------------------------------ state

var plugins: dict<dict<any>> = {}   # plugins added in this session, by name
var order: list<string> = []        # their names, in the order they were added

var lock: dict<any> = {plugins: {}}
var lock_loaded = false
var lock_installs: dict<dict<any>> = {}   # in lockfile but not on disk nor added

var pending_install: list<string> = []
var install_scheduled = false
var install_confirm = true
var confirm_always = false
var installing = false   # from the install prompt until AfterInstall()

var batch: dict<any> = {}   # the git jobs currently shown in the popup
var winid = 0
var view = 'overview'
var timer = 0
var frame = 0
const spinner = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏']

var deferred: list<list<string>> = []
var confirm_infos: dict<list<dict<any>>> = {}   # confirm bufnr -> update infos

# ------------------------------------------------------------------ public API

# Change options; call it before the first Add():
#   pack.Setup({jobs: 4, lockfile: '~/dotfiles/vim/micro-pack-lock.json'})
#   root      plugins go to {root}/pack/micro/opt   (default: ~/.local/share/vim/site)
#   lockfile  path of the lockfile                  (default: micro-pack-lock.json next to vimrc)
#   log       log of applied updates                (default: ~/.local/state/vim/micro-pack.log)
#   jobs      parallel git jobs                     (default: 8)
export def Setup(setup_opts: dict<any>)
  for [k, v] in items(setup_opts)
    if !opts->has_key(k)
      Notify($'micro.pack: unknown option {k}', 'ErrorMsg')
      continue
    endif
    opts[k] = type(v) == v:t_string && k !=# 'jobs' ? expand(v) : v
  endfor
enddef

# Add plugins to the session: install the missing ones (in the background,
# after VimEnter), load the others now or set up their lazy-loading triggers.
#
# A spec is a string ('owner/repo' or any git URL) or a dict:
#   src           git URL or 'owner/repo'                          (required)
#   name          directory name                       (default: repo name)
#   version       branch, tag or commit           (default: default branch)
#   data          anything; handed back by Get() and in events
#   init          func, run at startup, before the plugin is loaded
#   config        func, run right after the plugin is loaded
#   lazy          true: only load through triggers, dependencies or Load()
#   cmd           command(s) that load the plugin on first use
#   ft            filetype(s) that load the plugin
#   event         event(s) that load the plugin: 'InsertEnter',
#                 'BufReadPost *.md', or 'VeryLazy' (right after startup)
#   keys          mapping(s) that load the plugin: '<leader>u' or
#                 {lhs, rhs?, mode?, remap?, silent?}
#   dependencies  specs (or names) loaded before this plugin
#
# Options (second argument):
#   confirm   ask before the first install                    (default true)
#   load      false: only put plugins on 'runtimepath' (like :packadd!);
#             func({spec, path}): load them yourself
export def Add(specs: list<any>, add_opts: dict<any> = {})
  install_confirm = get(add_opts, 'confirm', true)
  EnsurePackpath()
  LockRead()

  var added: list<string> = []
  for raw in specs
    Register(raw, false, add_opts, added)
  endfor

  var lock_dirty = false
  for name in added
    lock_dirty = Process(name) || lock_dirty
  endfor
  if lock_dirty
    LockWrite()
  endif
  ScheduleInstall()
enddef

# Download updates and show them in a confirmation buffer; :write applies
# them, :quit discards them.
#   names    plugins to update                          (default: all)
#   force    apply right away, without confirmation     (default false)
#   offline  don't download anything new                (default false)
#   target   'version' (follow the spec) or 'lockfile' (go to the locked revision)
export def Update(names: list<string> = [], update_opts: dict<any> = {})
  var o = {force: false, offline: false, target: 'version'}->extend(update_opts)
  LockRead()
  var list = ManagedNames(names)
  if empty(list)
    Notify('micro.pack: nothing to update', 'ErrorMsg')
    return
  endif
  if Busy()
    Notify('micro.pack: busy, try again in a moment', 'WarningMsg')
    return
  endif
  var infos = list->mapnew((_, n) => NewInfo(n))
  var tasks = infos->mapnew((_, info) => FetchTask(info, o))
  RunBatch(o.offline ? 'Computing updates' : 'Downloading updates', tasks,
    (_) => AfterFetch(infos, o))
enddef

# Remove plugins from disk. Plugins added in this session are kept unless
# force is true: remove them from your vimrc first.
export def Del(names: list<string>, del_opts: dict<any> = {})
  var force = get(del_opts, 'force', false)
  LockRead()
  var list = ManagedNames(names)
  if empty(list)
    Notify('micro.pack: nothing to remove', 'ErrorMsg')
    return
  endif

  var targets = list->mapnew((_, n) => EventTarget(n))
  var removable = targets->copy()->filter((_, t) => !t.active || force)
  var kept = targets->copy()->filter((_, t) => t.active && !force)->mapnew((_, t) => t.name)

  Fire('MicroPackChangedPre', removable, 'delete')
  for t in removable
    delete(t.path, 'rf')
    lock.plugins->remove(t.name)
    if plugins->has_key(t.name)
      plugins[t.name].installed = false
    endif
  endfor
  Fire('MicroPackChanged', removable, 'delete')
  LockWrite()
  Render()

  if !empty(removable)
    var s = len(removable) == 1 ? '' : 's'
    Notify($'micro.pack: removed plugin{s}: {removable->mapnew((_, t) => t.name)->join(", ")}')
  endif
  if !empty(kept)
    Notify($'micro.pack: active plugins were not removed: {join(kept, ", ")}. '
      .. 'Remove them from your vimrc, restart and try again (or use !).', 'ErrorMsg')
  endif
enddef

# Information about managed plugins (default: all of them).
#   info     include rev, branches, tags and rev_to (pending update)  (default true)
#   offline  don't fetch before computing rev_to                      (default true)
export def Get(names: list<string> = [], get_opts: dict<any> = {}): list<dict<any>>
  var o = {info: true, offline: true}->extend(get_opts)
  LockRead()
  var result: list<dict<any>> = []
  for name in ManagedNames(names)
    var t = EventTarget(name)
    var lp = get(lock.plugins, name, {})
    var p = get(plugins, name, {})
    var item: dict<any> = {
      active: t.active,
      loaded: get(p, 'loaded', false),
      lazy: get(p, 'lazy', false),
      path: t.path,
      rev: get(lp, 'rev', ''),
      spec: t.spec,
    }
    if o.info
      if !o.offline
        GitOut(t.path, ['fetch', '--quiet', '--tags', '--force', 'origin'])
      endif
      item.rev = HeadRev(t.path)
      item.branches = Branches(t.path)
      item.tags = GitOut(t.path, ['tag', '--list', '--sort=-v:refname'])->split("\n")
      var info = NewInfo(name)
      Infer(info, {target: 'version'})
      item.rev_to = get(info, 'sha_target', '')
    endif
    result->add(item)
  endfor
  return result
enddef

# Load lazy plugins now.
export def Load(names: list<string>)
  for name in names
    if !plugins->has_key(name)
      Notify($'micro.pack: {name} was not added', 'ErrorMsg')
      continue
    endif
    SafeLoad(name)
  endfor
enddef

# Open the status window.
export def Open()
  SetupHighlights()
  view = Busy() ? 'batch' : 'overview'
  if IsOpen()
    popup_setoptions(winid, {mapping: view !=# 'overview', firstline: 1})
    Render()
    return
  endif
  winid = popup_create(Lines(), {
    title: ' micro.pack ',
    pos: 'center',
    minwidth: 64,
    maxwidth: &columns - 8,
    maxheight: &lines - 6,
    padding: [0, 1, 0, 1],
    border: [],
    borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
    highlight: 'MicroPackNormal',
    borderhighlight: ['MicroPackBorder'],
    # The overview takes every key (as if it had focus); progress windows
    # let keys and mappings through so you can keep editing
    mapping: view !=# 'overview',
    filter: Filter,
    callback: (id, result) => {
      winid = 0
    },
  })
enddef

# Command-line completion for :MicroPackUpdate and :MicroPackDel.
export def CompleteNames(arglead: string, cmdline: string, pos: number): list<string>
  var words = ManagedNames([]) + ['++offline', '++lockfile', '++all']
  return words->filter((_, w) => stridx(w, arglead) == 0)
enddef

# Completion for lazy commands: load the plugin, then complete for real.
export def CompleteLazyCmd(arglead: string, cmdline: string, pos: number): list<string>
  var cmd = matchstr(cmdline, '\u\w*')
  for p in values(plugins)
    if index(p.stubs.cmd, cmd) >= 0
      SafeLoad(p.name)
      break
    endif
  endfor
  return getcompletion(cmdline, 'cmdline')
enddef

command! -bar MicroPack Open()
command! -bang -nargs=* -complete=customlist,micro#pack#CompleteNames MicroPackUpdate UpdateCmd(<bang>false, [<f-args>])
command! -bang -nargs=+ -complete=customlist,micro#pack#CompleteNames MicroPackDel DelCmd(<bang>false, [<f-args>])

def UpdateCmd(bang: bool, args: list<string>)
  var o: dict<any> = {force: bang}
  var names: list<string> = []
  for a in args
    if a == '++offline'
      o.offline = true
    elseif a == '++lockfile'
      o.target = 'lockfile'
    elseif a =~ '^++'
      Notify($'micro.pack: unknown argument {a}', 'ErrorMsg')
      return
    else
      names->add(a)
    endif
  endfor
  Update(names, o)
enddef

def DelCmd(bang: bool, args: list<string>)
  if args == ['++all']
    LockRead()
    var names = bang ? ManagedNames([]) : Inactive()
    if empty(names)
      Notify('micro.pack: no inactive plugins')
      return
    endif
    Del(names, {force: bang})
  else
    Del(args, {force: bang})
  endif
enddef

# ------------------------------------------------------------------ specs

def PackDir(): string
  return $'{opts.root}/pack/micro/opt'
enddef

def LockPath(): string
  if !empty(opts.lockfile)
    return opts.lockfile
  endif
  var dir = empty($MYVIMRC) ? expand('~/.config/vim') : fnamemodify($MYVIMRC, ':p:h')
  return $'{dir}/micro-pack-lock.json'
enddef

def EnsurePackpath()
  mkdir(PackDir(), 'p')
  if index(split(&packpath, ','), opts.root) < 0
    &packpath = $'{opts.root},{&packpath}'
  endif
enddef

def ToList(x: any): list<any>
  if type(x) == v:t_list
    return x
  elseif type(x) == v:t_dict
    return [x]
  elseif type(x) == v:t_string
    return empty(x) ? [] : [x]
  endif
  return []
enddef

def Normalize(raw: any): dict<any>
  var s: dict<any> = type(raw) == v:t_string ? {src: raw} : copy(raw)
  if type(get(s, 'src', 0)) != v:t_string || empty(s.src)
    throw $'micro.pack: spec without src: {string(raw)}'
  endif
  s.src = s.src->substitute('/\+$', '', '')
  if s.src !~ '^\%(\a[[:alnum:]+.-]*:\|git@\|/\|\~\)'
    s.src = $'https://github.com/{s.src}'   # 'owner/repo' shorthand
  endif
  # git runs without a shell, which would do this
  s.src = s.src->substitute('^\~\ze/', (_) => expand('~'), '')
  if !s->has_key('name')
    s.name = fnamemodify(s.src, ':t')->substitute('\.git$', '', '')
  endif
  s.version = get(s, 'version', '')
  return s
enddef

def NormalizeKeys(raw: any): list<dict<any>>
  var keys: list<dict<any>> = []
  for k in ToList(raw)
    var key: dict<any> = type(k) == v:t_string ? {lhs: k} : copy(k)
    key.mode = ToList(get(key, 'mode', 'n'))
    keys->add(key)
  endfor
  return keys
enddef

# Register a spec (and, first, its dependencies); collect new names in `added`.
def Register(raw: any, as_dep: bool, add_opts: dict<any>, added: list<string>): string
  # A dependency given as a bare name refers to a plugin added elsewhere
  if as_dep && type(raw) == v:t_string && raw !~ '[/:]'
    return raw
  endif
  var s = Normalize(raw)
  var triggers = {
    cmd: ToList(get(s, 'cmd', [])),
    ft: ToList(get(s, 'ft', [])),
    event: ToList(get(s, 'event', [])),
    keys: NormalizeKeys(get(s, 'keys', [])),
  }
  var has_triggers = !empty(triggers.cmd) || !empty(triggers.ft)
    || !empty(triggers.event) || !empty(triggers.keys)
  var lazy = get(s, 'lazy', has_triggers || as_dep)

  if plugins->has_key(s.name)
    var p = plugins[s.name]
    # An explicit spec takes over a plugin first seen as someone's dependency
    if p.implicit && !as_dep
      p.implicit = false
      p.spec = s
      p.src = s.src
      p.version = s.version
      p.lazy = lazy
      p->extend(triggers)
      var new_deps: list<string> = []
      p.deps = ToList(get(s, 'dependencies', []))
        ->mapnew((_, d) => Register(d, true, add_opts, new_deps))
      var at = index(added, s.name)
      if at >= 0
        added->extend(new_deps, at)   # dependencies come first
      else
        added->extend(new_deps)
        # From an earlier Add(): process it again with this spec, unless it
        # is being installed right now (AfterInstall() goes on with it)
        if p.installed || index(pending_install, s.name) >= 0
          p.group = ''
          added->add(s.name)
        endif
      endif
    endif
    return s.name
  endif

  var deps = ToList(get(s, 'dependencies', []))
    ->mapnew((_, d) => Register(d, true, add_opts, added))

  plugins[s.name] = {
    name: s.name,
    src: s.src,
    version: s.version,
    dir: $'{PackDir()}/{s.name}',
    spec: s,
    deps: deps,
    lazy: lazy,
    implicit: as_dep,
    load: get(add_opts, 'load', v:none),
    installed: false,
    loaded: false,
    processed: false,
    status: 'ok',
    log: [],
    group: '',
    stubs: {cmd: [], keys: []},
  }->extend(triggers)
  order->add(s.name)
  added->add(s.name)
  return s.name
enddef

# Load or set up a newly added plugin; returns true when the lockfile changed.
def Process(name: string): bool
  var p = plugins[name]
  p.processed = true
  var changed = false

  var lp = get(lock.plugins, name, {})
  if get(lp, 'version', '') != p.version
    if empty(p.version)
      lp->remove('version')
    else
      lp.version = p.version
    endif
    changed = true
  endif
  lock.plugins[name] = lp

  if p.spec->has_key('init')
    try
      call(p.spec.init, [])
    catch
      Notify($'micro.pack: {name}: init: {v:exception}', 'ErrorMsg')
    endtry
  endif

  p.installed = isdirectory(p.dir)
  if p.installed
    if p.loaded
      return changed
    elseif p.lazy
      SourceFtdetect(p)
      SetupTriggers(p)
    else
      SafeLoad(name, InVimrc())
    endif
  else
    if p.lazy
      SetupTriggers(p)
    endif
    if index(pending_install, name) < 0
      pending_install->add(name)
    endif
  endif
  return changed
enddef

# ------------------------------------------------------------------ loading

# True while the vimrc runs: Vim sources the plugin/ files of everything on
# 'runtimepath' after it (load-plugins). Add() called later during startup,
# e.g. from after/plugin/ or from another plugin, must load plugins itself.
def InVimrc(): bool
  return has('vim_starting') == 1
    && empty(getscriptinfo({name: '[/\\]plugin[/\\]'}))
enddef

def LoadOne(name: string, startup: bool = false)
  var p = plugins[name]
  if p.loaded
    return
  endif
  if !p.installed || !isdirectory(p.dir)
    p.want_load = true   # load it as soon as it is installed
    var on_the_way = installing || install_scheduled || index(pending_install, name) >= 0
    if p.status !=# 'ok' || !on_the_way
      Notify($'micro.pack: {name} is not installed', 'WarningMsg')
    endif
    return
  endif
  p.loaded = true
  for dep in p.deps
    if plugins->has_key(dep)
      LoadOne(dep, startup)
    else
      Notify($'micro.pack: {name}: dependency {dep} was not added', 'ErrorMsg')
    endif
  endfor
  RemoveTriggers(p)

  if type(p.load) == v:t_func
    call(p.load, [{spec: deepcopy(p.spec), path: p.dir}])
  elseif startup || type(p.load) == v:t_bool && !p.load
    # Like :packadd!, Vim sources plugin/ files itself right after the vimrc,
    # in 'runtimepath' order; keep that order equal to the load order so
    # that dependencies come first
    RtpAdd(p.dir)
  else
    execute 'packadd ' .. fnameescape(name)
  endif

  DefineKeys(p)
  if p.spec->has_key('config')
    call(p.spec.config, [])
  endif
enddef

# Mappings given with an rhs in `keys` exist once the plugin is loaded,
# whichever trigger loaded it
def DefineKeys(p: dict<any>)
  for k in p.keys
    if !k->has_key('rhs')
      continue
    endif
    var map = get(k, 'remap', false) ? 'map' : 'noremap'
    var silent = get(k, 'silent', true) ? '<silent>' : ''
    var lhs = k.lhs->substitute('|', '<Bar>', 'g')
    for m in k.mode
      execute $'{m}{map} {silent} {lhs} {k.rhs}'
    endfor
  endfor
enddef

def RtpAdd(dir: string)
  # Items of 'runtimepath' keep their escaped commas
  var parts = split(&runtimepath, '\\\@<!,')
  var item = escape(dir, ',')
  if index(parts, item) >= 0
    return
  endif
  var first_after = match(parts, '[/\\]after$')
  if first_after < 0
    parts->add(item)
  else
    parts->insert(item, first_after)
  endif
  if isdirectory($'{dir}/after')
    parts->add(escape($'{dir}/after', ','))
  endif
  &runtimepath = join(parts, ',')
enddef

def SafeLoad(name: string, startup: bool = false)
  try
    LoadOne(name, startup)
  catch
    var p = plugins[name]
    p.status = 'error'
    p.log = [v:exception]
    Notify($'micro.pack: {name}: {v:exception}', 'ErrorMsg')
  endtry
enddef

# Filetype detection of lazy plugins must work before they are loaded
def SourceFtdetect(p: dict<any>)
  for f in glob($'{p.dir}/ftdetect/*.vim', true, true)
    augroup filetypedetect
      execute 'source ' .. fnameescape(f)
    augroup END
  endfor
enddef

# ------------------------------------------------------------------ lazy triggers

def SetupTriggers(p: dict<any>)
  if !empty(p.group)
    return
  endif
  p.group = 'micro_pack_' .. p.name->substitute('\W', '_', 'g')
  execute $'augroup {p.group} | autocmd! | augroup END'

  for c in p.cmd
    if exists($':{c}') == 2
      continue   # already defined, leave it alone
    endif
    execute $'command! -nargs=* -bang -range -complete=customlist,micro#pack#CompleteLazyCmd {c} '
      .. $'RunLazyCmd("{p.name}", "{c}", "<bang>", <q-args>, <range>, <line1>, <line2>)'
    p.stubs.cmd->add(c)
  endfor

  if !empty(p.ft)
    execute $'autocmd {p.group} FileType {p.ft->join(",")} '
      .. $'LazyEvent("{p.name}", "FileType", expand("<amatch>"))'
  endif

  for e in p.event
    if e ==# 'VeryLazy'
      if v:vim_did_enter
        timer_start(0, (_) => SafeLoad(p.name))
      else
        execute $'autocmd {p.group} VimEnter * ++once timer_start(0, (_) => SafeLoad("{p.name}"))'
      endif
      continue
    endif
    var parts = split(e)
    var pat = len(parts) > 1 ? parts[1 :]->join(' ') : '*'
    # One autocommand per event of 'BufReadPost,BufNewFile': the one that
    # fired is replayed
    for ev in split(parts[0], ',')
      execute $'autocmd {p.group} {ev} {pat} '
        .. $'LazyEvent("{p.name}", "{ev}", expand("<amatch>"))'
    endfor
  endfor

  var idx = 0
  for k in p.keys
    var lhs = k.lhs->substitute('|', '<Bar>', 'g')
    for m in k.mode
      execute $'{m}noremap <silent> {lhs} <ScriptCmd>LazyKey("{p.name}", {idx}, "{m}")<CR>'
      p.stubs.keys->add({mode: m, lhs: lhs, raw: KeysToBytes(k.lhs)})
    endfor
    idx += 1
  endfor
enddef

def RemoveTriggers(p: dict<any>)
  for c in p.stubs.cmd
    if exists($':{c}') == 2 && execute($'command {c}') =~ 'RunLazyCmd'
      execute 'delcommand ' .. c
    endif
  endfor
  for s in p.stubs.keys
    if maparg(s.raw, s.mode) =~ 'LazyKey('
      execute $'silent! {s.mode}unmap {s.lhs}'
    endif
  endfor
  if !empty(p.group)
    execute $'autocmd! {p.group}'
  endif
  p.stubs = {cmd: [], keys: []}
enddef

def RunLazyCmd(name: string, cmd: string, bang: string, args: string,
               range: number, line1: number, line2: number)
  SafeLoad(name)
  if !plugins[name].loaded
    return
  endif
  var rng = range == 0 ? '' : range == 1 ? $'{line1}' : $'{line1},{line2}'
  execute $'{rng}{cmd}{bang} {args}'
enddef

def AugroupsFor(event: string): list<string>
  return autocmd_get({event: event})
    ->mapnew((_, a) => get(a, 'group', ''))
    ->filter((_, g) => !empty(g))
    ->sort()
    ->uniq()
enddef

# Load the plugin, then replay the event for the autocommands it just added
def LazyEvent(name: string, event: string, amatch: string)
  var before = AugroupsFor(event)
  SafeLoad(name)
  var groups = event ==# 'FileType' ? ['filetypeplugin', 'filetypeindent', 'syntaxset'] : []
  groups += AugroupsFor(event)->filter((_, g) => index(before, g) < 0)
  for g in groups
    if exists($'#{g}#{event}')
      execute $'doautocmd <nomodeline> {g} {event} {fnameescape(amatch)}'
    endif
  endfor
enddef

# Load the plugin, define the real mapping (if rhs was given), replay the keys
def LazyKey(name: string, idx: number, mode: string)
  var count = v:count
  var register = v:register
  var p = plugins[name]
  var k = p.keys[idx]
  SafeLoad(name)
  if !p.loaded
    return
  endif

  var current = maparg(KeysToBytes(k.lhs), mode)
  if empty(current) || current =~ 'LazyKey('
    Notify($'micro.pack: {name} did not define a mapping for {k.lhs}', 'WarningMsg')
    return
  endif

  var prefix = ''
  if mode ==# 'n'
    if register != '"' && register != DefaultRegister()
      prefix = '"' .. register
    endif
    if count > 0
      prefix ..= string(count)
    endif
  endif
  # i: before keys that were typed after the mapping
  feedkeys(prefix .. KeysToBytes(k.lhs), 'im')
enddef

def DefaultRegister(): string
  return &clipboard =~ 'unnamedplus' ? '+' : &clipboard =~ 'unnamed' ? '*' : '"'
enddef

# '<leader>f<CR>' -> the bytes that feedkeys() needs
def KeysToBytes(lhs: string): string
  var leader = get(g:, 'mapleader', '\')
  var localleader = get(g:, 'maplocalleader', '\')
  return lhs
    ->substitute('\c<leader>', (_) => leader, 'g')
    ->substitute('\c<localleader>', (_) => localleader, 'g')
    ->substitute('<[^<>]\+>', (m) => eval('"\' .. m[0] .. '"'), 'g')
enddef

# ------------------------------------------------------------------ lockfile

def LockRead()
  if lock_loaded
    return
  endif
  lock_loaded = true
  lock = {plugins: {}}
  var path = LockPath()
  if filereadable(path)
    try
      var data = json_decode(readfile(path)->join("\n"))
      if type(data) == v:t_dict && type(get(data, 'plugins', 0)) == v:t_dict
        lock = data
      endif
    catch
      Notify('micro.pack: lockfile is corrupted, rebuilding it', 'WarningMsg')
    endtry
  endif
  for [name, d] in items(lock.plugins)
    if type(d) != v:t_dict
      lock.plugins[name] = {}
    elseif type(get(d, 'version', 0)) == v:t_string
      d.version = d.version->substitute("^'\\(.*\\)'$", '\1', '')
    endif
  endfor
  LockSync()
enddef

# Make the lockfile and the disk agree: record plugins that are on disk,
# install plugins that are only in the lockfile (at the locked revision).
def LockSync()
  mkdir(PackDir(), 'p')
  var on_disk = ManagedNames([])
  var changed = false
  for name in on_disk
    var d = get(lock.plugins, name, {})
    if type(get(d, 'rev', 0)) != v:t_string || empty(d.rev)
        || type(get(d, 'src', 0)) != v:t_string || empty(d.src)
      var dir = $'{PackDir()}/{name}'
      d.rev = HeadRev(dir)
      d.src = GitOut(dir, ['remote', 'get-url', 'origin'])
      lock.plugins[name] = d
      changed = true
    endif
  endfor
  for name in keys(lock.plugins)->sort()
    if index(on_disk, name) >= 0
      continue
    endif
    var d = lock.plugins[name]
    if type(get(d, 'rev', 0)) == v:t_string && !empty(d.rev)
        && type(get(d, 'src', 0)) == v:t_string && !empty(d.src)
      lock_installs[name] = {name: name, src: d.src, version: get(d, 'version', '')}
      pending_install->add(name)
    else
      lock.plugins->remove(name)
      changed = true
    endif
  endfor
  if changed
    LockWrite()
  endif
enddef

def LockWrite()
  var names = keys(lock.plugins)->sort()
  var lines: list<string> = ['{']
  if empty(names)
    lines->add('  "plugins": {}')
  else
    lines->add('  "plugins": {')
    var i = 0
    for name in names
      var d = lock.plugins[name]
      var fields: list<string> = []
      for k in ['rev', 'src', 'version']
        if type(get(d, k, 0)) == v:t_string && !empty(d[k])
          var value = k == 'version' ? $"'{d[k]}'" : d[k]
          fields->add($'      {json_encode(k)}: {json_encode(value)}')
        endif
      endfor
      lines->add($'    {json_encode(name)}: {{')
      lines += fields->mapnew((j, f) => j < len(fields) - 1 ? f .. ',' : f)
      i += 1
      lines->add(i < len(names) ? '    },' : '    }')
    endfor
    lines->add('  }')
  endif
  lines->add('}')
  var path = LockPath()
  mkdir(fnamemodify(path, ':h'), 'p')
  writefile(lines, path)
enddef

# ------------------------------------------------------------------ install

def ScheduleInstall()
  if empty(pending_install)
    return
  endif
  if v:vim_did_enter
    StartInstall()
  elseif !install_scheduled
    install_scheduled = true
    autocmd VimEnter * ++once StartInstall()
  endif
enddef

def StartInstall()
  install_scheduled = false
  if Busy()
    timer_start(500, (_) => StartInstall())
    return
  endif
  var names = pending_install->copy()
  pending_install = []
  if empty(names)
    return
  endif
  var targets = names->mapnew((_, n) => InstallTarget(n))
  installing = true

  if install_confirm && !confirm_always
    var text = targets->mapnew((_, t) => $'{t.name}  ({t.src})')->join("\n")
    var choice = confirm($"These plugins will be installed:\n\n{text}\n",
      "Proceed? &Yes\n&No\n&Always", 1, 'Question')
    if choice == 3
      confirm_always = true
    elseif choice != 1
      # Like vim.pack: what is not installed is not in the lockfile either
      for t in targets
        if lock.plugins->has_key(t.name)
          lock.plugins->remove(t.name)
        endif
        if plugins->has_key(t.name)
          plugins[t.name].status = 'skipped'
        endif
      endfor
      LockWrite()
      installing = false
      return
    endif
  endif

  Fire('MicroPackChangedPre', targets->mapnew((_, t) => EventTarget(t.name)), 'install')
  var tasks = targets->mapnew((_, t) => InstallTask(t))
  RunBatch('Installing', tasks, (done) => AfterInstall(targets, done))
enddef

def InstallTarget(name: string): dict<any>
  var t = plugins->has_key(name) ? plugins[name] : lock_installs[name]
  return {
    name: name,
    src: t.src,
    version: t.version,
    dir: $'{PackDir()}/{name}',
    rev: get(get(lock.plugins, name, {}), 'rev', ''),   # prefer the locked revision
  }
enddef

def InstallTask(t: dict<any>): dict<any>
  return {
    name: t.name,
    status: 'pending',
    msg: '',
    log: [],
    Run: (task, Done) => Install(t, task, Done),
  }
enddef

def Install(t: dict<any>, task: dict<any>, Done: func(bool))
  task.msg = 'cloning…'
  var clone = ['clone', '--progress', '--origin', 'origin']
  clone += t.src =~ '^file://' ? ['--no-hardlinks'] : ['--filter=blob:none']
  Git(task, clone + [t.src, t.dir], (ok: bool) => {
    if !ok
      Done(false)
      return
    endif
    task.msg = 'checking out…'
    var cmds = CheckoutCmds(t.dir, t.version, t.rev)
    cmds->add(['-C', t.dir, 'submodule', 'update', '--init', '--recursive'])
    GitSeq(task, cmds, Done)
  })
enddef

# Branches are checked out as local branches that track origin, so that a
# plugin you develop in place stays on its branch; tags and commits detach.
def CheckoutCmds(dir: string, version: string, rev: string): list<list<string>>
  var cmds: list<list<string>> = []
  if !empty(version)
    if IsRemoteBranch(dir, version)
      cmds->add(['-C', dir, 'checkout', '--quiet', '-B', version, '--track', $'origin/{version}'])
      if !empty(rev)
        cmds->add(['-C', dir, 'reset', '--hard', '--quiet', rev])
      endif
    else
      cmds->add(['-C', dir, 'checkout', '--quiet', empty(rev) ? version : rev])
    endif
  elseif !empty(rev)
    cmds->add(['-C', dir, 'reset', '--hard', '--quiet', rev])
  endif
  return cmds
enddef

def AfterInstall(targets: list<dict<any>>, tasks: list<dict<any>>)
  var installed: list<dict<any>> = []
  var i = 0
  for t in targets
    var ok = tasks[i].status ==# 'done'
    i += 1
    if ok
      var entry: dict<any> = {src: t.src, rev: HeadRev(t.dir)}
      if !empty(t.version)
        entry.version = t.version
      endif
      lock.plugins[t.name] = entry
      HelpTags(t.dir)
      installed->add(t)
      tasks[i - 1].msg = 'installed'
    else
      lock.plugins->remove(t.name)
      delete(t.dir, 'rf')   # never leave a half-installed plugin behind
      if plugins->has_key(t.name)
        plugins[t.name].status = 'error'
        plugins[t.name].log = tasks[i - 1].log[-3 :]
      endif
    endif
  endfor
  LockWrite()
  Fire('MicroPackChanged', installed->mapnew((_, t) => EventTarget(t.name)), 'install')

  # All of them are there now, whichever comes first: a plugin loads its
  # dependencies before itself
  for t in installed
    if plugins->has_key(t.name)
      plugins[t.name].installed = true
    endif
  endfor

  # Load what was just installed and is not lazy
  var before = AugroupsFor('FileType')
  var loaded_any = false
  for t in installed
    if !plugins->has_key(t.name)
      continue
    endif
    var p = plugins[t.name]
    if p.lazy && !get(p, 'want_load', false)
      SourceFtdetect(p)
    else
      SafeLoad(t.name)
      loaded_any = true
    endif
  endfor
  if loaded_any && !empty(&filetype)
    # Apply new ftplugins, syntax and FileType autocommands to the current buffer
    var groups = ['filetypeplugin', 'filetypeindent', 'syntaxset']
      + AugroupsFor('FileType')->filter((_, g) => index(before, g) < 0)
    for g in groups
      if exists($'#{g}#FileType')
        execute $'doautocmd <nomodeline> {g} FileType {&filetype}'
      endif
    endfor
  endif

  installing = false
  var failed = tasks->copy()->filter((_, task) => task.status ==# 'error')
  if !empty(failed)
    Notify($'micro.pack: {len(failed)} failed: {failed->mapnew((_, task) => task.name)->join(", ")}'
      .. '  (:MicroPack for details)', 'ErrorMsg')
  endif
enddef

# ------------------------------------------------------------------ update

def NewInfo(name: string): dict<any>
  var t = EventTarget(name)
  return {
    name: name,
    dir: t.path,
    src: t.spec.src,
    version: get(t.spec, 'version', ''),
    active: t.active,
    err: '',
    details: [],
    apply: [],
  }
enddef

def FetchTask(info: dict<any>, o: dict<any>): dict<any>
  return {
    name: info.name,
    status: 'pending',
    msg: '',
    log: [],
    Run: (task, Done) => Fetch(info, o, task, Done),
  }
enddef

def Fetch(info: dict<any>, o: dict<any>, task: dict<any>, Done: func(bool))
  # Follow a changed src: point origin to it
  var origin = GitOut(info.dir, ['remote', 'get-url', 'origin'])
  if !empty(info.src) && origin != info.src
    GitOut(info.dir, ['remote', 'set-url', 'origin', info.src])
    if lock.plugins->has_key(info.name)
      lock.plugins[info.name].src = info.src
    endif
  endif
  if o.offline
    task.msg = 'done'
    Done(true)
    return
  endif
  task.msg = 'fetching…'
  Git(task, ['-C', info.dir, 'fetch', '--progress', '--tags', '--force',
             '--recurse-submodules=yes', 'origin'], (ok: bool) => {
    if !ok
      info.err = task.log[-3 :]->join("\n")
    endif
    task.msg = ok ? 'fetched' : 'fetch failed'
    Done(ok)
  })
enddef

def AfterFetch(infos: list<dict<any>>, o: dict<any>)
  for info in infos
    if empty(info.err)
      Infer(info, o)
    endif
  endfor

  LockWrite()
  if o.force
    ApplyUpdates(infos->copy()->filter((_, i) => empty(i.err) && !empty(i.apply)))
    return
  endif
  if IsOpen()
    popup_close(winid)
  endif
  ShowConfirm(infos)
enddef

# Work out the current and target revisions, the changelog, and how to apply it
def Infer(info: dict<any>, o: dict<any>)
  var d = info.dir
  info.sha_head = HeadRev(d)
  info.branch = GitOut(d, ['symbolic-ref', '--quiet', '--short', 'HEAD'])

  # Which branch/tag/commit the spec asks for
  var ref = ''
  info.track = ''   # branch to keep checked out ('' for a tag or commit)
  if empty(info.version)
    var def_branch = GitOut(d, ['rev-parse', '--abbrev-ref', 'origin/HEAD'])
    if empty(def_branch)
      info.err = 'cannot find the default branch (origin/HEAD); reinstall the plugin'
      return
    endif
    info.version_str = def_branch->substitute('^origin/', '', '')
    info.track = info.version_str
    ref = 'origin/' .. info.version_str
  elseif IsRemoteBranch(d, info.version)
    info.version_str = info.version
    info.track = info.version
    ref = 'origin/' .. info.version
  else
    info.version_str = info.version
    ref = info.version
  endif

  if get(o, 'target', 'version') ==# 'lockfile'
    ref = get(get(lock.plugins, info.name, {}), 'rev', '')
    info.version_str = '*lockfile*'
    if empty(ref)
      info.err = 'no revision in the lockfile'
      return
    endif
  endif

  info.sha_target = GitOut(d, ['rev-list', '-1', ref])
  if empty(info.sha_target)
    info.err = $'`{info.version}` is not a branch/tag/commit. Available:'
      .. "\nTags: " .. GitOut(d, ['tag', '--list', '--sort=-v:refname'])->split("\n")->join(', ')
      .. "\nBranches: " .. Branches(d)->join(', ')
    return
  endif

  if info.sha_head !=# info.sha_target
    # Never touch local work
    if !empty(GitOut(d, ['status', '--porcelain', '--untracked-files=no']))
      info.err = 'has uncommitted changes: commit or stash them first'
      return
    endif
    if !empty(info.branch)
      var ahead = GitOut(d, ['rev-list', '--count', '@{upstream}..HEAD'])
      if empty(ahead)
        info.err = $'local branch `{info.branch}` has no upstream'
        return
      elseif ahead != '0'
        info.err = $'local branch `{info.branch}` has {ahead} unpushed commit(s): push them first'
        return
      endif
    endif

    if !empty(info.track)
      if info.branch !=# info.track
        info.apply->add(['checkout', '--quiet', '-B', info.track, '--track', 'origin/' .. info.track])
      endif
      info.apply->add(['reset', '--hard', '--quiet', info.sha_target])
    else
      info.apply->add(['checkout', '--quiet', info.sha_target])
    endif

    var range = $'{info.sha_head}...{info.sha_target}'
    var fmt = '--pretty=format:%m %h │ %s%d'
    var left = GitOut(d, ['log', fmt, '--topo-order', '--left-only', '--decorate-refs=refs/tags', range])
    var right = GitOut(d, ['log', fmt, '--topo-order', '--right-only', '--decorate-refs=refs/tags', range])
    info.details = split(left, "\n") + split(right, "\n")
  else
    info.details = NewerTags(d, info.sha_head)
  endif
enddef

# Semver tags newer than the last one at or before HEAD
def NewerTags(dir: string, head: string): list<string>
  var all = GitOut(dir, ['tag', '--list'])->split("\n")->filter((_, t) => IsSemver(t))
  if empty(all)
    return []
  endif
  var past = GitOut(dir, ['tag', '--list', '--no-contains', head])->split("\n")
    + GitOut(dir, ['tag', '--list', '--points-at', head])->split("\n")
  past->filter((_, t) => IsSemver(t))
  if !empty(past)
    var last = past->sort((a, b) => SemverCmp(a, b))[-1]
    all->filter((_, t) => SemverCmp(t, last) > 0)
  endif
  return all->sort((a, b) => SemverCmp(b, a))
enddef

def IsSemver(tag: string): bool
  return tag =~ '^v\=\d\+\.\d\+\.\d\+\%([-+].*\)\=$'
enddef

def SemverCmp(a: string, b: string): number
  var x = matchlist(a, '\(\d\+\)\.\(\d\+\)\.\(\d\+\)')[1 : 3]->mapnew((_, n) => str2nr(n))
  var y = matchlist(b, '\(\d\+\)\.\(\d\+\)\.\(\d\+\)')[1 : 3]->mapnew((_, n) => str2nr(n))
  for i in range(3)
    if x[i] != y[i]
      return x[i] > y[i] ? 1 : -1
    endif
  endfor
  return 0
enddef

def ApplyUpdates(infos: list<dict<any>>)
  if empty(infos)
    Notify('micro.pack: nothing to update', 'WarningMsg')
    return
  endif
  Fire('MicroPackChangedPre', infos->mapnew((_, i) => EventTarget(i.name)), 'update')
  var updated: list<dict<any>> = []
  var failed: list<string> = []
  for info in infos
    var ok = true
    for cmd in info.apply
      var out = system(GitCmdLine(info.dir, cmd))
      if v:shell_error != 0
        info.err = trim(out)
        ok = false
        break
      endif
    endfor
    if !ok
      failed->add(info.name)
      continue
    endif
    GitOut(info.dir, ['submodule', 'update', '--init', '--recursive'])
    if lock.plugins->has_key(info.name)
      lock.plugins[info.name].rev = HeadRev(info.dir)
    endif
    HelpTags(info.dir)
    updated->add(info)
  endfor
  LockWrite()
  WriteLog(updated)
  Fire('MicroPackChanged', updated->mapnew((_, i) => EventTarget(i.name)), 'update')

  if !empty(updated)
    Notify($'micro.pack: updated {updated->mapnew((_, i) => i.name)->join(", ")}. '
      .. 'Restart Vim to use the new code.')
  endif
  if !empty(failed)
    Notify($'micro.pack: update failed: {join(failed, ", ")}', 'ErrorMsg')
  endif
enddef

def WriteLog(infos: list<dict<any>>)
  if empty(infos)
    return
  endif
  var lines = [$'========== Update {strftime("%Y-%m-%d %H:%M:%S")} ==========']
    + FeedbackLines(infos, true) + ['']
  mkdir(fnamemodify(opts.log, ':h'), 'p')
  writefile(lines, opts.log, 'a')
enddef

# ------------------------------------------------------------------ confirmation buffer

def FeedbackBlock(info: dict<any>): list<string>
  var suffix = info.active ? '' : ' (not active)'
  var lines = [$'## {info.name}{suffix}', '']
  if !empty(info.err)
    return lines + split(info.err, "\n")->mapnew((_, l) => ' ' .. l)
  endif
  var vsuffix = empty(get(info, 'version_str', '')) ? '' : $' ({info.version_str})'
  if info.sha_head ==# info.sha_target
    lines += [
      'Path:     ' .. info.dir,
      'Source:   ' .. info.src,
      'Revision: ' .. info.sha_target .. vsuffix,
    ]
    if !empty(info.details)
      lines += ['', 'Available newer versions:'] + info.details->mapnew((_, t) => '• ' .. t)
    endif
  else
    lines += [
      'Path:            ' .. info.dir,
      'Source:          ' .. info.src,
      'Revision before: ' .. info.sha_head,
      'Revision after:  ' .. info.sha_target .. vsuffix,
      '',
      'Pending updates:',
    ] + info.details
  endif
  return lines
enddef

def FeedbackLines(infos: list<dict<any>>, skip_same: bool): list<string>
  var groups = {Error: [], Update: [], Same: []}
  for info in infos
    var g = !empty(info.err) ? 'Error' : info.sha_head !=# info.sha_target ? 'Update' : 'Same'
    groups[g]->add(FeedbackBlock(info))
  endfor
  var lines: list<string> = []
  for g in ['Error', 'Update', 'Same']
    if empty(groups[g]) || g ==# 'Same' && skip_same
      continue
    endif
    var header = $'# {g}'
    if !empty(lines)
      lines->add('')
    endif
    lines->add(header .. ' ' .. repeat('─', 79 - strchars(header)))
    for block in groups[g]
      lines += [''] + block
    endfor
  endfor
  return lines
enddef

def ShowConfirm(infos: list<dict<any>>)
  tabnew
  var bufnr = bufnr()
  execute 'silent file ' .. fnameescape($'micro-pack://confirm#{bufnr}')
  setline(1, FeedbackLines(infos, false))
  confirm_infos[bufnr] = infos
  setlocal buftype=acwrite bufhidden=wipe noswapfile nobuflisted nomodified
  setlocal filetype=micro-pack
  ConfirmSyntax()
  nnoremap <buffer> <silent> ]] <ScriptCmd>search('^## ', 'W')<CR>
  nnoremap <buffer> <silent> [[ <ScriptCmd>search('^## ', 'bW')<CR>
  autocmd BufWriteCmd <buffer> ++nested ConfirmWrite(str2nr(expand('<abuf>')))
  autocmd BufWipeout <buffer> ConfirmForget(str2nr(expand('<abuf>')))
  normal! gg
  echo 'micro.pack: :write to apply the updates (delete a plugin section to skip it), :quit to cancel'
enddef

def ConfirmWrite(bufnr: number)
  # Update what is still listed under "# Update" (deleted sections are skipped)
  var wanted: dict<bool> = {}
  var in_update = false
  for line in getbufline(bufnr, 1, '$')
    var group = matchstr(line, '^# \zs\S\+')
    if !empty(group)
      in_update = group ==# 'Update'
    endif
    var name = matchstr(line, '^## \zs.\+')
    if !empty(name) && in_update
      wanted[name->substitute(' (not active)$', '', '')] = true
    endif
  endfor
  var infos = get(confirm_infos, bufnr, [])
    ->copy()
    ->filter((_, i) => has_key(wanted, i.name) && empty(i.err) && !empty(i.apply))
  setbufvar(bufnr, '&modified', false)
  timer_start(0, (_) => execute($'silent! bwipeout! {bufnr}'))
  ApplyUpdates(infos)
enddef

def ConfirmForget(bufnr: number)
  if confirm_infos->has_key(bufnr)
    confirm_infos->remove(bufnr)
  endif
enddef

def ConfirmSyntax()
  syntax clear
  syntax match MicroPackHeader /^# .*/
  syntax match MicroPackPlugin /^## .*/
  syntax match MicroPackLabel /^\%(Path\|Source\|Revision\%( before\| after\)\=\|Pending updates\|Available newer versions\):/
  syntax match MicroPackAdded /^> \x\+/
  syntax match MicroPackRemoved /^< \x\+/
  syntax match MicroPackTag /(tag: [^)]*)$/
  syntax match MicroPackTag /^• .*/
  b:current_syntax = 'micro-pack'
enddef

# ------------------------------------------------------------------ git

def GitCmdLine(dir: string, args: list<string>): string
  return (['git', '-C', dir] + args)->mapnew((_, a) => shellescape(a))->join(' ')
enddef

# Run git synchronously; stdout without the trailing newline, '' on failure
def GitOut(dir: string, args: list<string>): string
  var out = system(GitCmdLine(dir, args))
  return v:shell_error == 0 ? out->substitute('\n\+$', '', '') : ''
enddef

def HeadRev(dir: string): string
  return GitOut(dir, ['rev-list', '-1', 'HEAD'])
enddef

def IsRemoteBranch(dir: string, name: string): bool
  system(GitCmdLine(dir, ['show-ref', '--verify', '--quiet', $'refs/remotes/origin/{name}']))
  return v:shell_error == 0
enddef

def Branches(dir: string): list<string>
  var def_branch = GitOut(dir, ['rev-parse', '--abbrev-ref', 'origin/HEAD'])->substitute('^origin/', '', '')
  var all = GitOut(dir, ['branch', '--remote', '--list', '--format=%(refname:short)', '--', 'origin/**'])
    ->split("\n")
    ->mapnew((_, b) => b->substitute('^origin/', '', ''))
    ->filter((_, b) => b !=# 'HEAD' && b !=# def_branch)
  return empty(def_branch) ? all : [def_branch] + all
enddef

def HelpTags(dir: string)
  if isdirectory($'{dir}/doc')
    silent! execute 'helptags ' .. fnameescape($'{dir}/doc')
  endif
enddef

# Run git asynchronously; progress goes to the task (shown in the popup)
def Git(task: dict<any>, args: list<string>, Cb: func(bool))
  var job = job_start(['git'] + args, {
    in_io: 'null',
    out_mode: 'raw',
    err_mode: 'raw',
    env: {GIT_TERMINAL_PROMPT: '0'},
    out_cb: (_, msg) => Progress(task, msg),
    err_cb: (_, msg) => Progress(task, msg),
    exit_cb: (_, code) => Cb(code == 0),
  })
  if job_status(job) ==# 'fail'
    task.log->add('could not start git')
    Cb(false)
  endif
enddef

def GitSeq(task: dict<any>, cmds: list<list<string>>, Cb: func(bool))
  if empty(cmds)
    Cb(true)
    return
  endif
  Git(task, cmds[0], (ok: bool) => {
    if ok
      GitSeq(task, cmds[1 :], Cb)
    else
      Cb(false)
    endif
  })
enddef

# git separates progress updates with \r
def Progress(task: dict<any>, msg: string)
  for line in split(msg, '[\r\n]\+')
    var l = trim(line)
    if !empty(l)
      task.msg = l
      task.log->add(l)
    endif
  endfor
  if len(task.log) > 50
    task.log = task.log[-50 :]
  endif
  Render()
enddef

# ------------------------------------------------------------------ jobs

def RunBatch(title: string, tasks: list<dict<any>>, OnDone: func(list<dict<any>>))
  batch = {title: title, tasks: tasks, queue: tasks->copy(), running: 0, done: false, OnDone: OnDone}
  Open()
  view = 'batch'
  popup_setoptions(winid, {mapping: true})
  if timer == 0
    timer = timer_start(80, Tick, {repeat: -1})
  endif
  Pump()
enddef

def Pump()
  while batch.running < opts.jobs && !empty(batch.queue)
    StartTask(batch.queue->remove(0))
  endwhile
  Render()
  if batch.running == 0 && empty(batch.queue) && !batch.done
    batch.done = true
    call(batch.OnDone, [batch.tasks])
    Render()
    # Mappings are off while the popup is up: don't keep it around for
    # nothing. Close it after a successful batch; keep it on errors.
    if batch.tasks->copy()->filter((_, t) => t.status ==# 'error')->empty()
      timer_start(2000, (_) => CloseBatchPopup())
    endif
  endif
enddef

def StartTask(task: dict<any>)
  task.status = 'running'
  batch.running += 1
  call(task.Run, [task, (ok: bool) => TaskDone(task, ok)])
enddef

def CloseBatchPopup()
  if IsOpen() && view ==# 'batch' && !Busy()
    popup_close(winid)
  endif
enddef

def TaskDone(task: dict<any>, ok: bool)
  batch.running -= 1
  task.status = ok ? 'done' : 'error'
  Pump()
enddef

def Busy(): bool
  return !empty(batch) && !batch.done
enddef

# ------------------------------------------------------------------ events

# Everything a hook needs: g:micro_pack_event = {kind, active, spec, path}
def EventTarget(name: string): dict<any>
  var path = $'{PackDir()}/{name}'
  if plugins->has_key(name)
    var p = plugins[name]
    var spec = {name: name, src: p.src}
    if !empty(p.version)
      spec.version = p.version
    endif
    if p.spec->has_key('data')
      spec.data = p.spec.data
    endif
    return {name: name, active: true, spec: spec, path: path}
  endif
  var lp = get(lock.plugins, name, get(lock_installs, name, {}))
  var spec = {name: name, src: get(lp, 'src', '')}
  if !empty(get(lp, 'version', ''))
    spec.version = lp.version
  endif
  return {name: name, active: false, spec: spec, path: path}
enddef

def Fire(event: string, targets: list<dict<any>>, kind: string)
  if !exists($'#User#{event}')
    return
  endif
  for t in targets
    g:micro_pack_event = {kind: kind, active: t.active, spec: deepcopy(t.spec), path: t.path}
    try
      execute $'doautocmd <nomodeline> User {event}'
    catch
      Notify($'micro.pack: {event} ({t.name}): {v:exception}', 'ErrorMsg')
    endtry
  endfor
  if exists('g:micro_pack_event')
    unlet g:micro_pack_event
  endif
enddef

# ------------------------------------------------------------------ helpers

def ManagedNames(names: list<string>): list<string>
  var dir = PackDir()
  var all = isdirectory(dir) ? readdir(dir, (n) => isdirectory($'{dir}/{n}'))->sort() : []
  if empty(names)
    return all
  endif
  var unknown = names->copy()->filter((_, n) => index(all, n) < 0)
  if !empty(unknown)
    Notify($'micro.pack: not installed: {join(unknown, ", ")}', 'ErrorMsg')
  endif
  return names->copy()->filter((_, n) => index(all, n) >= 0)
enddef

def Inactive(): list<string>
  return ManagedNames([])->filter((_, n) => !plugins->has_key(n))
enddef

# Messages during startup would end in a hit-enter prompt; show them later
def Notify(msg: string, hl: string = 'None')
  if v:vim_did_enter
    execute 'echohl ' .. hl
    echomsg msg
    echohl None
  else
    if empty(deferred)
      autocmd VimEnter * ++once timer_start(0, (_) => FlushNotify())
    endif
    deferred->add([msg, hl])
  endif
enddef

def FlushNotify()
  for [msg, hl] in deferred
    execute 'echohl ' .. hl
    echomsg msg
    echohl None
  endfor
  deferred = []
enddef

# ------------------------------------------------------------------ popup

def IsOpen(): bool
  return winid != 0 && !empty(popup_getpos(winid))
enddef

def Render()
  if IsOpen()
    popup_settext(winid, Lines())
  endif
enddef

def Tick(t: number)
  frame = (frame + 1) % len(spinner)
  Render()
  if !Busy()
    timer_stop(t)
    timer = 0
  endif
enddef

def Filter(id: number, key: string): bool
  if key ==# 'q' || key == "\<Esc>"
    popup_close(id)
    return true
  endif
  if view !=# 'overview'
    return false   # installing/updating: keys go to the editor
  endif
  # Overview: every key belongs to the popup, nothing reaches the buffer
  if key ==# 'U'
    popup_close(id)
    timer_start(0, (_) => Update())
  elseif key ==# 'X'
    timer_start(0, (_) => DeleteInactive())
  elseif key ==# 'j' || key == "\<Down>"
    Scroll(id, 1)
  elseif key ==# 'k' || key == "\<Up>"
    Scroll(id, -1)
  elseif key == "\<C-d>"
    Scroll(id, winheight(id) / 2)
  elseif key == "\<C-u>"
    Scroll(id, -winheight(id) / 2)
  elseif key ==# 'g'
    Scroll(id, -line('$', id))
  elseif key ==# 'G'
    Scroll(id, line('$', id))
  endif
  return true
enddef

def Scroll(id: number, delta: number)
  var first = max([1, popup_getoptions(id).firstline])
  var last = max([1, line('$', id) - winheight(id) + 1])
  popup_setoptions(id, {firstline: min([max([1, first + delta]), last])})
enddef

def DeleteInactive()
  var names = Inactive()
  if empty(names)
    Notify('micro.pack: no inactive plugins')
  elseif confirm($"Delete inactive plugins?\n\n{join(names, "\n")}\n", "&Yes\n&No", 2) == 1
    Del(names)
  endif
enddef

def Line(text: string, props: list<list<any>> = []): dict<any>
  # props: [[col, length, type], ...]
  return {text: text, props: props->mapnew((_, p) => ({col: p[0], length: p[1], type: p[2]}))}
enddef

def Row(icon: string, hl: string, name: string, width: number, msg: string): dict<any>
  var prefix = $'  {icon} {name}{repeat(' ', width - strdisplaywidth(name))}  '
  var props = [[3, strlen(icon), hl]]
  if !empty(msg)
    props->add([strlen(prefix) + 1, strlen(msg), 'MicroPackDim'])
  endif
  return Line(prefix .. msg, props)
enddef

def Section(title: string): dict<any>
  return Line(title, [[1, strlen(title), 'MicroPackSection']])
enddef

def ErrorLines(log: list<string>): list<dict<any>>
  return log[-3 :]->mapnew((_, l) => Line($'      {l}', [[7, strlen(l), 'MicroPackErr']]))
enddef

def Lines(): list<dict<any>>
  return view ==# 'batch' && !empty(batch) ? BatchLines() : OverviewLines()
enddef

const task_icons = {
  pending: ['○', 'MicroPackDim'],
  done: ['✓', 'MicroPackOk'],
  error: ['✗', 'MicroPackErr'],
}

def BatchLines(): list<dict<any>>
  var total = len(batch.tasks)
  var ok = batch.tasks->copy()->filter((_, t) => t.status ==# 'done')->len()
  var head = batch.done ? $'{batch.title}: {ok}/{total} done' : $'{spinner[frame]} {batch.title}  {ok}/{total}'
  var lines = [Line(head, [[1, strlen(head), 'MicroPackTitle']]), Line('')]
  var width = batch.tasks->mapnew((_, t) => strdisplaywidth(t.name))->max()
  for t in batch.tasks
    var [icon, hl] = t.status ==# 'running' ? [spinner[frame], 'MicroPackRun'] : task_icons[t.status]
    lines->add(Row(icon, hl, t.name, width, t.msg))
    if t.status ==# 'error'
      lines += ErrorLines(t.log)
    endif
  endfor
  lines += [Line(''), Line('  q close', [[3, 1, 'MicroPackKey']])]
  return lines
enddef

def TriggerText(p: dict<any>): string
  var parts: list<string> = []
  if !empty(p.cmd)
    parts->add('cmd ' .. join(p.cmd, ' '))
  endif
  if !empty(p.ft)
    parts->add('ft ' .. join(p.ft, ' '))
  endif
  if !empty(p.event)
    parts->add('event ' .. join(p.event, ' '))
  endif
  if !empty(p.keys)
    parts->add('keys ' .. p.keys->mapnew((_, k) => k.lhs)->join(' '))
  endif
  if empty(parts)
    parts->add(p.implicit ? 'dependency' : 'lazy')
  endif
  return join(parts, ' · ')
enddef

def OverviewLines(): list<dict<any>>
  var inactive = Inactive()
  var loaded = order->copy()->filter((_, n) => plugins[n].loaded)
  var waiting = order->copy()->filter((_, n) => !plugins[n].loaded && plugins[n].installed)
  var missing = order->copy()->filter((_, n) => !plugins[n].installed)
  var width = (order + inactive)->mapnew((_, n) => strdisplaywidth(n))->max()

  var head = $'Total {len(order) + len(inactive)}   Loaded {len(loaded)}   Lazy {len(waiting)}'
  var lines = [Line(head, [[1, strlen(head), 'MicroPackTitle']])]

  if !empty(loaded)
    lines += [Line(''), Section($'Loaded ({len(loaded)})')]
    for n in loaded
      lines->add(Row('●', 'MicroPackOk', n, width, ''))
    endfor
  endif
  if !empty(waiting)
    lines += [Line(''), Section($'Not loaded ({len(waiting)})')]
    for n in waiting
      lines->add(Row('○', 'MicroPackRun', n, width, TriggerText(plugins[n])))
    endfor
  endif
  if !empty(missing)
    lines += [Line(''), Section($'Not installed ({len(missing)})')]
    for n in missing
      var p = plugins[n]
      lines->add(Row('✗', 'MicroPackErr', n, width, p.status ==# 'skipped' ? 'install declined' : p.status))
      lines += ErrorLines(p.log)
    endfor
  endif
  if !empty(inactive)
    lines += [Line(''), Section($'Inactive ({len(inactive)})')]
    for n in inactive
      lines->add(Row('·', 'MicroPackDim', n, width, 'not in vimrc'))
    endfor
  endif

  var keys = '  U update   X delete inactive   j/k scroll   q close'
  lines += [Line(''), Line(keys, [[3, 1, 'MicroPackKey'], [14, 1, 'MicroPackKey'], [34, 3, 'MicroPackKey'], [48, 1, 'MicroPackKey']])]
  return lines
enddef

def SetupHighlights()
  const links = {
    MicroPackNormal: 'Normal',
    MicroPackBorder: 'Comment',
    MicroPackTitle: 'Title',
    MicroPackSection: 'Statement',
    MicroPackOk: 'String',
    MicroPackRun: 'Identifier',
    MicroPackDim: 'Comment',
    MicroPackErr: 'ErrorMsg',
    MicroPackKey: 'Special',
    MicroPackHeader: 'Title',
    MicroPackPlugin: 'Function',
    MicroPackLabel: 'Identifier',
    MicroPackAdded: hlexists('Added') ? 'Added' : 'String',
    MicroPackRemoved: hlexists('Removed') ? 'Removed' : 'WarningMsg',
    MicroPackTag: 'Special',
  }
  for [group, target] in items(links)
    execute $'highlight default link {group} {target}'
    if group !~ 'Normal\|Border\|Header\|Plugin\|Label\|Added\|Removed\|Tag'
        && empty(prop_type_get(group))
      prop_type_add(group, {highlight: group})
    endif
  endfor
enddef
