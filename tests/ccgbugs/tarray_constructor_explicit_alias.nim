discard """
  action: run
  targets: "c cpp js"
  matrix: "--mm:refc; --mm:arc; --mm:orc"
"""

var direct = [3, 7]
direct = [direct[1] + 2, direct[0] + 4]
doAssert direct == [9, 7]

proc replace(dest, source: var array[2, int]) =
  dest = [source[1] + 2, source[0] + 4]

var indirect = [3, 7]
replace(indirect, indirect)
doAssert indirect == [9, 7]

var rows = [[3, 7], [19, 21]]
rows[1] = [rows[0][1] + 2, rows[0][0] + 4]
doAssert rows == [[3, 7], [9, 7]]
rows = [[rows[1][1], rows[1][0]], [rows[0][1], rows[0][0]]]
doAssert rows == [[7, 9], [7, 3]]

type Holder = object
  values: array[2, int]

var box = Holder(values: [3, 7])
box.values = [box.values[1], box.values[0]]
doAssert box.values == [7, 3]

var offset: array[5..6, int] = [3, 7]
offset = [offset[6], offset[5]]
doAssert offset[5] == 7 and offset[6] == 3

var index = [1, 0]
let values = [17, 23]
index = [0, values[index[0]]]
doAssert index == [0, 23]

type
  Cell = object
    value: int
  IndexedHolder = object
    slots: array[2, int]
    values: array[2, Cell]

var indexed = IndexedHolder(slots: [1, 0],
                            values: [Cell(value: 17), Cell(value: 23)])
indexed.slots = [0, indexed.values[indexed.slots[0]].value]
doAssert indexed.slots == [0, 23]

var words = ["first", "second"]
words = [words[1] & "!", words[0] & "?"]
doAssert words == ["second!", "first?"]

var events: seq[int]
proc record(id, value: int): int =
  events.add id
  value

var ordered = [3, 7]
ordered = [record(1, ordered[1]), record(2, ordered[0])]
doAssert ordered == [7, 3]
doAssert events == @[1, 2]

when not defined(js):
  proc selectRow(): int =
    events.add 0
    0

  events.setLen(0)
  var matrix = [[3, 7], [0, 0]]
  matrix[selectRow()] = [record(1, matrix[0][1]), record(2, matrix[0][0])]
  doAssert matrix == [[7, 3], [0, 0]]
  doAssert events == @[0, 1, 2]
