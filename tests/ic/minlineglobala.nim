var initCalls* = 0
proc mkStart(): int =
  inc initCalls
  100

proc started*(): ptr int {.inline.} =
  var v {.global.} = mkStart()
  addr v

proc counterOf*[T](): ptr int {.inline.} =
  var c {.global.}: int
  addr c
