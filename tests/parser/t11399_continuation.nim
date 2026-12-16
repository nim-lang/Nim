discard """
  output: '''
5
3
caught
a
b
'''
"""

# bug #11399: when the statement starts its own line, the operand may still
# continue on a more indented line

proc f(x: int): int =
  if x == 0:
    return
      5
  x

proc g() =
  raise
    newException(ValueError, "zero")

iterator items2(): string =
  yield
    "a"
  yield "b"

proc h(): int = 3

echo f(0)
discard
  h()
echo h()
try:
  g()
except ValueError:
  echo "caught"
for s in items2(): echo s
