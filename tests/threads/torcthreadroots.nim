discard """
  matrix: "--mm:orc; --mm:orc -d:nimStressOrc; --mm:orc -d:useMalloc; --mm:arc"
  output: "ok"
  timeout: "60"
"""

# bug #27155: a thread's root buffer was never freed when the thread ended.

import std/typedthreads

type
  Node = ref object
    next: Node
    payload: Tracked

  Tracked = object
    id: int

var
  destroyed: int  # only touched by one running thread at a time
  survivor: Node
  occupied: array[20, int]

proc publishRoot() {.raises: [].}

proc `=destroy`(x: var Tracked) =
  if x.id != 0:
    inc destroyed
    if x.id == 2:
      # registers another root while the teardown is freeing a cycle:
      publishRoot()

proc publishRoot() {.raises: [].} =
  # dropping the second reference makes the object a possible root
  {.cast(gcsafe).}:
    survivor = Node(payload: Tracked(id: 1))
    let alias = survivor
    doAssert alias.next == nil

proc run(p: proc () {.thread, nimcall.}) =
  var t: Thread[void]
  createThread(t, p)
  joinThread(t)

var round: int

proc catchException() {.thread.} =
  # An exiting thread hands its heap over to the next one, so whatever it
  # leaked is still counted here.
  {.cast(gcsafe).}:
    occupied[round] = getOccupiedMem()
  try:
    raise newException(ValueError, "boom")
  except ValueError as e:
    doAssert e.msg == "boom"

proc leaveCycle() {.thread.} =
  let n = Node(payload: Tracked(id: 1))
  n.next = n

proc leaveCycleWithBusyDestructor() {.thread.} =
  let n = Node(payload: Tracked(id: 2))
  n.next = n

proc leaveRoot() {.thread.} =
  publishRoot()

when defined(gcOrc):
  proc leaveRootDisabledOrc() {.thread.} =
    GC_disableOrc()
    publishRoot()

proc runAndDropSurvivor(p: proc () {.thread, nimcall.}, destroyedByThread: int) =
  # an object that outlives the thread must not refer to the thread's roots
  destroyed = 0
  run p
  doAssert destroyed == destroyedByThread, $destroyed
  survivor = nil
  doAssert destroyed == destroyedByThread + 1, $destroyed

for i in 0 ..< occupied.len:
  round = i
  run catchException
doAssert occupied[^1] == occupied[1], $occupied

runAndDropSurvivor leaveRoot, 0

when defined(gcOrc):
  # garbage cycles do not outlive the thread that made them:
  destroyed = 0
  run leaveCycle
  doAssert destroyed == 1, $destroyed

  runAndDropSurvivor leaveCycleWithBusyDestructor, 1
  runAndDropSurvivor leaveRootDisabledOrc, 0

echo "ok"
