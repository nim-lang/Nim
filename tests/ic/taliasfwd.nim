discard """
  description: '''IC: an alias of a type that is declared later in the same type section keeps its hooks (#26936)'''
  output: '''42 7'''
  valgrind: true
"""

import maliasfwd

proc main =
  var a = Alias(s: @[42])
  let b = a        # needs `=dup`: `a` is used again below
  a.s[0] = 7
  echo b.s[0], " ", a.s[0]

main()
