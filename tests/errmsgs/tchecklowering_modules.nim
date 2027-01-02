discard """
  cmd: "nim check --hints:off $file"
  action: reject
  errormsg: "'=copy' is not available for type <Foo>"
  file: "mchecklowering.nim"
  nimoutFull: true
  nimout: '''
mchecklowering.nim(14, 11) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of 't'; another read is done here: mchecklowering.nim(15, 16); routine: inProc
mchecklowering.nim(19, 11) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of 't'; another read is done here: mchecklowering.nim(20, 16); routine: inGeneric
mchecklowering.nim(19, 11) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of 't'; another read is done here: mchecklowering.nim(20, 16); routine: inGeneric
'''
"""

# Given routines of another module that copy a value whose `=copy` is an error,
# used by two modules, when the project is checked, then each error is reported
# once: a routine by the module that defines it, a generic instance by the
# module that instantiates it, however many modules use it afterwards.
import mchecklowering, mchecklowering2

let keep = mk(0)
discard keep.x
inProc()
viaB()
inGeneric(1)
inGeneric("s")
