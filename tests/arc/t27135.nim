discard """
  matrix: "--mm:orc; --mm:arc"
  output: '''
abc
def
ghi
'''
"""

# bug #27135: a cursor borrowed from a local of an inner block and was then
# returned as a bare symbol

type R = ref object
  msg: string

proc inBlock(): R =
  var c: R = nil
  block:
    let e = R(msg: "abc")
    c = e
  c

proc inBranch(cond: bool): string =
  var c = ""
  if cond:
    let e = "d" & $'e' & "f"
    c = e
  c

proc main() =
  let x = inBlock()
  let y = R(msg: "xyz")
  echo x.msg
  doAssert y.msg == "xyz"

  let s = inBranch(true)
  let t = "x" & $'y' & "z"
  echo s
  doAssert t == "xyz"

  let z = block:
    var c: R = nil
    block:
      let e = R(msg: "ghi")
      c = e
    c
  let w = R(msg: "xyz")
  echo z.msg
  doAssert w.msg == "xyz"

main()
