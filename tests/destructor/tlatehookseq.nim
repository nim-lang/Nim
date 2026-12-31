discard """
  matrix: "--mm:refc; --mm:orc"
  output: '''
3
destroyed: 2
'''
"""

# Like tlatehookarray, for a seq: `seq[Res]` is built while `Res` has no hooks
# yet. Under --mm:refc a seq has no `tfHasAsgn` of its own, only the one it took
# from its element type then, so its elements were never destroyed (bug #26936).

type
  Res = object
    p: ptr int
  Holder = object        # `seq[Res]` built before Res has hooks
    s: seq[Res]

var destroyed = 0
proc `=destroy`(x: var Res) =
  if x.p != nil:
    inc destroyed
    dealloc(x.p)

proc newRes(v: int): Res =
  result.p = cast[ptr int](alloc(sizeof(int)))
  result.p[] = v

proc main =
  var h: Holder
  h.s.add newRes(1)
  h.s.add newRes(2)
  echo h.s[0].p[] + h.s[1].p[]

main()
echo "destroyed: ", destroyed
