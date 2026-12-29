import mrefcgenericrefa

type Listener* = object
  accept*: Future[int]

proc listeners*(): seq[Listener] = newSeq[Listener](1)
