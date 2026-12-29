discard """
  matrix: "--mm:arc; --mm:refc"
  joinable: false
"""

# Credentials are not sent to another origin when following a redirect.

import std/[asynchttpserver, httpclient, asyncdispatch, assertions, strutils, tables]

type Seen = ref object
  requests: seq[(string, HttpHeaders)]

proc serveForever(server: AsyncHttpServer; seen: Seen; target: ref string) {.async.} =
  proc cb(req: Request) {.async, gcsafe.} =
    # `req.headers` is reused for the next request on the connection
    let headers = newHttpHeaders()
    headers.table[] = req.headers.table[]
    seen.requests.add (req.url.path, headers)
    if req.url.path == "/redirect":
      await req.respond(Http302, "", newHttpHeaders({"Location": target[]}))
    elif req.url.path == "/back":
      await req.respond(Http302, "", newHttpHeaders({"Location": target[] & "/final"}))
    else:
      await req.respond(Http200, "ok")
  try:
    while true:
      await server.acceptRequest(cb)
  except OSError:
    discard # the server was closed

proc rawHeaders(): HttpHeaders =
  # keys that are written to the table directly are not normalized
  result = newHttpHeaders()
  result.table["AUTHORIZATION"] = @["Bearer raw"]
  result.table["Cookie"] = @["sid=raw"]
  result.table["X-Keep"] = @["1"]

proc main() {.async.} =
  let a = newAsyncHttpServer()
  a.listen(Port(0), address = "127.0.0.1")
  let b = newAsyncHttpServer()
  b.listen(Port(0), address = "127.0.0.1")
  let urlA = "http://127.0.0.1:" & $a.getPort.uint16
  let urlB = "http://127.0.0.1:" & $b.getPort.uint16
  let seenA = Seen()
  let seenB = Seen()
  let targetA = new string
  let targetB = new string
  asyncCheck serveForever(a, seenA, targetA)
  asyncCheck serveForever(b, seenB, targetB)

  proc newClient(): AsyncHttpClient =
    newAsyncHttpClient(headers = newHttpHeaders({
      "Authorization": "Bearer client", "Cookie": "sid=client"}))

  block: # same origin keeps the credentials
    targetA[] = urlA & "/final"
    let client = newClient()
    let resp = await client.get(urlA & "/redirect")
    doAssert resp.code == Http200
    client.close()
    doAssert seenA.requests.len == 2
    let h = seenA.requests[1][1]
    doAssert h["Authorization"] == "Bearer client"
    doAssert h["Cookie"] == "sid=client"
    seenA.requests.setLen 0

  block: # another origin (here: another port) gets neither
    targetA[] = urlB & "/final"
    let client = newClient()
    let perRequest = newHttpHeaders({"Authorization": "Bearer request",
                                     "Cookie": "sid=request", "X-Keep": "1"})
    let resp = await client.request(urlA & "/redirect", headers = perRequest)
    doAssert resp.code == Http200
    client.close()
    doAssert seenA.requests.len == 1
    doAssert seenA.requests[0][1]["Authorization"] == "Bearer request"
    doAssert seenB.requests.len == 1
    let h = seenB.requests[0][1]
    doAssert not h.hasKey("Authorization"), $h
    doAssert not h.hasKey("Cookie"), $h
    doAssert h["X-Keep"] == "1"
    doAssert h["Host"] == urlB.substr("http://".len)
    # the caller's headers are not modified
    doAssert perRequest["Authorization"] == "Bearer request"
    doAssert perRequest["Cookie"] == "sid=request"
    seenA.requests.setLen 0
    seenB.requests.setLen 0

  block: # and a redirect back to the original origin does not restore them
    targetA[] = urlB & "/back"
    targetB[] = urlA
    let client = newClient()
    let resp = await client.get(urlA & "/redirect")
    doAssert resp.code == Http200
    client.close()
    doAssert seenA.requests.len == 2
    doAssert seenA.requests[0][1]["Authorization"] == "Bearer client"
    let h = seenA.requests[1][1]
    doAssert seenA.requests[1][0] == "/final"
    doAssert not h.hasKey("Authorization"), $h
    doAssert not h.hasKey("Cookie"), $h
    seenA.requests.setLen 0
    seenB.requests.setLen 0

  block: # title case headers are dropped too, GHSA-96hc-c2mm-2qf2
    targetA[] = urlB & "/final"
    let credentials = newHttpHeaders({"Authorization": "Bearer title",
      "Cookie": "sid=title", "X-Keep": "1"}, titleCase = true)
    let raw = rawHeaders()
    for (clientHeaders, headers) in [(credentials, HttpHeaders(nil)),
                                     (newHttpHeaders(), credentials),
                                     (newHttpHeaders(titleCase = true), credentials),
                                     (raw, HttpHeaders(nil))]:
      let client = newAsyncHttpClient(headers = clientHeaders)
      let resp = await client.request(urlA & "/redirect", headers = headers)
      doAssert resp.code == Http200
      client.close()
      doAssert seenA.requests.len == 1
      doAssert seenA.requests[0][1].hasKey("Authorization")
      doAssert seenA.requests[0][1].hasKey("Cookie")
      doAssert seenB.requests.len == 1
      let h = seenB.requests[0][1]
      doAssert not h.hasKey("Authorization"), $h
      doAssert not h.hasKey("Cookie"), $h
      doAssert h["X-Keep"] == "1"
      seenA.requests.setLen 0
      seenB.requests.setLen 0
    # the client's headers are not modified
    doAssert credentials["Authorization"] == "Bearer title"
    doAssert credentials["Cookie"] == "sid=title"

  block: # title case body headers are dropped when the body is
    targetA[] = urlA & "/final"
    let client = newAsyncHttpClient()
    let resp = await client.request(urlA & "/redirect", HttpPost, body = "abc",
      headers = newHttpHeaders({"Content-Type": "text/plain",
                                "Content-Length": "3"}, titleCase = true))
    doAssert resp.code == Http200
    client.close()
    doAssert seenA.requests.len == 2
    doAssert seenA.requests[0][1]["Content-Type"] == "text/plain"
    let h = seenA.requests[1][1]
    doAssert not h.hasKey("Content-Type"), $h
    doAssert not h.hasKey("Content-Length"), $h

  a.close()
  b.close()

waitFor main()
