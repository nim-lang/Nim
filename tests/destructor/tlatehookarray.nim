discard """
  matrix: "--mm:refc; --mm:orc"
  output: '''
3
destroyed: 2
'''
"""

# A type built before one of its parts binds its hooks must still destroy that
# part. `array[2, Res]` is built while `Res` has no hooks yet; its cached
# `tfHasAsgn` stayed unset and lifting `Holder` skipped the elements (bug #26936).

type
  Res = object
    p: ptr int
  Holder = object        # built before Res has hooks
    a: array[2, Res]

var destroyed = 0
proc `=destroy`(x: Res) =
  if x.p != nil:
    inc destroyed
    dealloc(x.p)

proc newRes(v: int): Res =
  result.p = cast[ptr int](alloc(sizeof(int)))
  result.p[] = v

proc main =
  var h: Holder          # no array literal: nothing lifts `array[2, Res]` first
  h.a[0] = newRes(1)
  h.a[1] = newRes(2)
  echo h.a[0].p[] + h.a[1].p[]

main()
echo "destroyed: ", destroyed
