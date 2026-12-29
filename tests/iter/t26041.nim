discard """
  matrix: "--mm:refc; --mm:arc; --mm:orc"
  targets: "c cpp"
  output: "ok"
"""

# bug #26041: a closure iterator local was released at the `yield` that
# suspended the iterator instead of at the end of its scope.

func firstAddr[T](x: openArray[T]): ptr T =
  x[0].addr

proc churn() =
  ## Recycle enough memory that a freed payload would be reused.
  var junk: seq[seq[int]]
  for i in 0 ..< 100_000: junk.add @[-7]

block: # the local outlives the `yield`, so its payload must, too
  var p: ptr int

  iterator leak(): int {.closure.} =
    var data = @[123]
    p = firstAddr(data)
    yield 1
    yield 2 # `data`'s scope only ends here

  let it = leak
  discard it() # run to the first `yield` and suspend
  GC_fullCollect()
  churn()
  doAssert p[] == 123, "suspended iterator's seq payload was recycled"

block: # same, but the local's scope is a nested one
  var p: ptr int

  iterator leak(): int {.closure.} =
    while true:
      var data = @[456]
      p = firstAddr(data)
      yield 1
      break # `data` is never read again, but its scope reaches to here

  let it = leak
  discard it()
  GC_fullCollect()
  churn()
  doAssert p[] == 456

block: # a `try` body is a scope as well
  var p: ptr int

  iterator leak(): int {.closure.} =
    try:
      var data = @[789]
      p = firstAddr(data)
      yield 1
    finally:
      discard

  let it = leak
  discard it()
  GC_fullCollect()
  churn()
  doAssert p[] == 789

block: # bug #26071: without a `yield` in its scope the local ends with the scope
  var log: seq[string]

  type Guard = object
    held: bool

  proc `=destroy`(x: Guard) =
    if x.held: log.add "released"
  proc `=copy`(x: var Guard; y: Guard) {.error.}
  proc `=sink`(x: var Guard; y: Guard) {.error.}
  proc acquire(x: var Guard) = x.held = true # takes the address

  iterator iter(): int {.closure.} =
    yield 1
    block:
      var guard: Guard
      guard.acquire()
      log.add "in scope"
    log.add "after scope"
    yield 2
    for i in 1..2:
      var guard: Guard
      doAssert not guard.held
      guard.acquire()
    log.add "after loop"

  for i in iter(): discard
  doAssert log == @["in scope", "released", "after scope",
                    "released", "released", "after loop"], $log

block: # bug #25596: with a `yield` in its scope the pointer has to stay valid
  proc overwriteStack() {.noinline.} =
    var a {.volatile.}: array[256, int]
    for i in 0..<a.len: a[i] = -7

  var p: ptr int

  iterator before(): int {.closure.} =
    var local = 12
    p = addr local
    yield 1

  iterator after(): int {.closure.} =
    var i = 0
    while i < 2:
      block:
        var local = 34
        yield 1
        p = addr local
        yield 2
      inc i

  let a = before
  discard a()
  overwriteStack()
  doAssert p[] == 12

  let b = after
  discard b()
  discard b()
  overwriteStack()
  doAssert p[] == 34

when defined(gcDestructors):
  block: # the lifted local is destroyed exactly once, with the environment
    var destroyed = 0

    type Res = object
      id: int

    proc `=destroy`(x: Res) =
      if x.id != 0: inc destroyed

    proc run() =
      iterator iter(): int {.closure.} =
        var r = Res(id: 1) # never read again; the scope is what keeps it alive
        yield 1
        yield 2

      var it = iter
      doAssert it() == 1
      doAssert destroyed == 0
      doAssert it() == 2
      doAssert destroyed == 0
      discard it() # run the iterator to completion

    run() # only now is the environment gone
    doAssert destroyed == 1, $destroyed

echo "ok"
