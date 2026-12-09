discard """
  matrix: "--mm:refc"
  ccodecheck: "\\i @('nimZeroMem(((void*) ((&colontmpD_)))')"
  output: '''
ok
'''
"""

# bug #26566: the temporary of a value producing 'try' must be initialized
# with refc: the callee resets it before it writes to it

type A = object
  case k: uint8
  of 0xF0: s: string
  else: discard

proc g(): A = discard

proc f(x: bool): A =
  defer: discard
  if x: return A()
  g()

# `return result = A()` only writes `result`, so `f` assigns `g()` to `result`
# directly (#26821). `f2` reads `result` in the `try`, which keeps the
# temporary this test checks:
proc f2(x: bool): A =
  defer: discard
  if x: return A()
  if result.k != 0: return A()
  g()

proc fill() =
  var b: array[256, byte]
  for i in 0 ..< b.len: b[i] = 0xF0
  doAssert b[17] == 0xF0

proc main() =
  fill()
  let a = f(false)
  doAssert a.k == 0
  fill()
  let a2 = f2(false)
  doAssert a2.k == 0
  echo "ok"

main()
