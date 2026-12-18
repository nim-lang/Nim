discard """
  description: '''IC: a template-made alias of a ref type keeps its hooks, so copying a value of it `=dup`s instead of sharing the ref unowned (#26936)'''
  output: '''42 7'''
  valgrind: true
"""

import maliastplref

proc main =
  var q: seq[Alias]
  let fut = Alias(v: 42)
  q.add fut
  q.setLen 0
  # without the hooks `fut` was freed above; this allocation reuses its cell
  let other = Alias(v: 7)
  echo fut.v, " ", other.v

main()
