discard """
  matrix: "--mm:refc; --mm:orc"
  output: '''
OM
NIM
3
NIM
NIM
Hello server!
Hi there client!
'''"""
import std/socketstreams, net, streams
import std/assertions

block UDP:
  var recvSocket = newSocket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
  var recvStream = newReadSocketStream(recvSocket)
  recvSocket.bindAddr(Port(12345), "127.0.0.1")

  var sendSocket = newSocket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
  sendSocket.connect("127.0.0.1", Port(12345))
  var sendStream = newWriteSocketStream(sendSocket)
  sendStream.write "NOM\n"
  sendStream.setPosition(1)
  echo sendStream.peekStr(2)
  sendStream.write "I"
  sendStream.setPosition(0)
  echo sendStream.readStr(3)
  echo sendStream.getPosition()
  sendStream.flush()

  echo recvStream.readLine()
  recvStream.setPosition(0)
  echo recvStream.readLine()
  recvStream.close()

block TCP:
  var server = newSocket()
  server.setSockOpt(OptReusePort, true)
  server.bindAddr(Port(12345))
  server.listen()

  var
    client = newSocket()
    clientRequestStream = newWriteSocketStream(client)
    clientResponseStream = newReadSocketStream(client)
  client.connect("127.0.0.1", Port(12345))
  clientRequestStream.writeLine("Hello server!")
  clientRequestStream.flush()

  var
    incoming: Socket
    address: string
  server.acceptAddr(incoming, address)
  var
    serverRequestStream = newReadSocketStream(incoming)
    serverResponseStream = newWriteSocketStream(incoming)
  echo serverRequestStream.readLine()
  serverResponseStream.writeLine("Hi there client!")
  serverResponseStream.flush()
  serverResponseStream.close()
  serverRequestStream.close()

  echo clientResponseStream.readLine()
  clientResponseStream.close()
  clientRequestStream.close()

template withReadStream(stream, sender, port, body: untyped) =
  ## `stream` reads the datagrams that `sender` sends to `port` on the loopback interface
  block:
    let (rsock, port) = block:
      let s = newSocket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
      s.bindAddr(Port(0), "127.0.0.1")
      let (_, p) = s.getLocalAddr()
      (s, p)
    let sender = newSocket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    let stream = newReadSocketStream(rsock)
    try:
      body
    finally:
      stream.close()
      sender.close()

template withWriteStream(ws, peer, body: untyped) =
  ## `ws` writes to the connected socket `peer` on the loopback interface
  block:
    let server = newSocket()
    server.bindAddr(Port(0), "127.0.0.1")
    server.listen()
    let (_, serverPort) = server.getLocalAddr()
    let client = newSocket()
    client.connect("127.0.0.1", serverPort)
    var peer: Socket
    server.accept(peer)
    let ws = newWriteSocketStream(client)
    try:
      body
    finally:
      ws.close()
      peer.close()
      server.close()

block readStreamKeepsReceivedBytes:
  withReadStream(stream, sender, port):
    sender.sendTo("127.0.0.1", port, "SOME REQUEST\n")
    doAssert stream.readStr(13) == "SOME REQUEST\n"
    doAssert stream.getPosition() == 13
    # the bytes are read again from the buffer, not from the socket
    stream.setPosition(0)
    doAssert stream.readLine() == "SOME REQUEST"
    stream.resetStream()
    doAssert stream.getPosition() == 0
    sender.sendTo("127.0.0.1", port, "second\n")
    doAssert stream.readStr(7) == "second\n"

block readStreamReadAndPeekAtPosition:
  withReadStream(stream, sender, port):
    sender.sendTo("127.0.0.1", port, "second\n")
    doAssert stream.readStr(7) == "second\n"
    stream.setPosition(2)
    doAssert stream.readStr(3) == "con"
    doAssert stream.getPosition() == 5
    stream.setPosition(1)
    doAssert stream.peekStr(4) == "econ"
    doAssert stream.getPosition() == 1

block readStreamZeroLengthReads:
  withReadStream(stream, sender, port):
    sender.sendTo("127.0.0.1", port, "second\n")
    doAssert stream.readStr(7) == "second\n"
    stream.setPosition(1)
    var b: array[4, char]
    doAssert stream.readData(addr b, 0) == 0
    doAssert stream.peekData(addr b, 0) == 0
    doAssert stream.readStr(0) == ""

block readStreamReadDataStrFillsTheSlice:
  withReadStream(stream, sender, port):
    sender.sendTo("127.0.0.1", port, "abcdefghij")
    var sbuf = newString(10)
    doAssert stream.readDataStr(sbuf, 2 .. 5) == 4
    doAssert sbuf[2 .. 5] == "abcd"
    stream.setPosition(0)
    doAssert stream.readDataStr(sbuf, 5 .. 4) == 0
    doAssert stream.readDataStr(sbuf, 0 .. 0) == 1
    doAssert sbuf[0] == 'a'

block writeStreamReadsBackWhatWasWritten:
  withWriteStream(ws, peer):
    doAssert ws.atEnd
    ws.write "NOM"
    doAssert ws.atEnd
    ws.setPosition(1)
    doAssert not ws.atEnd
    doAssert ws.peekStr(2) == "OM"
    ws.write "I"
    ws.setPosition(0)
    doAssert ws.readStr(3) == "NIM"
    doAssert ws.getPosition() == 3
    doAssert ws.atEnd

block writeStreamCannotReadPastTheBuffer:
  withWriteStream(ws, peer):
    ws.write "NIM"
    ws.setPosition(3)
    doAssertRaises(IOError): discard ws.readStr(1)
    doAssertRaises(IOError): discard ws.peekChar()
    ws.setPosition(2)
    doAssertRaises(IOError): discard ws.readStr(2)
    doAssertRaises(IOError): discard ws.peekStr(5)
    # reading zero bytes at the end of the buffer is not an error
    var zb: array[2, char]
    ws.setPosition(3)
    doAssert ws.readData(addr zb, 0) == 0

block writeStreamFlushSendsTheBuffer:
  withWriteStream(ws, peer):
    ws.write "NIM"
    ws.flush()
    var got = newString(16)
    let n = peer.recv(got, 3)
    doAssert n == 3
    doAssert got[0 ..< n] == "NIM"
    # a stream that was not at its end cannot be written to
    ws.setPosition(1)
    doAssertRaises(IOError): ws.write "I"
    # reset: buffer empty, position 0, writing allowed again
    ws.resetStream()
    doAssert ws.getPosition() == 0
    doAssert ws.atEnd
    ws.write "xy"
    ws.flush()
    let n2 = peer.recv(got, 2)
    doAssert n2 == 2
    doAssert got[0 ..< n2] == "xy"
