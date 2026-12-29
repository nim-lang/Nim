discard """
  output: "1"
"""

# Like trecursivegenericinstmeta.nim, with a `Table` of the other type,
# created by a generic proc called from another generic proc (the shape of
# `stew/sorted_set`, with the generic argument `ItemRef[K]` in the second
# position). `WalkRef[int, ItemRef[int]]` is instantiated while
# `TreeRef[int, ItemRef[int]]` is still incomplete; it must not get
# `tfHasMeta` from it, or `initTable` fails with "'default(Table[A, B])' has no
# type".
import std/tables

type
  TreeRef[C, K] = ref object
    walks: Table[uint, WalkRef[C, K]]
  WalkRef[C, K] = ref object
    tree: TreeRef[C, K]
  ItemRef[K] = ref object
  MySet[K] = object
    tree: TreeRef[K, ItemRef[K]]

proc newTreeRef[C, K](): TreeRef[C, K] =
  TreeRef[C, K](walks: initTable[uint, WalkRef[C, K]](1))

proc init[K](s: var MySet[K]) =
  s.tree = newTreeRef[K, ItemRef[K]]()
  s.tree.walks[1'u] = WalkRef[K, ItemRef[K]](tree: s.tree)

var s: MySet[int]
s.init
echo s.tree.walks.len
