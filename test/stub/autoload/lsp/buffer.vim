vim9script
# A stand-in for yegappan/lsp in the micro.cmp tests: one fake server whose
# answers come from g:fake_lsp (method -> result) right away.

export def CurbufGetServers(): list<dict<any>>
  return get(g:, 'fake_lsp_on', false) ? [g:FakeServer()] : []
enddef
