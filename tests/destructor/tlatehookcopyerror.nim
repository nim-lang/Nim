discard """
  matrix: "--mm:refc; --mm:orc"
  errormsg: "'=copy' is not available for type <V>"
  line: 22
"""

# A type built before one of its parts disables `=copy` must not be copied
# bitwise: `V` is built while `R` has no hooks yet, so its cached `tfHasAsgn`
# stayed unset and the copy of `g[0]` bypassed `R`'s `=copy` (bug #26936).

type
  R = object
    x: int
  K = enum S, I
  V = object       # built before R's hook is declared
    case kind: K
    of S: r: R
    of I: i: int
proc `=copy`(a: var R; b: R) {.error.}

let g = @[V(kind: S, r: R(x: 4))]
let t = g[0]       # must copy R: rejected
echo t.r.x
echo g[0].r.x
