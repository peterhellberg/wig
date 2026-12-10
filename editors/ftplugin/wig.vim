if exists('b:did_wig_ftplugin')
  finish
endif
let b:did_wig_ftplugin = 1

setlocal omnifunc=wig#Complete completefunc=wig#Complete
setlocal makeprg=wig\ run\ %

" Wig is close enough to Zig that zig fmt can reflow it.
if executable('zig')
  setlocal formatprg=zig\ fmt\ --stdin equalprg=zig\ fmt\ --stdin
endif

nnoremap <buffer> <silent> § :call wig#Signature()<CR>
inoremap <buffer> <expr> <Tab> wig#Insert('tab')
inoremap <buffer> <expr> <S-Tab> wig#Insert('stab')
inoremap <buffer> <expr> <CR> wig#Insert('enter')

let b:undo_ftplugin = 'setlocal omnifunc< completefunc< makeprg<'
      \ . ' | setlocal formatprg< equalprg<'
      \ . ' | silent! nunmap <buffer> §'
      \ . ' | silent! iunmap <buffer> <Tab>'
      \ . ' | silent! iunmap <buffer> <S-Tab>'
      \ . ' | silent! iunmap <buffer> <CR>'
