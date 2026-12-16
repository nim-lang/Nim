discard """
  targets: "c"
  matrix: "-d:danger --passC:-fsanitize=signed-integer-overflow --passC:-fsanitize-undefined-trap-on-error"
  output: '''
1
2
0
1
'''
"""

# Unsigned multiplication wraps around. In C, operands narrower than `int` are
# promoted to signed `int`, so 65535 * 65535 used to overflow (undefined
# behaviour) in the generated code. The check traps instead of linking the
# sanitizer runtime, which is missing on Alpine and on mingw.

proc mul16(a, b: uint16): uint16 {.noinline.} = a * b
proc mul8(a, b: uint8): uint8 {.noinline.} = a * b

echo mul16(65535'u16, 65535'u16)
echo mul16(65535'u16, 65534'u16)
echo mul16(256'u16, 256'u16)
echo mul8(255'u8, 255'u8)
