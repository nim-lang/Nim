## The processes nimsuggest2 spawns die with it. The project it is started on
## runs this program at compile time, so the `nim` nimsuggest2 spawns starts it.
## It connects to the test and does nothing else: the connection is closed when
## it dies.

import std/[nativesockets, net, os, osproc, strutils]

const
  StartTimeout = 120_000
  DeathTimeout = 10_000

proc spawned(port: Port) =
  let socket = newSocket()
  socket.connect("127.0.0.1", port)
  sleep(StartTimeout) # do not outlive a failed test for long

proc acceptWithin(server: Socket; timeout: int): Socket =
  var fds = @[server.getFd]
  doAssert selectRead(fds, timeout) == 1,
    "nimsuggest2 did not build the project"
  server.accept(result)

proc closedWithin(client: Socket; timeout: int): bool =
  try:
    client.recv(1, timeout).len == 0
  except TimeoutError:
    false
  except OSError: # connection reset
    true

proc test(name: string; stop: proc (p: Process)) =
  let dir = getTempDir() / "nimsuggest2_kill"
  removeDir(dir)
  createDir(dir)
  let server = newSocket()
  server.bindAddr(Port(0), "127.0.0.1")
  server.listen()
  let
    cmd = quoteShellCommand([getAppFilename(), $server.getLocalAddr()[1]])
    project = dir / "project.nim"
  writeFile(project, "const output = staticExec(" & cmd.escape & ")\necho output\n")

  let p = startProcess("bin" / addFileExt("nimsuggest2_testing", ExeExt),
    args = [project, "--v4", "--autobind", "--nimcache:" & dir / "nimcache"],
    options = {poParentStreams})
  try:
    let client = server.acceptWithin(StartTimeout)
    doAssert p.running
    stop(p)
    discard p.waitForExit()
    doAssert client.closedWithin(DeathTimeout),
      name & ": a spawned process outlived nimsuggest2"
    client.close()
  finally:
    if p.running: p.kill()
    p.close()
    server.close()
  echo "OK ", name

if paramCount() == 1:
  spawned(Port(parseInt(paramStr(1))))
else:
  test("terminate", proc (p: Process) = p.terminate())
  test("kill", proc (p: Process) = p.kill())

discard """
$nimsuggest2 $file
!exec 'bin/nim r --hints:off nimsuggest/tests/tns2_kill.nim'
"""
