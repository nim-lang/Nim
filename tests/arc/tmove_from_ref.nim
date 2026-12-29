discard """
  matrix: "--mm:arc -d:useMalloc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject:on; --mm:orc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject:on"
  output: "done"
"""

# `dest = move(r[])` must not produce a stack temporary of the whole value.
# Reduced from nimbus-eth2's `maybeUpgradeState`: the states are megabytes
# large and the temporaries overflowed the stack.

type
  Fork = enum Phase0, Altair, Bellatrix
  Big = array[1 shl 18, uint64]     # 2 MB
  Phase0State = object
    slot: uint64
    roots: Big
  AltairState = object
    slot: uint64
    roots: Big
    extra: seq[int]
  BellatrixState = object
    slot: uint64
    roots: Big
    extra: seq[int]
    more: int
  Hashed[T] = object
    data: T
    root: uint64
  Forked = object
    case kind: Fork
    of Phase0: phase0Data: Hashed[Phase0State]
    of Altair: altairData: Hashed[AltairState]
    of Bellatrix: bellatrixData: Hashed[BellatrixState]

template newForked(k: static Fork, value: untyped): ref Forked =
  # the constructor passes its field as the call's result location: no
  # temporary for `value`
  when k == Phase0: (ref Forked)(kind: Phase0, phase0Data: Hashed[Phase0State](data: value))
  elif k == Altair: (ref Forked)(kind: Altair, altairData: Hashed[AltairState](data: value))
  else: (ref Forked)(kind: Bellatrix, bellatrixData: Hashed[BellatrixState](data: value))

template forky(x: Forked, k: static Fork): untyped =
  when k == Phase0: x.phase0Data
  elif k == Altair: x.altairData
  else: x.bellatrixData

proc upgradeToNext(pre: Phase0State): AltairState =
  result = AltairState(slot: pre.slot, roots: pre.roots, extra: @[1])
proc upgradeToNext(pre: AltairState): BellatrixState =
  BellatrixState(slot: pre.slot, roots: pre.roots, extra: pre.extra, more: 1)

template withState(x: Forked, body: untyped) =
  case x.kind
  of Phase0:
    const consensusFork {.inject, used.} = Phase0
    body
  of Altair:
    const consensusFork {.inject, used.} = Altair
    body
  of Bellatrix:
    const consensusFork {.inject, used.} = Bellatrix
    body

proc maybeUpgradeState(state: var Forked, curFork: Fork) =
  while state.kind < curFork:
    withState(state):
      when consensusFork < high(Fork):
        const nextFork = succ(consensusFork)
        let newState = newForked(nextFork,
          upgradeToNext(state.forky(consensusFork).data))
        state = move(newState[])

proc upgrade() =
  var s = (ref Forked)(kind: Phase0)
  s.phase0Data.data.slot = 7
  s.phase0Data.data.roots[3] = 9
  maybeUpgradeState(s[], Bellatrix)
  doAssert s.kind == Bellatrix
  doAssert s.bellatrixData.data.slot == 7
  doAssert s.bellatrixData.data.roots[3] == 9
  doAssert s.bellatrixData.data.extra == @[1]

upgrade()

# --- correctness of the rewrites; values small, they only check semantics ---

type
  Node = ref object
    val: seq[int]
    next: Node
  Pair = object
    a, b: seq[int]

proc selfMove() =
  # `q[] = move(r[])` with `q == r` must leave the value alone
  let r = (ref Pair)(a: @[1], b: @[2])
  let q = r
  q[] = move(r[])
  doAssert r.a == @[1] and r.b == @[2]

proc moveFromLocalRef() =
  var dest = Pair(a: @[0])
  let r = (ref Pair)(a: @[1], b: @[2])
  dest = move(r[])
  doAssert dest.a == @[1] and dest.b == @[2]
  doAssert r.a.len == 0 and r.b.len == 0

proc moveFromLocal() =
  var dest = Pair(a: @[0])
  var x = Pair(a: @[3])
  dest = move(x)
  doAssert dest.a == @[3]
  doAssert x.a.len == 0

proc moveListTail() =
  # `head` owns the source: destroying `head` first would free it
  var head = Node(val: @[1], next: Node(val: @[2], next: Node(val: @[3])))
  head[] = move(head.next[])
  doAssert head.val == @[2]
  doAssert head.next.val == @[3]

proc moveFromParamRef(dest: var Node; src: Node) =
  dest[] = move(src[])

proc moveViaBorrowedRef() =
  var head = Node(val: @[1], next: Node(val: @[2]))
  moveFromParamRef(head, head.next)
  doAssert head.val == @[2]

let mem = getOccupiedMem()
for i in 0..2:
  selfMove()
  moveFromLocalRef()
  moveFromLocal()
  moveListTail()
  moveViaBorrowedRef()
when defined(gcArc):
  doAssert getOccupiedMem() == mem, $(getOccupiedMem() - mem)
echo "done"
