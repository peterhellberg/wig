" Wig language support for Vim/Neovim.
"
" Source this file from your vimrc, or drop it in a plugin directory:
"
"   source /path/to/netbsd-wasm3/wig/editors/wig.vim
"
" Provides *.wig filetype detection, wex.* completion and basic syntax
" highlighting. Use <C-x><C-o> or <C-x><C-u> in insert mode, or <Tab> after
" wex. to open completion. <Tab>/<S-Tab> move through the list and <CR>
" accepts. Press § on a function name to show its signature.
"
" Keep s:wex in sync with the output of `wig builtins`.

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

function! WigComplete(findstart, base) abort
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
  for item in s:wex
    if stridx(item, a:base) == 0
      call add(matches, item)
    endif
  endfor
  return matches
endfunction

function! WigInsert(key) abort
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
    if before =~# 'wex\.\w*$'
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

function! WigSignatureText() abort
  let word = s:WordUnderCursor()
  let sig = get(s:wex_signatures, word, '')
  if empty(sig)
    let sig = s:UserSignature(substitute(word, '^wex\.', '', ''))
  endif
  return sig
endfunction

function! WigSignature() abort
  let sig = WigSignatureText()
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

function! WigSyntax() abort
  syntax clear

  syntax keyword wigKeyword const var fn export extern if else while
        \ return break continue
  syntax keyword wigBoolean true false
  syntax keyword wigOperator and or not
  syntax keyword wigType i32 u32 bool void

  syntax match wigNumber /\<0[xX][0-9a-fA-F_]\+\>/
  syntax match wigNumber /\<\d[0-9_]*\>/
  syntax region wigString start=/"/ skip=/\\"/ end=/"/
  syntax match wigComment /\/\/.*$/

  syntax match wigWex /\<wex\>/
  syntax match wigWexMember /\.\h\w*/

  highlight def link wigKeyword Keyword
  highlight def link wigBoolean Boolean
  highlight def link wigOperator Operator
  highlight def link wigType Type
  highlight def link wigNumber Number
  highlight def link wigString String
  highlight def link wigComment Comment
  highlight def link wigWex Special
  highlight def link wigWexMember Function

  let b:current_syntax = 'wig'
endfunction

function! WigSetup() abort
  setlocal omnifunc=WigComplete completefunc=WigComplete
  nnoremap <buffer> <silent> § :call WigSignature()<CR>
  inoremap <buffer> <expr> <Tab> WigInsert('tab')
  inoremap <buffer> <expr> <S-Tab> WigInsert('stab')
  inoremap <buffer> <expr> <CR> WigInsert('enter')
  call WigSyntax()
endfunction

augroup wig
  autocmd!
  autocmd BufRead,BufNewFile *.wig setfiletype wig
  autocmd FileType wig call WigSetup()
  autocmd Syntax wig call WigSyntax()
augroup END

" Also apply to the current buffer when this file is sourced after opening it.
if expand('%:e') ==# 'wig' && &filetype !=# 'wig'
  setfiletype wig
endif
if &filetype ==# 'wig'
  call WigSetup()
endif
