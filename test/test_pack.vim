vim9script
# Tests for micro.pack, without network access.

import autoload 'micro/pack.vim'

# A local git repo stands in for a remote plugin; it is "installed" by
# putting a copy where micro.pack expects it, so nothing is cloned.
def g:Test_pack_lazy_cmd_loads_plugin()
  const tmp = tempname()
  const src = tmp .. '/src/fakeplug'
  mkdir(src .. '/plugin', 'p')
  writefile(['vim9script', 'g:fakeplug_loaded = 1',
    'command FakePlug g:fakeplug_ran = 1'], src .. '/plugin/fakeplug.vim')
  const git = 'git -c user.name=t -c user.email=t@t -c init.defaultBranch=main'
  system($'cd {shellescape(src)} && {git} init -q && {git} add . && {git} commit -qm init')
  assert_equal(0, v:shell_error, 'git setup failed')
  system($'git clone -q {shellescape(src)} {shellescape(tmp .. "/root/pack/micro/opt/fakeplug")}')

  pack.Setup({root: tmp .. '/root', lockfile: tmp .. '/lock.json', log: tmp .. '/log'})
  pack.Add([{src: src, name: 'fakeplug', cmd: 'FakePlug'}], {confirm: false})

  assert_false(exists('g:fakeplug_loaded'), 'lazy plugin loaded too early')
  assert_equal(2, exists(':FakePlug'), 'lazy command stub missing')
  execute 'FakePlug'   # defined at runtime, so not compiled into this function
  assert_equal(1, get(g:, 'fakeplug_loaded', 0), 'plugin not loaded by its command')
  assert_equal(1, get(g:, 'fakeplug_ran', 0), 'command not run after loading')
  assert_true(filereadable(tmp .. '/lock.json'), 'lockfile not written')
  delete(tmp, 'rf')
enddef

# pack.Add() from after/plugin/ runs after load-plugins: a plugin that is not
# lazy must still get its plugin/ files sourced. Needs a real startup, so it
# runs in a child Vim.
def g:Test_pack_add_from_after_plugin_loads_plugin()
  const tmp = tempname()
  const src = tmp .. '/src/fakeplug'
  mkdir(src .. '/plugin', 'p')
  writefile(['vim9script', $'writefile(["loaded"], "{tmp}/loaded")'],
    src .. '/plugin/fakeplug.vim')
  const git = 'git -c user.name=t -c user.email=t@t -c init.defaultBranch=main'
  system($'cd {shellescape(src)} && {git} init -q && {git} add . && {git} commit -qm init')
  assert_equal(0, v:shell_error, 'git setup failed')
  system($'git clone -q {shellescape(src)} {shellescape(tmp .. "/root/pack/micro/opt/fakeplug")}')

  const micro = fnamemodify(expand('<script>'), ':p:h:h')
  const cfg = tmp .. '/cfg'
  mkdir(cfg .. '/after/plugin', 'p')
  writefile(['vim9script', $'&runtimepath = "{micro},{cfg},{cfg}/after," .. &runtimepath',
    'import autoload "micro/pack.vim"',
    $'pack.Setup({{root: "{tmp}/root", lockfile: "{tmp}/lock.json", log: "{tmp}/log"}})'],
    cfg .. '/vimrc')
  writefile(['vim9script', 'import autoload "micro/pack.vim"',
    $'pack.Add([{{src: "{src}", name: "fakeplug"}}], {{confirm: false}})'],
    cfg .. '/after/plugin/fakeplug.vim')
  system($'{shellescape(v:progpath)} -Nu {shellescape(cfg .. "/vimrc")} -i NONE -es -c "qa!" </dev/null')
  assert_true(filereadable(tmp .. '/loaded'), 'plugin added from after/plugin not loaded')
  delete(tmp, 'rf')
enddef

# Run vimrc lines in a child Vim that manages plugins made of files
# ({name: {path: lines}}) in local git repos under tmp/src. Those in
# installed are on disk already. Returns the lines written to tmp/out.
def RunPack(tmp: string, repos: dict<dict<list<string>>>, installed: list<string>, vimrc: list<string>): list<string>
  const git = 'git -c user.name=t -c user.email=t@t -c init.defaultBranch=main'
  for [name, files] in items(repos)
    const src = $'{tmp}/src/{name}'
    for [path, lines] in items(files)
      mkdir(fnamemodify($'{src}/{path}', ':h'), 'p')
      writefile(lines, $'{src}/{path}')
    endfor
    system($'cd {shellescape(src)} && {git} init -q && {git} add . && {git} commit -qm init')
    assert_equal(0, v:shell_error, 'git setup failed')
    if index(installed, name) >= 0
      system($'git clone -q {shellescape(src)} {shellescape($"{tmp}/root/pack/micro/opt/{name}")}')
    endif
  endfor
  const micro = fnamemodify(expand('<script>'), ':p:h:h')
  writefile(['vim9script', $'&runtimepath = "{micro}," .. $VIMRUNTIME', '&packpath = $VIMRUNTIME',
    $'const tmp = "{tmp}"',
    'def g:Out(s: string)', '  writefile([s], tmp .. "/out", "a")', 'enddef',
    'import autoload "micro/pack.vim"',
    'pack.Setup({root: tmp .. "/root", lockfile: tmp .. "/lock.json", log: tmp .. "/log"})']
    + vimrc, tmp .. '/vimrc')
  # A job: its stdin stays open, else Vim exits as soon as it waits for a key
  const job = job_start([v:progpath, '-Nu', tmp .. '/vimrc', '-i', 'NONE', '-n', '--not-a-term'],
    {in_io: 'pipe', out_io: 'null', err_io: 'null'})
  const start = reltime()
  while job_status(job) == 'run' && reltimefloat(reltime(start)) < 10
    sleep 10m
  endwhile
  job_stop(job, 'kill')
  return filereadable(tmp .. '/out') ? readfile(tmp .. '/out') : []
enddef

# After VimEnter: wait until Cond, then run the lines and quit
def Finally(cond: string, lines: list<string>): list<string>
  return ['def Finish()', '  for _ in range(300)', $'    if {cond}', '      break', '    endif',
    '    sleep 10m', '  endfor'] + lines + ['  qall!', 'enddef', 'autocmd VimEnter * ++nested Finish()']
enddef

# On a new machine the lockfile gives the plugins by name; the dependency
# (last by name) is loaded before the plugin that needs it all the same
def g:Test_pack_install_from_lockfile_loads_dependency_first()
  const tmp = tempname()
  mkdir(tmp, 'p')
  const repos = {aaa: {'plugin/aaa.vim': ['call g:Out("aaa")']}, zzz: {'plugin/zzz.vim': ['call g:Out("zzz")']}}
  const spec = 'pack.Add([{src: tmp .. "/src/aaa", dependencies: [tmp .. "/src/zzz"]}], {confirm: false})'
  const wait = 'filereadable(tmp .. "/out") && len(readfile(tmp .. "/out")) == 2'
  assert_equal(['zzz', 'aaa'], RunPack(tmp, repos, [], [spec] + Finally(wait, [])))
  assert_true(filereadable(tmp .. '/lock.json'))
  delete(tmp .. '/root', 'rf')
  delete(tmp .. '/out')
  assert_equal(['zzz', 'aaa'], RunPack(tmp, {}, [], [spec] + Finally(wait, [])))
  delete(tmp, 'rf')
enddef

# The spec of a plugin first seen as a dependency counts as a whole
def g:Test_pack_explicit_spec_after_dependency()
  const tmp = tempname()
  mkdir(tmp, 'p')
  const res = RunPack(tmp, {main: {f: ['']}, lib: {f: ['']}, sub: {f: ['']}}, ['main', 'lib', 'sub'],
    ['pack.Add([{src: tmp .. "/src/main", dependencies: [tmp .. "/src/lib"]},',
    '  {src: tmp .. "/src/lib", version: "main", dependencies: [tmp .. "/src/sub"]}])']
    + Finally('true', ['  g:Out(string(pack.Get(["lib"], {info: false})[0].spec->get("version", "")))',
    '  g:Out(string(&runtimepath =~ "opt/sub"))']))
  assert_equal(["'main'", 'true'], res)
  delete(tmp, 'rf')
enddef

def g:Test_pack_event_list()
  const tmp = tempname()
  mkdir(tmp, 'p')
  writefile(['x'], tmp .. '/a.md')
  const res = RunPack(tmp, {ev: {'plugin/ev.vim': ['augroup Ev', 'autocmd BufReadPost * call g:Out("read")', 'augroup END']}}, ['ev'],
    ['pack.Add([{src: tmp .. "/src/ev", event: "BufReadPost,BufNewFile *.md"}])']
    + Finally('true', ['  execute "edit" tmp .. "/a.md"', '  g:Out("end")']))
  assert_equal(['read', 'end'], res)
  delete(tmp, 'rf')
enddef

# One dict where a list of dicts would do
def g:Test_pack_single_dict_for_keys_and_dependencies()
  const tmp = tempname()
  mkdir(tmp, 'p')
  const res = RunPack(tmp, {k: {f: ['']}, dep: {f: ['']}}, ['k', 'dep'],
    ['pack.Add([{src: tmp .. "/src/k", keys: {lhs: "gz", rhs: ":call g:Out(1)<CR>"}, dependencies: {src: tmp .. "/src/dep"}}])']
    + Finally('true', ['  g:Out(string(pack.Get(["k"], {info: false})[0].lazy))',
    '  g:Out(string(pack.Get(["dep"], {info: false})[0].active))']))
  assert_equal(['true', 'true'], res)
  delete(tmp, 'rf')
enddef

# Keys typed after a lazy mapping come after its replay
def g:Test_pack_lazy_keys_order()
  const tmp = tempname()
  mkdir(tmp, 'p')
  const res = RunPack(tmp, {k: {f: ['']}}, ['k'],
    ['pack.Add([{src: tmp .. "/src/k", keys: [{lhs: "gz", rhs: "dw"}]}])']
    + Finally('true', ['  setline(1, "one two")', '  feedkeys("gzix", "xt")', '  g:Out(getline(1))']))
  assert_equal(['xtwo'], res)
  delete(tmp, 'rf')
enddef

def g:Test_pack_src_with_tilde()
  const tmp = tempname()
  mkdir(tmp, 'p')
  const res = RunPack(tmp, {home: {'plugin/home.vim': ['call g:Out("loaded")']}}, [],
    ['$HOME = tmp', 'pack.Add(["~/src/home"], {confirm: false})']
    + Finally('filereadable(tmp .. "/out")', []))
  assert_equal(['loaded'], res)
  delete(tmp, 'rf')
enddef
