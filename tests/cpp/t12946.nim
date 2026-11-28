discard """
  targets: "c cpp"
"""

import std/atomics
type Futex = distinct Atomic[int32]

var x: Futex

block: # bug #13093
  type
    Pledge = object
      p: PledgePtr

    PledgeKind = enum
      Single
      Iteration

    PledgePtr = ptr object
      refCount: Atomic[int32]
      impl: PledgeImpl
      case kind: PledgeKind
      of Single:
        discard
      of Iteration:
        discard

    PledgeImpl = object
      fulfilled: Atomic[bool]

  template deref(T: typedesc): typedesc =
    typeof(default(T)[])

  proc main() =
    var pledge: Pledge
    pledge.p = createShared(deref(PledgePtr))
    zeroMem(pledge.p, sizeof(deref(PledgePtr)))
    pledge.p[] = deref(PledgePtr)(kind: Iteration)
    doAssert pledge.p.kind == Iteration
    freeShared(pledge.p)

  main()
