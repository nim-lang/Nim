discard """
  targets: "c cpp"
  matrix: "--mm:refc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject"
"""

# A `let` is a location of its own, just like a `var`: the result of `next(x)`
# must be written to `y` directly, not copied through a stack temporary.

type Big = array[256 * 1024, byte]

proc init(): Big {.noinline.} =
  result[0] = 1

proc next(x: Big): Big {.noinline.} =
  result[0] = x[0] + 1

let x = init()
let y = next(x)

# These asserts are not the main point of this test, instead the LargeStackObject error
# for detecting large stack temporaroes is (see `matrix`).
doAssert x[0] == 1
doAssert y[0] == 2
