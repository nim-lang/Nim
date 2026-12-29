discard """
  targets: "c cpp"
  matrix: "--mm:arc; --mm:orc"
  output: '''
destroyed: 1
destroyed: 2
destroyed: 3
'''
"""

# bug #26845: `return expr` must not overwrite `result` with a bitwise copy
# when `result` already holds a value.

type
  Buffer = object
    id: int
  MyValue = object
    pure_value: int
    shared_buffer: ref Buffer

var destroyed = 0

proc `=destroy`(b: Buffer) =
  if b.id != 0:
    inc destroyed

proc makeBuffer(id: int): ref Buffer =
  new result
  result.id = id

func extendValue(val: MyValue): MyValue =
  result = val
  result.pure_value = 10

proc viaReturn(): MyValue =
  result.shared_buffer = makeBuffer(1)
  return extendValue(result)

proc overwriteViaReturn(): MyValue =
  result.shared_buffer = makeBuffer(2)
  return MyValue(pure_value: 3)

proc overwriteInLoop(): MyValue =
  result.shared_buffer = makeBuffer(3)
  for i in 0..2:
    if i == 1:
      return MyValue(pure_value: i)

proc test =
  block:
    let v = viaReturn()
    doAssert v.pure_value == 10
  echo "destroyed: ", destroyed
  block:
    let v = overwriteViaReturn()
    doAssert v.pure_value == 3
  echo "destroyed: ", destroyed
  block:
    let v = overwriteInLoop()
    doAssert v.pure_value == 1
  echo "destroyed: ", destroyed

test()
