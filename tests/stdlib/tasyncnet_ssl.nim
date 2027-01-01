discard """
  matrix: "-d:ssl"
"""

import std/[asyncdispatch, asyncnet, net, strutils, assertions]
from stdtest/testutils import disableSSLTesting

when not disableSSLTesting():
  from std/openssl import SSL_get_shutdown, SSL_RECEIVED_SHUTDOWN
  when defined(windows):
    from std/winlean import shutdown
  else:
    from std/posix import shutdown, SHUT_WR
  const
    localhostCert = "tests/stdlib/thttpclient_ssl_cert.pem" # CN=localhost
    localhostKey = "tests/stdlib/thttpclient_ssl_key.pem"
    wrongCert = "tests/stdlib/tasyncnet_ssl_wrong_cert.pem" # CN=wrong.example
    ipCert = "tests/stdlib/tasyncnet_ssl_ip_cert.pem" # IP SAN 127.0.0.1

  proc serveOnce(server: AsyncSocket, ctx: SslContext) {.async.} =
    try:
      let peer = await server.accept()
      ctx.wrapConnectedSocket(peer, handshakeAsServer)
      await peer.send("hello")
      peer.close()
    except CatchableError:
      discard # the client rejects the certificate and drops the connection

  proc newServer(): AsyncSocket =
    result = newAsyncSocket()
    result.bindAddr(Port(0), "127.0.0.1")
    result.listen()

  proc trusting(certFile: string): SslContext =
    newContext(verifyMode = CVerifyPeer, caFile = certFile)

  proc viaConnect(ctx: SslContext, certFile, keyFile: string,
                  host = "localhost"): Future[string] {.async.} =
    let server = newServer()
    let served = serveOnce(server, newContext(certFile = certFile, keyFile = keyFile))
    let client = newAsyncSocket()
    defer:
      client.close()
      server.close()
    ctx.wrapSocket(client)
    await client.connect(host, server.getLocalAddr()[1])
    result = await client.recv(5)
    await served

  proc viaWrapConnected(ctx: SslContext, hostname: string): Future[string] {.async.} =
    let server = newServer()
    let served = serveOnce(server, newContext(certFile = localhostCert, keyFile = localhostKey))
    let client = newAsyncSocket()
    defer:
      client.close()
      server.close()
    await client.connect("127.0.0.1", server.getLocalAddr()[1])
    ctx.wrapConnectedSocket(client, handshakeAsClient, hostname)
    result = await client.recv(5)
    await served

  proc rejected(fut: Future[string]): bool =
    try:
      discard waitFor fut
    except SslError as e:
      result = "SSL Certificate check failed" in e.msg

  block matching_certificate_connect:
    doAssert waitFor(viaConnect(trusting(localhostCert), localhostCert, localhostKey)) == "hello"

  block mismatched_certificate_connect:
    doAssert rejected(viaConnect(trusting(wrongCert), wrongCert, wrongCert))

  block mismatched_certificate_connect_verify_none:
    let ctx = newContext(verifyMode = CVerifyNone)
    doAssert waitFor(viaConnect(ctx, wrongCert, wrongCert)) == "hello"

  block matching_certificate_wrap_connected:
    doAssert waitFor(viaWrapConnected(trusting(localhostCert), "localhost")) == "hello"

  block mismatched_certificate_wrap_connected:
    doAssert rejected(viaWrapConnected(trusting(localhostCert), "wrong.example"))

  block ip_address_not_in_certificate:
    # a certificate for "localhost" is not valid for the address 127.0.0.1
    doAssert rejected(viaConnect(trusting(localhostCert), localhostCert, localhostKey, "127.0.0.1"))

  block ip_address_in_certificate:
    doAssert waitFor(viaConnect(trusting(ipCert), ipCert, ipCert, "127.0.0.1")) == "hello"

  block ip_address_other_certificate:
    doAssert rejected(viaConnect(trusting(wrongCert), wrongCert, wrongCert, "127.0.0.1"))

  block ip_address_wrap_connected:
    doAssert rejected(viaWrapConnected(trusting(localhostCert), "127.0.0.1"))

  block ip_address_verify_none:
    let ctx = newContext(verifyMode = CVerifyNone)
    doAssert waitFor(viaConnect(ctx, localhostCert, localhostKey, "127.0.0.1")) == "hello"

  block mismatched_certificate_wrap_connected_verify_none:
    let ctx = newContext(verifyMode = CVerifyNone)
    doAssert waitFor(viaWrapConnected(ctx, "wrong.example")) == "hello"

  proc shutdownWrite(socket: AsyncSocket) =
    when defined(windows):
      doAssert shutdown(socket.getFd(), 1.cint) == 0
    else:
      doAssert shutdown(socket.getFd(), SHUT_WR) == 0

  proc openTlsPair(): Future[tuple[
      clientCtx, serverCtx: SslContext,
      server, client, peer: AsyncSocket]] {.async.} =
    let clientCtx = trusting(ipCert)
    let serverCtx = newContext(certFile = ipCert, keyFile = ipCert)
    let server = newServer()
    let client = newAsyncSocket()
    clientCtx.wrapSocket(client)
    let connected = client.connect("127.0.0.1", server.getLocalAddr()[1])
    let peer = await server.accept()
    serverCtx.wrapConnectedSocket(peer, handshakeAsServer)
    await peer.send("hello")
    await connected
    doAssert (await client.recv(5)) == "hello"
    result = (clientCtx, serverCtx, server, client, peer)

  proc checkShutdown(clientFirst: bool) {.async.} =
    let (clientCtx, serverCtx, server, client, peer) = await openTlsPair()
    defer:
      peer.close()
      client.close()
      server.close()
      serverCtx.destroyContext()
      clientCtx.destroyContext()

    let (sender, receiver) = if clientFirst: (client, peer) else: (peer, client)
    let closing = sender.closeGracefully()
    when not defined(windows):
      doAssert not closing.finished
    await sender.closeGracefully()
    doAssert sender.isClosed
    await closing
    # Without SafeDisconn, a bare TCP EOF raises instead of returning "".
    doAssert (await receiver.recv(1, {})) == ""
    let state = SSL_get_shutdown(receiver.sslHandle)
    doAssert (state and SSL_RECEIVED_SHUTDOWN) != 0
    await receiver.closeGracefully()
    doAssert receiver.isClosed

  proc checkFatalTlsError() {.async.} =
    let (clientCtx, serverCtx, server, client, peer) = await openTlsPair()
    defer:
      peer.close()
      client.close()
      server.close()
      serverCtx.destroyContext()
      clientCtx.destroyContext()

    # Corrupt the TLS record stream to trigger a fatal SSL_ERROR_SSL.
    await peer.getFd().AsyncFD.send("not a valid tls record!!!!!!!!!!")
    var sawSslError = false
    try:
      discard await client.recv(1)
    except SslError:
      sawSslError = true
    doAssert sawSslError
    await client.closeGracefully({})
    doAssert client.isClosed

  proc checkPeerAbruptEof() {.async.} =
    let (clientCtx, serverCtx, server, client, peer) = await openTlsPair()
    defer:
      peer.close()
      client.close()
      server.close()
      serverCtx.destroyContext()
      clientCtx.destroyContext()

    peer.close()
    doAssert (await client.recv(1)) == ""
    # Abrupt peer EOF sets sslNoShutdown, so closeGracefully skips writing even without SafeDisconn.
    await client.closeGracefully({})
    doAssert client.isClosed

  proc checkWriteFailure(safeDisconn: bool) {.async.} =
    let (clientCtx, serverCtx, server, client, peer) = await openTlsPair()
    defer:
      peer.close()
      client.close()
      server.close()
      serverCtx.destroyContext()
      clientCtx.destroyContext()

    shutdownWrite(client)
    if safeDisconn:
      await client.closeGracefully()
    else:
      let f1 = client.closeGracefully({})
      let f2 =
        if not f1.finished: client.closeGracefully({})
        else: nil
      var raised1 = false
      try:
        await f1
      except OSError:
        raised1 = true
      doAssert raised1
      if f2 != nil:
        var raised2 = false
        try:
          await f2
        except OSError:
          raised2 = true
        doAssert raised2
    doAssert client.isClosed

  proc checkIoDuringShutdown() {.async.} =
    let (clientCtx, serverCtx, server, client, peer) = await openTlsPair()
    defer:
      peer.close()
      client.close()
      server.close()
      serverCtx.destroyContext()
      clientCtx.destroyContext()

    let closing = client.closeGracefully()
    if not closing.finished:
      var raisedSslError = false
      try:
        await client.send("after shutdown")
      except SslError:
        raisedSslError = true
      doAssert raisedSslError
    await closing
    doAssert client.isClosed
    doAssert (await peer.recv(1, {})) == ""

  proc checkFailedCertCheckClose() {.async.} =
    let clientCtx = trusting(ipCert)
    defer: clientCtx.destroyContext()
    let serverCtx = newContext(certFile = ipCert, keyFile = ipCert)
    defer: serverCtx.destroyContext()
    let server = newServer()
    defer: server.close()
    let client = newAsyncSocket()
    defer: client.close()
    await client.connect("127.0.0.1", server.getLocalAddr()[1])
    let peer = await server.accept()
    defer: peer.close()
    serverCtx.wrapConnectedSocket(peer, handshakeAsServer)
    clientCtx.wrapConnectedSocket(client, handshakeAsClient, "wrong.example")
    let serverSend = peer.send("hello")
    var rejectedCert = false
    try:
      discard await client.recv(5)
    except SslError:
      rejectedCert = true
    doAssert rejectedCert
    await client.closeGracefully({})
    doAssert client.isClosed
    try:
      await serverSend
    except CatchableError:
      discard

  block: # bug #27216
    doAssert waitFor checkShutdown(clientFirst = true).withTimeout(5000)
    doAssert waitFor checkShutdown(clientFirst = false).withTimeout(5000)
    doAssert waitFor checkFatalTlsError().withTimeout(5000)
    doAssert waitFor checkPeerAbruptEof().withTimeout(5000)
    doAssert waitFor checkWriteFailure(safeDisconn = true).withTimeout(5000)
    doAssert waitFor checkWriteFailure(safeDisconn = false).withTimeout(5000)
    doAssert waitFor checkIoDuringShutdown().withTimeout(5000)
    doAssert waitFor checkFailedCertCheckClose().withTimeout(5000)

  block plain_socket:
    let socket = newAsyncSocket()
    waitFor socket.closeGracefully()
    doAssert socket.isClosed
    waitFor socket.closeGracefully()
    doAssert socket.isClosed

  block before_handshake:
    let ctx = trusting(ipCert)
    defer: ctx.destroyContext()
    let socket = newAsyncSocket()
    ctx.wrapSocket(socket)
    waitFor socket.closeGracefully()
    doAssert socket.isClosed

    let server = newServer()
    defer: server.close()
    let connected = newAsyncSocket()
    defer: connected.close()
    waitFor connected.connect("127.0.0.1", server.getLocalAddr()[1])
    let peer = waitFor server.accept()
    defer: peer.close()
    ctx.wrapConnectedSocket(connected, handshakeAsClient, "127.0.0.1")
    waitFor connected.closeGracefully({})
    doAssert connected.isClosed
