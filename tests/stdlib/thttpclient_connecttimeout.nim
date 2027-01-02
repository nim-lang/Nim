discard """
  matrix: "--mm:refc; --mm:orc"
  joinable: false
"""

# bug #24900

import std/[assertions, httpclient, net, os, typedthreads]

proc listenOnLoopback(backlog: cint): (Socket, Port) =
  let server = newSocket()
  server.bindAddr(Port(0), "127.0.0.1")
  server.listen(backlog)
  result = (server, server.getLocalAddr()[1])

doAssert newHttpClient().connectTimeout == -1

when defined(linux): # drops connections if the backlog is full, macOS resets them
  from std/posix import alarm, signal, SIGALRM

  proc openFiles(): int =
    for _ in walkDir("/proc/self/fd"): inc result

  block: # a server that does not answer
    let (server, port) = listenOnLoopback(1)
    for i in 0 ..< 8: # fill the backlog
      try: newSocket().connect("127.0.0.1", port, timeout = 0)
      except TimeoutError: discard

    let before = openFiles()
    discard signal(SIGALRM, proc (s: cint) {.noconv.} = discard)
    discard alarm(1) # a signal does not end the wait
    let client = newHttpClient(connectTimeout = 1500)
    doAssertRaises(TimeoutError): discard client.getContent("http://127.0.0.1:" & $port)
    doAssertRaises(TimeoutError): discard net.dial("127.0.0.1", port, timeout = 0)
    doAssert openFiles() == before
    server.close()

block: # a refused connection is not a timeout
  let (server, port) = listenOnLoopback(1)
  server.close()
  # Windows repeats a refused connect for a while before it reports the error
  for timeout in [20000, high(int)]:
    doAssertRaises(OSError): discard net.dial("127.0.0.1", port, timeout = timeout)

block: # the timeout does not affect a connection that was made
  proc serve(server: Socket) {.thread.} =
    var client: Socket
    server.accept(client)
    while client.recvLine() != "\r\n": discard
    sleep(600)
    client.send("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
    client.close()

  let (server, port) = listenOnLoopback(5)
  var thread: Thread[Socket]
  createThread(thread, serve, server)
  # `localhost` can have an IPv6 address too, where nobody listens
  let client = newHttpClient(connectTimeout = 500)
  doAssert client.getContent("http://localhost:" & $port) == "ok"
  joinThread(thread)
  client.close()
  server.close()
