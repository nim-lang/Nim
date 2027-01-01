discard """
  matrix: "--mm:arc; --mm:refc; -d:ssl"
  joinable: false
"""

# The credentials of a proxy are sent to the proxy only, not to the origin.

import std/[httpclient, asyncdispatch, asyncnet, assertions, base64, net, strutils]
when defined(ssl):
  from stdtest/testutils import disableSSLTesting

const
  okReply = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
  proxyAuth = "Proxy-Authorization: Basic " & encode("user:secret")
  certFile = "tests/stdlib/thttpclient_ssl_cert.pem"
  keyFile = "tests/stdlib/thttpclient_ssl_key.pem"

type Seen = ref object
  socksAuth: string      # credentials received in the SOCKS5 handshake
  toProxy: seq[string]   # requests read by the proxy
  toOrigin: seq[string]  # requests read by the origin

proc readRequest(s: AsyncSocket; start = ""): Future[string] {.async.} =
  result = start
  while not result.endsWith("\r\n\r\n"):
    let c = await s.recv(1)
    doAssert c.len == 1, "connection closed"
    result.add c

proc serve(server: AsyncSocket; seen: Seen) {.async.} =
  ## Handles one connection, as the proxy and as the origin behind it.
  let s = await server.accept()
  let first = await s.recv(1)
  if first == "\x05":
    let methods = await s.recv(ord((await s.recv(1))[0]))
    if '\x02' in methods:
      await s.send("\x05\x02")
      doAssert (await s.recv(1)) == "\x01"
      let user = await s.recv(ord((await s.recv(1))[0]))
      let password = await s.recv(ord((await s.recv(1))[0]))
      seen.socksAuth = user & ":" & password
      await s.send("\x01\x00")
    else:
      await s.send("\x05\x00")
    doAssert (await s.recv(4)) == "\x05\x01\x00\x03"
    discard await s.recv(ord((await s.recv(1))[0]) + 2) # host and port
    await s.send("\x05\x00\x00\x01\x00\x00\x00\x00\x00\x00")
    seen.toOrigin.add await s.readRequest()
  else:
    let request = await s.readRequest(first)
    seen.toProxy.add request
    if request.startsWith("CONNECT "):
      await s.send("HTTP/1.1 200 OK\r\n\r\n")
      when defined(ssl):
        let ctx = newContext(verifyMode = CVerifyNone, certFile = certFile,
                             keyFile = keyFile)
        ctx.wrapConnectedSocket(s, handshakeAsServer)
      seen.toOrigin.add await s.readRequest()
  await s.send(okReply)
  s.close()

proc fetch(proxyScheme, url: string): Future[Seen] {.async.} =
  result = Seen()
  let server = newAsyncSocket()
  server.bindAddr(Port(0), "127.0.0.1")
  server.listen()
  let served = serve(server, result)
  let proxy = newProxy(proxyScheme & "127.0.0.1:" & $server.getLocalAddr()[1].uint16)
  when defined(ssl):
    let client = newAsyncHttpClient(proxy = proxy,
                                    sslContext = newContext(verifyMode = CVerifyNone))
  else:
    let client = newAsyncHttpClient(proxy = proxy)
  doAssert (await client.getContent(url)) == "ok"
  await served
  client.close()
  server.close()

proc main() {.async.} =
  for scheme in ["socks5h://user:secret@", "SOCKS5H://user:secret@"]:
    let seen = await fetch(scheme, "http://origin.test/path?q=1")
    doAssert seen.socksAuth == "user:secret"
    doAssert seen.toOrigin.len == 1
    doAssert seen.toOrigin[0].startsWith("GET /path?q=1 HTTP/1.1\r\n"), seen.toOrigin[0]
    doAssert "proxy-authorization" notin seen.toOrigin[0].toLowerAscii, seen.toOrigin[0]

  block: # a HTTP proxy still gets the credentials and the absolute URL
    let seen = await fetch("http://user:secret@", "http://origin.test/path")
    doAssert seen.toProxy.len == 1
    doAssert seen.toProxy[0].startsWith("GET http://origin.test/path HTTP/1.1\r\n")
    doAssert proxyAuth in seen.toProxy[0], seen.toProxy[0]

  when defined(ssl):
    if not disableSSLTesting(): # CONNECT has the credentials, the tunneled request not
      let seen = await fetch("http://user:secret@", "https://origin.test/path")
      doAssert seen.toProxy.len == 1
      doAssert seen.toProxy[0].startsWith("CONNECT origin.test:443 HTTP/1.1\r\n")
      doAssert proxyAuth in seen.toProxy[0], seen.toProxy[0]
      doAssert seen.toOrigin.len == 1
      doAssert seen.toOrigin[0].startsWith("GET /path HTTP/1.1\r\n")
      doAssert "proxy-authorization" notin seen.toOrigin[0].toLowerAscii, seen.toOrigin[0]

waitFor main()
