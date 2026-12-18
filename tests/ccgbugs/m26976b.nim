import std/enumutils
import ./m26976a

type Lamp* = object
type Color* = enum red, green = 3, blue = 7

proc rankB*(c: Color): int = symbolRank(c)

# top-level code, runs before the main module's init
inc started()[]
history()[].add 2

proc bump*() =
  inc counterOf[Lamp]()[]
  greeting()[].add "!"
  inc perThread()[]
  inc started()[]
