import std/macros

macro dottedObj*(name: untyped): untyped =
  # A macro-made field ident can contain a dot (confutils names fields after
  # command-line options such as `trace.memory`) or a backtick.
  let f1 = ident("trace.memory")
  let f2 = ident("trace.stack")
  let f3 = ident("trace`dstack")
  let f4 = ident("tick`")
  result = quote do:
    type `name`* = object
      plain*: int
      `f1`*: bool
      `f2`*: int
      `f3`*: string
      `f4`*: float
    proc memory*(x: `name`): bool = x.`f1`
    proc stack*(x: `name`): int = x.`f2`
    proc make*(m: bool; s: int): `name` =
      `name`(plain: 1, `f1`: m, `f2`: s, `f3`: "lit", `f4`: 2.5)

dottedObj(Conf)

type
  Quoted* = object
    `a.b`*: int
    `x.y`* {.cursor.}: ref int

proc ab*(q: Quoted): int = q.`a.b`
proc xy*(q: Quoted): int = q.`x.y`[]
