vim9script
export def DoCommand(server: dict<any>, cmd: dict<any>)
  g:fake_lsp_command = cmd
enddef
