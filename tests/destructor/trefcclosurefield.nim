discard """
  matrix: "--mm:refc; --mm:orc"
  targets: "c js"
  output: '''
2 2
3 3
'''
"""

# The lifted `=sink` and `=copy` of an object with a hooked field also have to
# assign its closure fields; under --mm:refc they were skipped and stayed nil.

type
  Res = object
    x: int
  Holder = object
    r: Res
    cb: proc (): int {.closure.}

proc `=destroy`(r: var Res) = discard

proc newHolder(x: int): Holder =
  let k = x
  Holder(r: Res(x: x), cb: proc (): int = k)

proc main =
  var s = @[newHolder(1)]
  s[0] = newHolder(2)           # =sink
  echo s[0].r.x, " ", s[0].cb()
  let a = newHolder(3)
  s[0] = a                      # =copy
  echo s[0].cb(), " ", a.cb()

main()
