discard """
  matrix: "--mm:arc; --mm:orc; --mm:orc -d:release; --mm:orc -d:release --sinkInference:off"
  targets: "c cpp"
"""

# Calling `=wasMoved` on an uninitialized temporary (e.g. from `passCopyToSink`)
# reads an uninitialized case object discriminant before resetting it, causing
# UB / SIGSEGV in release builds.

import std/[options, volatile]

type
  Kind = enum k0, k1, k2, k3, k4, k5, k6
  Val = object
    case kind: Kind
    of k0: b: bool
    of k1: i32: int32
    of k2: u32: uint32
    of k3: f32: uint32
    of k4: e: int32
    of k5: s: seq[Val]
    of k6: a: seq[Val]
  T = object
    name: string
    init: Option[Val]

proc dirtyStack() {.noinline.} =
  var buf {.noinit.}: array[512, byte]
  for i in 0 ..< buf.len:
    volatileStore(addr buf[i], 0xB0'u8)

proc make(name: string; init = none(Val)): T {.noinline.} =
  result = T(name: name, init: init)
  doAssert init.isNone

proc main() =
  dirtyStack()
  let x = make("a")
  doAssert x.init.isNone

main()
