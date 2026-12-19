discard """
  cmd: "nim check $file"
  action: reject
  nimout: '''
t20974_closure.nim(16, 8) Error: 'captures' is a closure and cannot be {.exportc.}
t20974_closure.nim(19, 8) Error: 'explicit' is a closure and cannot be {.exportc.}
'''
"""

# bug #20974: a nested routine that is a closure (because it captures
# variables, or explicitly) has no stable C signature, so promising a C name
# for it is an error instead of being silently dropped

proc heya* =
  var x = 3
  proc captures {.exportc.} =
    echo x

  proc explicit {.closure, exportc.} =
    echo "e"

heya()
