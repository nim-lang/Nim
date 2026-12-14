discard """
  matrix: "--mm:arc; --mm:atomicArc; --mm:orc"
  output: "ok"
"""

# bug #26875: `FutureStream.callback=` and `FutureStream.read` stored closures
# that captured the stream itself (`future -> cb -> closure env -> future`).
# These cycles are uncollectable under --mm:arc/--mm:atomicArc, so every
# finished FutureStream leaked.

import std/asyncdispatch
import std/asyncstreams

proc readOnce() {.async.} =
  let fs = newFutureStream[string]()
  let readFut = fs.read()
  await fs.write("x")
  let (hasValue, _) = await readFut
  doAssert hasValue
  fs.complete()

proc callbackOnce() {.async.} =
  let fs = newFutureStream[string]()
  fs.callback = proc (s: FutureStream[string]) = discard
  await fs.write("x")
  fs.complete()

proc pendingOnce() {.async.} =
  let fs = newFutureStream[string]()
  await fs.write("x")
  # queue is not empty, so the callback is scheduled via `callSoon`
  fs.callback = proc (s: FutureStream[string]) = discard
  fs.complete()
  await sleepAsync(0)

proc main() {.async.} =
  for i in 1 .. 1000:
    await readOnce()
    await callbackOnce()
    await pendingOnce()
  GC_fullCollect()
  let occupied = getOccupiedMem()
  for i in 1 .. 10_000:
    await readOnce()
    await callbackOnce()
    await pendingOnce()
  GC_fullCollect()
  doAssert getOccupiedMem() - occupied < 4 * 1024 * 1024,
    $occupied & " -> " & $getOccupiedMem()

waitFor main()
echo "ok"
