if exists('b:did_wig_ftplugin')
  finish
endif
let b:did_wig_ftplugin = 1

setlocal omnifunc=wig#Complete completefunc=wig#Complete

nnoremap <buffer> <silent> § :call wig#Signature()<CR>
inoremap <buffer> <expr> <Tab> wig#Insert('tab')
inoremap <buffer> <expr> <S-Tab> wig#Insert('stab')
inoremap <buffer> <expr> <CR> wig#Insert('enter')

let b:undo_ftplugin = 'setlocal omnifunc< completefunc<'
      \ . ' | silent! nunmap <buffer> §'
      \ . ' | silent! iunmap <buffer> <Tab>'
      \ . ' | silent! iunmap <buffer> <S-Tab>'
      \ . ' | silent! iunmap <buffer> <CR>'
