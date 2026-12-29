discard """
  targets: "c js"
  output: '''
0.5
0.5
0.5
2.5
'''
"""

# https://github.com/nim-lang/Nim/issues/23746

# `int` is 32 bits on the JS backend, so an `int64` operand cannot be
# implicitly narrowed to `int` there. `/` must accept `int64` itself.
echo 1.int64 / 2.int64
echo 1.int64 / 2
echo 1 / 2.int64
let a = 5.int64
let b = 2.int64
echo a / b
