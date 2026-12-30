discard """
  matrix: "--mm:orc; --mm:refc"
  targets: "c cpp js"
"""

# bug #27092
# An inline iterator with a `var` parameter used to copy the statements of its
# argument to every use of the parameter.

import std/[algorithm, assertions]

block: # the temporary is modified, the original is not
  proc f(xs: seq[int]): seq[int] =
    result = @[]
    for x in xs.sortedByIt(it).mitems:
      x = x * 10
      result.add x

  let xs = @[2, 3, 1]
  doAssert f(xs) == @[10, 20, 30]
  doAssert xs == @[2, 3, 1]

type Obj = object
  s: seq[int]

var made = 0

template mk(): seq[int] =
  var r = @[1, 2, 3]
  inc made
  r

template mkObj(): Obj =
  var o = Obj(s: @[4, 5])
  inc made
  o

template mkNested(): seq[seq[int]] =
  var n = @[@[6], @[7, 8]]
  inc made
  n

block: # the argument is evaluated once
  proc main() =
    var sum = 0
    for x in mk().mitems:
      inc x
      sum += x
    doAssert sum == 9
    doAssert made == 1

    sum = 0
    for i, x in mk().mpairs:
      x += i
      sum += x
    doAssert sum == 9
    doAssert made == 2
  main()

block: # the statements are at the root of an access path
  proc main() =
    made = 0
    var sum = 0
    for x in mkObj().s.mitems:
      inc x
      sum += x
    doAssert sum == 11
    doAssert made == 1

    sum = 0
    for x in mkNested()[1].mitems:
      inc x
      sum += x
    doAssert sum == 17
    doAssert made == 2
  main()

block: # inside of another inline iterator and more than once per proc
  iterator twice(): int =
    for x in mk().mitems:
      inc x
      yield x
      yield x

  proc main() =
    made = 0
    var res: seq[int] = @[]
    for x in twice(): res.add x
    for x in twice(): res.add x
    doAssert res == @[2, 2, 3, 3, 4, 4, 2, 2, 3, 3, 4, 4]
    doAssert made == 2
  main()
