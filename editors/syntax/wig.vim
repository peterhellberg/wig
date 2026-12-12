if exists('b:current_syntax')
  finish
endif

syntax clear

syntax keyword wigKeyword const var fn export extern if else while
      \ return break continue struct
syntax keyword wigBoolean true false
syntax keyword wigOperator and or not
syntax keyword wigType i32 u32 bool void

syntax match wigNumber /\<0[xX][0-9a-fA-F_]\+\>/
syntax match wigNumber /\<\d[0-9_]*\>/
syntax region wigString start=/"/ skip=/\\"/ end=/"/
syntax match wigComment /\/\/.*$/

syntax match wigWex /\<\%(wex\|std\)\>/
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
