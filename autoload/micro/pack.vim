vim9script
# micro.pack — a tiny plugin manager for Vim 9.1+ (prototype)
#
#   import autoload 'micro/pack.vim'
#   pack.Add([
#     'tpope/vim-fugitive',
#     {src: 'https://github.com/junegunn/fzf.vim', version: 'master'},
#   ])
#
# Plugins live in {root}/pack/micro/opt/{name} and are loaded with :packadd.

if v:version < 901
  echoerr 'micro.pack requires Vim 9.1+'
  finish
endif

const data_home = empty($XDG_DATA_HOME) ? expand('~/.local/share') : $XDG_DATA_HOME

# User options: set before the first Add(), e.g. pack.opts.jobs = 4
export var opts: dict<any> = {
  root: $'{data_home}/vim/site',
  jobs: 8,
}

# ---------------------------------------------------------------- state

var plugins: dict<dict<any>> = {}   # name -> spec + runtime state
var order: list<string> = []        # names, in the order they were added
var queue: list<string> = []        # names waiting to be cloned
var running = 0                     # git jobs in flight

var winid = 0
var timer = 0
var frame = 0
const spinner = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏']

# ---------------------------------------------------------------- public API

# Add plugins: install missing ones (async), load the rest right away.
# A spec is a string (URL or 'owner/repo') or a dict:
#   src      URL or 'owner/repo'                         (required)
#   name     directory name                              (default: repo name)
#   version  branch, tag or commit to check out          (default: remote HEAD)
#   init     func, run before the plugin is loaded
#   config   func, run after the plugin is loaded
export def Add(specs: list<any>)
  EnsurePackpath()
  var missing: list<string> = []
  for raw in specs
    var p = Normalize(raw)
    if plugins->has_key(p.name)
      continue
    endif
    p->extend({
      dir: $'{PackDir()}/{p.name}',
      status: 'pending',
      msg: '',
      log: [],
      loaded: false,
    })
    plugins[p.name] = p
    order->add(p.name)
    if isdirectory(p.dir)
      p.status = 'installed'
      SafeLoad(p.name)
    else
      missing->add(p.name)
    endif
  endfor
  if !empty(missing)
    Install(missing)
  endif
enddef

# Snapshot of every known plugin and its state.
export def Get(): list<dict<any>>
  return order->mapnew((_, n) => plugins[n]->copy())
enddef

# Open the status window.
export def Open()
  if IsOpen()
    return
  endif
  SetupHighlights()
  winid = popup_create(Lines(), {
    title: ' micro.pack ',
    pos: 'center',
    minwidth: 60,
    maxwidth: &columns - 8,
    maxheight: &lines - 6,
    padding: [0, 1, 0, 1],
    border: [],
    borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
    highlight: 'MicroPackNormal',
    borderhighlight: ['MicroPackBorder'],
    mapping: false,
    filter: Filter,
    callback: (id, result) => {
      winid = 0
    },
  })
enddef

command! -bar MicroPack Open()

# ---------------------------------------------------------------- specs

def PackDir(): string
  return $'{opts.root}/pack/micro/opt'
enddef

def EnsurePackpath()
  mkdir(PackDir(), 'p')
  if index(split(&packpath, ','), opts.root) < 0
    &packpath = $'{opts.root},{&packpath}'
  endif
enddef

def Normalize(spec: any): dict<any>
  var s: dict<any> = type(spec) == v:t_string ? {src: spec} : copy(spec)
  if !s->has_key('src')
    throw $'micro.pack: spec without src: {string(spec)}'
  endif
  # 'owner/repo' shorthand -> GitHub
  if s.src !~ '^\%(\a\+://\|git@\|/\|\~\)'
    s.src = $'https://github.com/{s.src}'
  endif
  if !s->has_key('name')
    s.name = fnamemodify(s.src, ':t')->substitute('\.git$', '', '')
  endif
  return s
enddef

# ---------------------------------------------------------------- loading

def Load(name: string)
  var p = plugins[name]
  if p.loaded
    return
  endif
  p.loaded = true
  if p->has_key('init')
    call(p.init, [])
  endif
  # During startup `packadd!` only puts it on 'runtimepath'; Vim then sources
  # plugin/ files in its normal load step. Later on we must source them now.
  execute (has('vim_starting') ? 'packadd! ' : 'packadd ') .. fnameescape(name)
  if p->has_key('config')
    call(p.config, [])
  endif
enddef

def SafeLoad(name: string)
  try
    Load(name)
  catch
    var p = plugins[name]
    p.status = 'error'
    p.msg = 'load failed'
    p.log = [v:exception]
    echohl ErrorMsg
    echomsg $'micro.pack: {name}: {v:exception}'
    echohl None
  endtry
enddef

# ---------------------------------------------------------------- install

def Install(names: list<string>)
  queue += names
  if v:vim_did_enter
    Open()
  else
    autocmd VimEnter * ++once Open()
  endif
  if timer == 0
    timer = timer_start(80, Tick, {repeat: -1})
  endif
  StartNext()
enddef

def StartNext()
  while running < opts.jobs && !empty(queue)
    Clone(queue->remove(0))
  endwhile
  Render()
  if running == 0 && empty(queue)
    Finish()
  endif
enddef

def Clone(name: string)
  var p = plugins[name]
  p.status = 'running'
  p.msg = 'cloning…'
  running += 1
  Git(name, ['clone', '--progress', '--filter=blob:none',
             '--recurse-submodules', '--shallow-submodules', p.src, p.dir],
      (ok: bool) => AfterClone(name, ok))
enddef

def AfterClone(name: string, ok: bool)
  var p = plugins[name]
  if ok && p->has_key('version')
    p.msg = $'checkout {p.version}'
    Render()
    Git(name, ['-C', p.dir, 'checkout', '--quiet', p.version],
        (ok2: bool) => Done(name, ok2))
  else
    Done(name, ok)
  endif
enddef

def Done(name: string, ok: bool)
  var p = plugins[name]
  running -= 1
  if ok
    p.status = 'installed'
    p.msg = 'installed'
    SafeLoad(name)
  else
    p.status = 'error'
    p.msg = 'failed'
    if isdirectory(p.dir)
      delete(p.dir, 'rf')   # don't leave a half-cloned repo behind
    endif
  endif
  StartNext()
enddef

def Git(name: string, args: list<string>, OnExit: func(bool))
  var job = job_start(['git'] + args, {
    in_io: 'null',
    out_mode: 'raw',
    err_mode: 'raw',
    env: {GIT_TERMINAL_PROMPT: '0'},
    out_cb: (ch, msg) => Progress(name, msg),
    err_cb: (ch, msg) => Progress(name, msg),
    exit_cb: (j, code) => OnExit(code == 0),
  })
  if job_status(job) == 'fail'
    plugins[name].log->add('could not start git')
    OnExit(false)
  endif
enddef

# git prints progress separated by \r, so split on both \r and \n
def Progress(name: string, msg: string)
  var p = plugins[name]
  for line in split(msg, '[\r\n]\+')
    var l = trim(line)
    if !empty(l)
      p.msg = l
      p.log->add(l)
    endif
  endfor
  if len(p.log) > 50
    p.log = p.log[-50 :]
  endif
  Render()
enddef

def Finish()
  var failed = order->copy()->filter((_, n) => plugins[n].status == 'error')
  if empty(failed)
    echomsg 'micro.pack: done'
  else
    echohl ErrorMsg
    echomsg $'micro.pack: {len(failed)} failed: {join(failed, ", ")}  (:MicroPack for details)'
    echohl None
  endif
enddef

# ---------------------------------------------------------------- UI

const icons = {
  installed: ['✓', 'MicroPackOk'],
  pending: ['○', 'MicroPackDim'],
  error: ['✗', 'MicroPackErr'],
}

def Busy(): bool
  return running > 0 || !empty(queue)
enddef

def IsOpen(): bool
  return winid != 0 && !empty(popup_getpos(winid))
enddef

def Lines(): list<dict<any>>
  var total = len(order)
  var ok = order->copy()->filter((_, n) => plugins[n].status == 'installed')->len()
  var head = Busy()
    ? $'{spinner[frame]} Installing  {ok}/{total}'
    : $'Plugins  {ok}/{total}'
  var lines: list<dict<any>> = [
    {text: head, props: [{col: 1, length: strlen(head), type: 'MicroPackTitle'}]},
    {text: ''},
  ]

  var width = order->mapnew((_, n) => strdisplaywidth(n))->max()
  for name in order
    var p = plugins[name]
    var [icon, hl] = p.status == 'running'
      ? [spinner[frame], 'MicroPackRun']
      : icons[p.status]
    var prefix = $'  {icon} {name}{repeat(' ', width - strdisplaywidth(name))}  '
    var props = [{col: 3, length: strlen(icon), type: hl}]
    if !empty(p.msg)
      props->add({col: strlen(prefix) + 1, length: strlen(p.msg), type: 'MicroPackDim'})
    endif
    lines->add({text: prefix .. p.msg, props: props})
    if p.status == 'error'
      for l in p.log[-3 :]
        lines->add({text: $'      {l}',
                    props: [{col: 7, length: strlen(l), type: 'MicroPackErr'}]})
      endfor
    endif
  endfor

  lines->add({text: ''})
  lines->add({text: '  q close',
              props: [{col: 3, length: 1, type: 'MicroPackKey'}]})
  return lines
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
  if key == 'q' || key == "\<Esc>"
    popup_close(id)
    return true
  endif
  return false   # let every other key through to the editor
enddef

def SetupHighlights()
  const links = {
    MicroPackNormal: 'Normal',
    MicroPackBorder: 'Comment',
    MicroPackTitle: 'Title',
    MicroPackOk: 'String',
    MicroPackRun: 'Identifier',
    MicroPackDim: 'Comment',
    MicroPackErr: 'ErrorMsg',
    MicroPackKey: 'Special',
  }
  for [group, target] in items(links)
    execute $'highlight default link {group} {target}'
    if group !~ 'Normal\|Border' && empty(prop_type_get(group))
      prop_type_add(group, {highlight: group})
    endif
  endfor
enddef
