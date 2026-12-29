proc counterOf*[T](): ptr int {.inline.} =
  var c {.global.}: int
  addr c

proc greeting*(): ptr string {.inline.} =
  var s {.global.} = "hello"
  addr s

proc perThread*(): ptr int {.inline.} =
  var t {.threadvar.}: int
  addr t

var initCalls* = 0
proc mkStart(): int =
  inc initCalls
  100

proc started*(): ptr int {.inline.} =
  var v {.global.} = mkStart()
  addr v

proc history*(): ptr seq[int] {.inline.} =
  var s {.global.} = @[initCalls]
  addr s
