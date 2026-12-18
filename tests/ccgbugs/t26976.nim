discard """
  targets: "c cpp"
  matrix: "--mm:refc; --mm:orc"
"""

# bug #26976: `.global` in an `.inline` proc used from two modules
# was defined in both C files ("multiple definition" at link time)

import std/enumutils
import ./m26976a, ./m26976b

bump()
bump()
inc counterOf[Lamp]()[]
doAssert counterOf[Lamp]()[] == 3
doAssert counterOf[int]()[] == 0
doAssert greeting()[] == "hello!!"
doAssert perThread()[] == 2
# a runtime initializer runs once, not once per module calling the proc
inc started()[]
doAssert started()[] == 104
doAssert initCalls == 1
doAssert history()[] == @[1, 2]
# the same for `std/enumutils.symbolRank`, an `.inline` proc with a `.global`
doAssert rankB(blue) == 2
doAssert symbolRank(green) == 1
