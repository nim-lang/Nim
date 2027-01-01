import json, asyncdispatch
block: #6100
  let done = newFuture[int]()
  done.complete(1)

  proc asyncSum: Future[int] {.async.} =
    for _ in 1..1_000_000:
      result += await done

  let res = waitFor asyncSum()
  doAssert(res == 1_000_000)

block: #7985
  proc getData(): Future[JsonNode] {.async.} =
    result = %*{"value": 1}

  type
    MyData = object
      value: BiggestInt

  proc main() {.async.} =
    let data = to(await(getData()), MyData)
    doAssert($data == "(value: 1)")

  waitFor(main())

block: #8399
  proc bar(): Future[string] {.async.} = discard

  proc foo(line: string) {.async.} =
    var res =
      case line[0]
      of '+', '-': @[]
      of '$': (let x = await bar(); @[""])
      else: @[]

    doAssert(res == @[""])

  waitFor foo("$asd")

block: # nkCheckedFieldExpr
  proc bar(): Future[JsonNode] {.async.} =
    return newJInt(5)

  proc foo() {.async.} =
    let n = 10 + (await bar()).num
    doAssert(n == 15)

  waitFor foo()

block: # 12743

  template templ = await sleepAsync 0

  proc prc {.async.} = templ

  waitFor prc()

block: # issue #13899
  proc someConnect() {.async.} =
    await sleepAsync(1)
  proc someClose() {.async.} =
    await sleepAsync(2)
  proc testFooFails(): Future[bool] {.async.} =
    await someConnect()
    defer:
      await someClose()
      result = true
  proc testFooSucceed(): Future[bool] {.async.} =
    try:
      await someConnect()
    finally:
      await someClose()
      result = true
  doAssert waitFor testFooSucceed()
  doAssert waitFor testFooFails()

block: # issue #9313
  doAssert compiles(block:
    proc a() {.async.} =
      echo "Hi"
      quit(0)
  )

block: # bug #14714
  proc test() {.gcsafe, async.} =
    try:
      await sleepAsync(1)
      return
    except CatchableError as err:
      doAssert false, err.msg
  var caught = ""
  try:
    raise newException(CatchableError, "Not implemented")
  except CatchableError as err:
    caught = err.msg
    waitFor test() # crashed when called from within the `except` block
  doAssert caught == "Not implemented"

# bug #13512

# bug #13512: an upload larger than maxBody was never answered with 413 and the
# client's send blocked for good. Here the client really sends the whole 20 MiB
# (against a 10 MiB limit); both the upload and the answer are time-bounded.
import std/[asyncdispatch, asyncnet, asynchttpserver, assertions, strutils]

const
  limit = 10 * 1024 * 1024
  announced = 2 * limit

proc main() {.async.} =
  let server = newAsyncHttpServer(maxBody = limit)
  var handled = false
  proc handler(request: Request) {.async, gcsafe.} =
    handled = true
    await request.respond(Http200, "ok")

  server.listen(Port(0), address = "127.0.0.1")
  defer: server.close()
  let client = newAsyncSocket()
  defer: client.close()
  let accepted = server.acceptRequest(handler)
  doAssert await client.connect("127.0.0.1", server.getPort()).withTimeout(2000)
  await client.send("POST / HTTP/1.1\r\nHost: localhost\r\n" &
    "Content-Type: multipart/form-data; boundary=xyz\r\n" &
    "Content-Length: " & $announced & "\r\nConnection: close\r\n\r\n")
  proc upload() {.async.} =
    let block64k = repeat('a', 64 * 1024)
    var sent = 0
    while sent < announced:
      await client.send(block64k)
      sent += block64k.len
  let uploading = upload()
  doAssert await uploading.withTimeout(15000), "upload still blocked after 15 s"
  await uploading
  let status = client.recvLine()
  doAssert await status.withTimeout(2000), "no answer within 2 s"
  let line = await status
  # The server closes without reading the rest of the body. The reset this causes can
  # discard the answer before the client reads it (seen on Windows); the line is then empty.
  doAssert line.len == 0 or line.startsWith("HTTP/1.1 413"), "expected 413, got " & line
  doAssert await accepted.withTimeout(2000)
  doAssert not handled

waitFor main()

block: # bug #27216
  let socket = newAsyncSocket()
  waitFor socket.closeGracefully()
  doAssert socket.isClosed
  waitFor socket.closeGracefully()
  doAssert socket.isClosed
