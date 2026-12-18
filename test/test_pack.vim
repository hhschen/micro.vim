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
