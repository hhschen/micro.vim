vim9script
# Smoke tests for micro.pick and micro.pack: they load and their entry
# points work, without network access.

import autoload 'micro/pack.vim'

def g:Test_pick_command_exists()
  assert_equal(2, exists(':Pick'))
  assert_notequal('', maparg('<Plug>(micro-pick-files)', 'n'))
enddef

def g:Test_pick_buffers_opens_and_closes()
  badd micro_pick_test_buffer
  const before = len(popup_list())
  execute "normal \<Plug>(micro-pick-buffers)"
  assert_true(len(popup_list()) > before, 'picker popup did not open')
  g:Type("\<Esc>")
  assert_equal(before, len(popup_list()), 'picker popup did not close')
  bwipe! micro_pick_test_buffer
enddef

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
