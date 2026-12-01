discard """
  description: '''IC: the `extern` declaration of a module-level `volatile` global must carry the qualifier of its definition'''
  output: '''3
7'''
"""

# The C backend declares every module-level global `extern` and then defines it.
# C rejects two declarations that differ in `volatile` ("conflicting type
# qualifiers"), so the declaration has to say `volatile` as well.

var counter {.volatile.}: int

counter = 3
echo counter

block:
  var local {.volatile.}: int
  local = 7
  echo local
