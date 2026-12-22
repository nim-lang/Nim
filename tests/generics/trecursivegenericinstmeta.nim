discard """
  output: '''true
1'''
"""

# `TreeRef` and `WalkRef` refer to each other, so `WalkRef[int, seq[int]]` is
# instantiated while `TreeRef[int, seq[int]]` is still incomplete. The
# incomplete instance must not have `tfHasMeta` from the argument `seq[K]`,
# which is replaced only after the instance is cached: `WalkRef[int, seq[int]]`
# would keep it and pass it back to `TreeRef[int, seq[int]]`.
type
  TreeRef[C, K] = ref object
    walk: WalkRef[C, K]
  WalkRef[C, K] = ref object
    tree: TreeRef[C, K]

proc make[K](): TreeRef[K, seq[K]] =
  TreeRef[K, seq[K]]()

proc makeWalks[K](): seq[WalkRef[K, seq[K]]] =
  newSeq[WalkRef[K, seq[K]]](1)

echo make[int]() != nil
echo makeWalks[string]().len
