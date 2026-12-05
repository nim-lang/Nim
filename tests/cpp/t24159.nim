discard """
  targets: "c cpp"
  matrix: "--mm:refc; --mm:orc"
"""

# bug #24159: invalid C++ codegen with a Thread whose argument holds a ptr Atomic

import std/atomics

type N = object
  u: ptr Atomic[int]

proc w(args: N) = discard

var e: Thread[N]
createThread(e, w, default(N))
joinThread(e)
