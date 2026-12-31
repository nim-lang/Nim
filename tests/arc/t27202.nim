discard """
  matrix: "--mm:arc; --mm:orc"
  output: '''
ref
destroy 1
object
destroy 2
tuple
destroy 3
destroy 4
table
destroy 5
done
'''
"""

# bug #27202: an alias of a generic instance that already had its hooks
# lost them

import std/tables

type
  Item = object
    id: int
  Box[T] = ref object
    value: T
  Val[T] = object
    value: T
  Pair[T] = tuple[a, b: T]

proc `=destroy`(x: Item) =
  if x.id != 0:
    echo "destroy ", x.id

# these lift the hooks of the instances:
proc makeBox(id: int): Box[Item] = Box[Item](value: Item(id: id))
proc makeVal(id: int): Val[Item] = Val[Item](value: Item(id: id))
proc makePair(a, b: int): Pair[Item] = (Item(id: a), Item(id: b))

type
  BoxAlias = Box[Item]
  ValAlias = Val[Item]
  PairAlias = Pair[Item]

proc main =
  echo "ref"
  var b: BoxAlias = makeBox(1)
  reset(b)

  echo "object"
  var v: ValAlias = makeVal(2)
  reset(v)

  echo "tuple"
  var p: PairAlias = makePair(3, 4)
  reset(p)

  echo "table"
  var t: Table[string, BoxAlias]
  t["a"] = makeBox(5)
  t.del "a"
  echo "done"

main()
