# Generic types that refer to each other, and generic procs that return
# instances of them with a generic type argument. See
# trecursivegenericreturn.nim.
type
  TreeRef*[C, K] = ref object
    walks*: seq[WalkRef[C, K]]
  WalkRef*[C, K] = ref object
    tree*: TreeRef[C, K]
  ItemRef*[K] = ref object

proc make*[K](): TreeRef[seq[K], K] =
  TreeRef[seq[K], K]()

proc makeRev*[K](): TreeRef[K, seq[K]] =
  TreeRef[K, seq[K]]()

proc makeWalks*[K](): seq[WalkRef[seq[K], K]] =
  newSeq[WalkRef[seq[K], K]](1)

type MySet*[K] = object
  tree*: TreeRef[ItemRef[K], K]

proc init*[K](s: var MySet[K]) =
  s.tree = TreeRef[ItemRef[K], K]()
