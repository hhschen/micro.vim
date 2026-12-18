vim9script
# Plain text edits for the fake server (UTF-32 = byte columns for ASCII)
export def ApplyTextEdits(bnr: number, edits: list<dict<any>>)
  for e in edits->copy()->sort((a, b) => a.range.start.line != b.range.start.line
      ? b.range.start.line - a.range.start.line
      : b.range.start.character - a.range.start.character)
    const [s, t] = [e.range.start, e.range.end]
    const head = strpart(getline(s.line + 1), 0, s.character)
    const tail = strpart(getline(t.line + 1), t.character)
    var lines = split(e.newText, "\n", true)
    lines[0] = head .. lines[0]
    lines[-1] ..= tail
    if t.line > s.line
      deletebufline(bnr, s.line + 2, t.line + 1)
    endif
    setline(s.line + 1, lines[0])
    if len(lines) > 1
      append(s.line + 1, lines[1 :])
    endif
  endfor
enddef
