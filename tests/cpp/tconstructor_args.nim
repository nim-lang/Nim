discard """
  targets: "cpp"
  matrix: "--mm:orc; --mm:refc; --mm:orc --exceptions:goto"
"""

# The arguments of a constructor call that initializes a variable were generated
# twice, and with `--exceptions:goto` the constructor call could be lost.

import std/macros

{.emit: """/*TYPESECTION*/
struct Plain {
  int a, b;
  Plain(): a(-1), b(-1) {}
  Plain(int x, int y): a(x), b(y) {}
};
""".}

type Plain {.importcpp, nodecl.} = object
  a, b: cint

proc initPlain(a, b: cint): Plain {.importcpp: "Plain(@)", constructor, nodecl.}

var log: seq[string]

proc arg(x: cint): cint {.noinline.} =
  log.add "arg" & $x
  x

proc argRaising(x: cint): cint {.noinline.} =
  if x < 0: raise newException(ValueError, "")
  result = arg(x)

template expect(call: untyped; expected: openArray[string]) =
  log.setLen 0
  call
  doAssert log == @expected, $log

proc byHand(x: cint) =
  var p = initPlain(arg(x), argRaising(x + 1))
  log.add $p.a & $p.b

expect byHand(1), ["arg1", "arg2", "12"]

proc catching(x: cint) =
  try: byHand(x)
  except ValueError: log.add "caught"

expect catching(3), ["arg3", "arg4", "34"]
expect catching(-3), ["arg-3", "caught"]

# the error flag was already checked before the declaration
proc afterCheck(x: cint) =
  discard argRaising(x)
  let p = initPlain(5, 6)
  log.add $p.a & $p.b

expect afterCheck(1), ["arg1", "56"]

template declare(name: untyped; x: cint) =
  var name = initPlain(arg(x), 0)
  var hygienic = initPlain(0, arg(x))
  log.add $hygienic.b

proc byTemplate() =
  declare(p, 7)
  log.add $p.a

expect byTemplate(), ["arg7", "arg7", "7", "7"]

macro declareM(x: static cint): untyped =
  let s = genSym(nskLet, "p")
  result = newStmtList(
    newLetStmt(s, newCall(bindSym"initPlain", newCall(bindSym"arg", newLit x), newLit 1'i32)),
    quote do: log.add $`s`.a)

proc byMacro() = declareM(8)
expect byMacro(), ["arg8", "8"]

proc generic[T](x: T) =
  let p = initPlain(arg(cint x), 0)
  log.add $p.a

expect generic(9), ["arg9", "9"]
expect generic(9'i8), ["arg9", "9"]

# a global whose argument needs a temporary is constructed in the module's init
log.setLen 0
var g = initPlain(arg(1), arg(2))
doAssert g.a == 1 and g.b == 2
doAssert log == @["arg1", "arg2"], $log
