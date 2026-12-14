discard """
  errormsg: "runtime discriminator must be immutable if branch fields are initialized, a 'let' binding is required."
  line: 18
"""

# issue #23762: a field access path is only accepted when its root is
# immutable

type U = object
  h: bool

type K = object
  case h: bool
  of true, false: g: int

var x = default(U)
case x.h
of true, false: discard K(h: x.h, g: 0)
