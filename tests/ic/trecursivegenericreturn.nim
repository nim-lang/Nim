discard """
  output: '''true
true
1
true'''
"""

# The return types are generic invocations loaded Sealed from the dependency's
# NIF, with a generic argument (`seq[K]`) that is replaced only after the
# instance is cached. `TreeRef` and `WalkRef` refer to each other, so
# `WalkRef[seq[int], int]` is instantiated while `TreeRef[seq[int], int]` is
# still incomplete. The incomplete instance must not have `tfHasMeta` from the
# unreplaced argument: `WalkRef[seq[int], int]` would keep it, and pass it back
# to `TreeRef[seq[int], int]`. The calls would have no type, and `seq` of the
# instances could not be instantiated.
import mrecursivegenericreturn

echo make[int]() != nil
echo makeRev[int]() != nil
echo makeWalks[string]().len
var s: MySet[float]
s.init
echo s.tree != nil
