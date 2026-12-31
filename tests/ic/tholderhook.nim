discard """
  description: '''IC: an object built before its field's type binds hooks still `=dup`s and destroys that field (#26936)'''
  output: '''42 7 dup: 1'''
  valgrind: true
"""

import mholderhook

proc main =
  var a = Holder(r: newRes(42))
  let b = a        # needs `=dup`: `a` is used again below
  a.r.p[] = 7
  echo b.r.p[], " ", a.r.p[], " dup: ", duped

main()
