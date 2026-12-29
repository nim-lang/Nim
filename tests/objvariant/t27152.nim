discard """
  matrix: "--mm:refc; --mm:orc"
  ccodecheck: "'FieldDiscriminantCheck(' @ '_kind, 4);'"
"""

# bug #27152
# The branch table of `Obj` has 5 entries and the last one, at index 4, is for
# the `else` branch. The check has to get 4 and not 5 as the length, otherwise
# it reads past the end of the table.

type
  Kind = enum a, b, c, d
  Obj = object
    case kind: Kind
    of a: x: int
    else: y: int

for old in Kind:
  for new in Kind:
    var o = Obj(kind: old)
    var sameBranch = true
    try:
      o.kind = new
    except FieldDefect:
      sameBranch = false
    doAssert sameBranch == ((old == a) == (new == a))
