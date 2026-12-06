discard """
  output: '''
0
1
2
3
'''
"""

# issue #23762: a field access path of an immutable location selects the
# branch just like a `let` symbol does

type U = object
  h: bool

type K = object
  case h: bool
  of true, false: g: int

let x = default(U)

case x.h
of true, false: echo K(h: x.h, g: 0).g

type
  W = object
    u: U
  Kind = enum ka, kb, kc
  V = object
    kind: Kind
  L = object
    case kind: Kind
    of ka, kb: a: int
    of kc: c: int

  M = object
    case h: bool
    of true: m: int
    of false: discard

proc p(x: U, w: W, v: V) =
  case x.h
  of true: echo M(h: x.h, m: 1).m
  of false: discard
  case w.u.h
  of true: echo M(h: w.u.h, m: 2).m
  of false: discard
  case v.kind
  of ka, kb: echo L(kind: v.kind, a: 3).a
  of kc: echo L(kind: v.kind, c: 4).c

p(U(h: true), W(u: U(h: true)), V(kind: kb))
