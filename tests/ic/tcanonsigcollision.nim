discard """
output: '''3 2'''
"""

# Two procs whose signature types hash to the same NIF name. The second one
# keeps its counter as its name, but the backend renamed it to the hash, so both
# procs got the same signature ("param not init").
#
# The module name depends on this file's path, so the colliding proc names are
# searched for at compile time. The helpers copy `icmodnames.moduleSuffix` and
# `ast2nif.canonHash`.

import std/macros

type Foo = object
  a: int

proc fnv(h: uint32; s: string): uint32 =
  result = h
  for ch in s:
    result = (result xor uint32(ord(ch))) * 0x01000193'u32

proc uhash(s: string): uint32 =
  for c in s:
    result = result + uint32(c)
    result = result + (result shl 10'u32)
    result = result xor (result shr 6'u32)
  result = result + result shl 3'u32
  result = result xor (result shr 11'u32)
  result = result + result shl 15'u32

proc moduleSuffix(path: string): string =
  # `currentSourcePath` is already absolute and normalized.
  const Base36 = "0123456789abcdefghijklmnopqrstuvwxyz"
  var start = 0
  for i, c in path:
    if c in {'/', '\\'}: start = i + 1
  result = path.substr(start, start + 2)
  var id = uhash(path)
  while id > 0'u32:
    result.add Base36[int(id mod 36'u32)]
    id = id div 36'u32

proc name(i: int): string =
  # `q` and 7 scrambled letters. Counting (`c0`, `c1`, ...) needs ~600k tries:
  # FNV-1a rarely collides names that differ only in their last characters.
  var x = uint32(i) * 2654435761'u32
  result = "q"
  for _ in 0 ..< 7:
    result.add char(ord('a') + int(x mod 26))
    x = x div 26

macro collidingProcs(): untyped =
  # Try names until two collide (about 40k tries). The `.0.<suffix>` after the
  # name is not hashed: the low 30 bits of FNV-1a depend only on the low 30 bits
  # of the state, so names that collide before it also collide after it.
  let suffix = moduleSuffix(currentSourcePath())
  let prefix = fnv(0x811C9DC5'u32, "sig|" & suffix & "|")
  const Slots = 1 shl 17
  var slots = newSeq[int](Slots)  # (hash shl 20) or (i + 1); 0 = empty
  var a, b = -1
  var i = 0
  while b < 0:
    let h = int(fnv(prefix, name(i)) and 0x3FFF_FFFF'u32)
    let s = h and (Slots - 1)
    if slots[s] != 0 and slots[s] shr 20 == h:
      a = (slots[s] and 0xFFFFF) - 1
      b = i
    else:
      slots[s] = (h shl 20) or (i + 1)
    inc i
    doAssert i < 0xFFFFF
  let ca = ident(name(a))
  let cb = ident(name(b))
  result = quote do:
    proc `ca`(x: Foo): string = $x.a
    proc `cb`(x: seq[byte]): string = $x.len
    echo `ca`(Foo(a: 3)), " ", `cb`(@[1'u8, 2])

collidingProcs()
