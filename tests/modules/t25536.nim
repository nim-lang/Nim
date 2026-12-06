discard """
  output: "42"
"""

# bug #25536: `from m import x` failed when the first symbol named `x` in the
# interface of `m` was a re-exported module of the same name.
from ./m25536a import m25536b
echo m25536b()
