discard """
  targets: "c js"
  output: '''
123 3
0
0
side
1
side
1
'''
"""

# https://github.com/nim-lang/Nim/issues/22239

func number(lit: string): string =
  for b in lit:
    result.add:
      if b in '0'..'9': b
      elif b == '_': continue
      else: raise newException(ValueError, "not a valid digit")

let s = number "1_2_3"
echo s, " ", s.len

# a `break` out of a block expression skips the evaluation of its value
proc side(): int =
  echo "side"
  1

proc brk(c: bool): int =
  let x = block a:
    if c: break a
    side()
  x

proc cont(c: bool): int =
  for i in 0..0:
    let v = block:
      if c: continue
      side()
    result += v
  result += 7

echo brk(true)
echo cont(true) - 7
echo cont(false) - 7
echo brk(false)
