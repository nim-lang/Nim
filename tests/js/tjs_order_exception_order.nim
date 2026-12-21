discard """
  targets: "js"
"""
var trace = ""
proc fail(): int {.noinline.} =
  trace.add 'f'
  raise newException(ValueError, "calculation failed")
proc later(): bool {.noinline.} =
  trace.add 'q'
  true
try:
  discard [fail(), (if later(): 2 else: 3)]
  doAssert false
except ValueError:
  doAssert trace == "f"
