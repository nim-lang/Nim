discard """
  matrix: "--mm:orc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:arc -d:useMalloc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject"
  output: '''
too big
ok
'''
"""

# bug #26836: the last expression of a proc with an early `return` was
# constructed in a stack temporary and then moved into `result`

type
  Res = object
    val: array[4096, array[48, byte]]  # 192 KiB
    err: string

proc parse(n: int): Res =
  if n > 100:
    return Res(err: "too big")
  Res(err: "ok")

# globals: a local or a call temporary in the caller would be huge too
let a = parse(101)
echo a.err
let b = parse(1)
echo b.err
