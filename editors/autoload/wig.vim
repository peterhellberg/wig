" Wig completion and signature helpers for Vim/Neovim.
"
" Keep s:wex, s:std and their signature maps in sync with `wig builtins`.

let s:wex = [
      \ 'wex.WIDTH',
      \ 'wex.HEIGHT',
      \ 'wex.LEFT',
      \ 'wex.RIGHT',
      \ 'wex.UP',
      \ 'wex.DOWN',
      \ 'wex.Z',
      \ 'wex.X',
      \ 'wex.cls(',
      \ 'wex.pset(',
      \ 'wex.rect(',
      \ 'wex.circ(',
      \ 'wex.line(',
      \ 'wex.tri(',
      \ 'wex.blit(',
      \ 'wex.pal(',
      \ 'wex.text(',
      \ 'wex.btn(',
      \ 'wex.btnp(',
      \ 'wex.mx(',
      \ 'wex.my(',
      \ 'wex.mbtn(',
      \ ]

let s:std = [
      \ 'std.abs(',
      \ 'std.min(',
      \ 'std.max(',
      \ 'std.clamp(',
      \ 'std.mod(',
      \ 'std.digits(',
      \ 'std.digit(',
      \ ]

let s:wex_signatures = {
      \ 'wex.WIDTH': 'wex.WIDTH: i32 = 320',
      \ 'wex.HEIGHT': 'wex.HEIGHT: i32 = 180',
      \ 'wex.LEFT': 'wex.LEFT: i32 = 0',
      \ 'wex.RIGHT': 'wex.RIGHT: i32 = 1',
      \ 'wex.UP': 'wex.UP: i32 = 2',
      \ 'wex.DOWN': 'wex.DOWN: i32 = 3',
      \ 'wex.Z': 'wex.Z: i32 = 4',
      \ 'wex.X': 'wex.X: i32 = 5',
      \ 'wex.cls': 'wex.cls(color: i32) void',
      \ 'wex.pset': 'wex.pset(x: i32, y: i32, color: i32) void',
      \ 'wex.rect': 'wex.rect(x: i32, y: i32, w: i32, h: i32, color: i32) void',
      \ 'wex.circ': 'wex.circ(x: i32, y: i32, r: i32, color: i32) void',
      \ 'wex.line': 'wex.line(x0: i32, y0: i32, x1: i32, y1: i32, color: i32) void',
      \ 'wex.tri': 'wex.tri(x1: i32, y1: i32, x2: i32, y2: i32, x3: i32, y3: i32, color: i32) void',
      \ 'wex.blit': 'wex.blit(data: i32, x: i32, y: i32, w: i32, h: i32, key: i32) void',
      \ 'wex.pal': 'wex.pal(index: i32, rgb: i32) void',
      \ 'wex.text': 'wex.text(s: i32, x: i32, y: i32, color: i32) void',
      \ 'wex.btn': 'wex.btn(button: i32) i32',
      \ 'wex.btnp': 'wex.btnp(button: i32) i32',
      \ 'wex.mx': 'wex.mx() i32',
      \ 'wex.my': 'wex.my() i32',
      \ 'wex.mbtn': 'wex.mbtn(button: i32) i32',
      \ }

let s:std_signatures = {
      \ 'std.abs': 'std.abs(x: i32) i32',
      \ 'std.min': 'std.min(a: i32, b: i32) i32',
      \ 'std.max': 'std.max(a: i32, b: i32) i32',
      \ 'std.clamp': 'std.clamp(v: i32, lo: i32, hi: i32) i32',
      \ 'std.mod': 'std.mod(v: i32, n: i32) i32',
      \ 'std.digits': 'std.digits(n: i32) i32',
      \ 'std.digit': 'std.digit(n: i32, place: i32) i32',
      \ }

function! wig#Complete(findstart, base) abort
  if a:findstart
    let line = getline('.')
    let col = col('.') - 1
    let start = col
    while start > 0 && line[start - 1] =~# '[A-Za-z0-9_.]'
      let start -= 1
    endwhile
    return start
  endif

  let matches = []
  for item in s:wex + s:std
    if stridx(item, a:base) == 0
      call add(matches, item)
    endif
  endfor
  return matches
endfunction

function! wig#Insert(key) abort
  if pumvisible()
    if a:key ==# 'tab'
      return "\<C-n>"
    elseif a:key ==# 'stab'
      return "\<C-p>"
    else
      return "\<C-y>"
    endif
  endif

  if a:key ==# 'tab'
    let before = strpart(getline('.'), 0, col('.') - 1)
    if before =~# '\%(wex\|std\)\.\w*$'
      return "\<C-x>\<C-o>"
    endif
    return "\<Tab>"
  elseif a:key ==# 'stab'
    return "\<Tab>"
  else
    return "\<CR>"
  endif
endfunction

function! s:WordUnderCursor() abort
  let line = getline('.')
  let col = col('.') - 1
  if col >= len(line)
    let col = len(line) - 1
  endif
  if col < 0
    return ''
  endif

  let start = col
  while start > 0 && line[start - 1] =~# '[A-Za-z0-9_.]'
    let start -= 1
  endwhile

  let end = col
  while end < len(line) && line[end] =~# '[A-Za-z0-9_.]'
    let end += 1
  endwhile

  return strpart(line, start, end - start)
endfunction

function! s:UserSignature(name) abort
  if empty(a:name)
    return ''
  endif

  let pattern = '^\s*\%(export\s\+\)\?fn\s\+' . a:name . '\>'
  let lnum = 1
  while lnum <= line('$')
    if getline(lnum) =~# pattern
      let sig = getline(lnum)
      let next = lnum
      while sig !~# '[{;]' && next < line('$')
        let next += 1
        let sig .= ' ' . getline(next)
      endwhile
      let sig = substitute(sig, '\s*{.*$', '', '')
      let sig = substitute(sig, '\s*;.*$', '', '')
      let sig = substitute(sig, '^\s*', '', '')
      return substitute(sig, '\s\+', ' ', 'g')
    endif
    let lnum += 1
  endwhile

  return ''
endfunction

function! wig#SignatureText() abort
  let word = s:WordUnderCursor()
  let sig = get(s:wex_signatures, word, '')
  if empty(sig)
    let sig = get(s:std_signatures, word, '')
  endif
  if empty(sig)
    let sig = s:UserSignature(substitute(word, '^wex\.', '', ''))
  endif
  return sig
endfunction

function! wig#Signature() abort
  let sig = wig#SignatureText()
  if empty(sig)
    echohl WarningMsg
    echomsg 'No signature for ' . s:WordUnderCursor()
    echohl None
  else
    echohl Function
    echomsg sig
    echohl None
  endif
endfunction
