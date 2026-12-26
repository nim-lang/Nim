discard """
  matrix: "--mm:refc; --mm:orc"
  targets: "c js"
"""


import std/[cookies, times, strtabs]
import std/assertions

let expire = fromUnix(0) + 1.seconds

let theCookies = [
  setCookie("test", "value", expire),
  setCookie("test", "value", expire.local),
  setCookie("test", "value", expire.utc)
]
let expected = "Set-Cookie: test=value; Expires=Thu, 01 Jan 1970 00:00:01 GMT"
doAssert theCookies == [expected, expected, expected]

let table = parseCookies("uid=1; kp=2")
doAssert table["uid"] == "1"
doAssert table["kp"] == "2"

block: # bug #27136
  let table = parseCookies("foo; session=abc; bar;kp=2; baz")
  doAssert table.len == 2
  doAssert table["session"] == "abc"
  doAssert table["kp"] == "2"
