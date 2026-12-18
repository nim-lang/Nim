discard """
  matrix: "--mm:refc; --mm:orc; --mm:orc -d:danger"
  targets:  "c js"
"""

import std/uri
from std/uri {.all.} as uri2 import removeDotSegments
from std/sequtils import toSeq
import std/assertions

template main() =
  block: # encodeUrl, decodeUrl
    const test1 = "abc\L+def xyz"
    doAssert encodeUrl(test1) == "abc%0A%2Bdef+xyz"
    doAssert decodeUrl(encodeUrl(test1)) == test1
    doAssert encodeUrl(test1, false) == "abc%0A%2Bdef%20xyz"
    doAssert decodeUrl(encodeUrl(test1, false), false) == test1
    doAssert decodeUrl(encodeUrl(test1)) == test1

  block: # removeDotSegments
    doAssert removeDotSegments("/foo/bar/baz") == "/foo/bar/baz"
    doAssert removeDotSegments("") == "" # empty test
    doAssert removeDotSegments(".") == "" # a single dot should yield the empty string (rule 2D of RFC-3986
    doAssert removeDotSegments("a1/a2/../a3/a4/a5/./a6/a7/././") == "a1/a3/a4/a5/a6/a7/"

    # The tests pass but removeDotSegments is NOT supposed to be called on a URL!
    doAssert removeDotSegments("https://a1/a2/../a3/a4/a5/./a6/a7/././") == "https://a1/a3/a4/a5/a6/a7/"
    doAssert removeDotSegments("http://a1/a2") == "http://a1/a2"
    doAssert removeDotSegments("http://www.ai.") == "http://www.ai."

    # Correct test-cases:
    doAssert removeDotSegments("https://a1/a2/../a3/a4/a5/./a6/a7/././".parseUri.path) == "/a3/a4/a5/a6/a7/"
    doAssert removeDotSegments("http://a1/a2".parseUri.path) == "/a2"
    doAssert removeDotSegments("http://www.ai.".parseUri.path) == ""
  
    # Now the deactivated test-cases are successfully passed
    doAssert removeDotSegments("http://www.ai./".parseUri.path) == "/"
    doAssert removeDotSegments("a/b.../c") == "a/b.../c"
    doAssert removeDotSegments("a/b../c") == "a/b../c"
    doAssert removeDotSegments("a/.../c") == "a/.../c"
    doAssert removeDotSegments("a//../b") == "a/b"  # ["a", "", UP, "b"] --> [ "a", "b" ]
    doAssert removeDotSegments("a/b/c//") == "a/b/c//" #respect empty segment
   
    when false: # xxx these cases are buggy
      # this should work, refs https://webmasters.stackexchange.com/questions/73934/how-can-urls-have-a-dot-at-the-end-e-g-www-bla-de
      doAssert removeDotSegments("http://www.ai./") == "http://www.ai./" # fails
      echo removeDotSegments("http://www.ai./")  # http://www.ai/
      echo removeDotSegments("a/b.../c") # b.c
      echo removeDotSegments("a/b../c") # bc
      echo removeDotSegments("a/.../c") # .c
      echo removeDotSegments("a//../b") # a/b
      echo removeDotSegments("a/b/c//") # a/b/c//

    # Comprehensive RFC 3986 Section 5.2.4 Test Suite

    # 1. Standard RFC 3986 Section 5.4 Normal Examples
    doAssert removeDotSegments("/a/b/c/./../../g") == "/a/g"
    doAssert removeDotSegments("mid/content.obj../foo") == "mid/content.obj../foo"

    # 2. Leading Relative Segments & Overruns (Root/Parent escapes)
    doAssert removeDotSegments("../../../../../a/b/c") == "a/b/c"
    doAssert removeDotSegments("./a/b/c") == "a/b/c"
    doAssert removeDotSegments("../a/b/c") == "a/b/c"
    doAssert removeDotSegments("/../a/b/c") == "/a/b/c"
    doAssert removeDotSegments("/../../a/b/c") == "/a/b/c"

    # 3. Trailing Corner Cases (Isolated Dot/Dot-Dot without trailing slashes)
    doAssert removeDotSegments("/.") == "/"
    doAssert removeDotSegments("/..") == "/"
    doAssert removeDotSegments(".") == ""
    doAssert removeDotSegments("..") == ""
    doAssert removeDotSegments("a/b/c/.") == "a/b/c/"
    doAssert removeDotSegments("a/b/c/..") == "a/b/"

    # 4. Empty Segments & Multiple Consecutive Slashes (RFC compliance on preservation)
    doAssert removeDotSegments("a/b/c//") == "a/b/c//"
    doAssert removeDotSegments("///a///b") == "///a///b"
    doAssert removeDotSegments("/") == "/"
    doAssert removeDotSegments("//") == "//"
    doAssert removeDotSegments("///") == "///"

    # 5. Embedded and Partial Matches (Ensuring ".." or "." within words isn't falsely stripped)
    doAssert removeDotSegments("/a/b...c/d") == "/a/b...c/d"
    doAssert removeDotSegments("/a/..b/c") == "/a/..b/c"
    doAssert removeDotSegments("/a/b../c") == "/a/b../c"
    doAssert removeDotSegments("/a/.b/c") == "/a/.b/c"
    doAssert removeDotSegments("/a/b./c") == "/a/b./c"

    # 6. Percent-Encoded Dots (Must remain opaque and uncollapsed)
    doAssert removeDotSegments("/a/%2E%2E/b") == "/a/%2E%2E/b"
    doAssert removeDotSegments("/a/%2e/b") == "/a/%2e/b"
    doAssert removeDotSegments("%2E%2E/a/b") == "%2E%2E/a/b"

    # 7. Complex Mixed Paths
    doAssert removeDotSegments("/a/./b/../../c/") == "/c/"
    doAssert removeDotSegments("/a/b/../../../../c/../d") == "/d"
    doAssert removeDotSegments("a/./b/../c/./d/../../e") == "a/e"


          

  block: # parseUri
    block:
      let org = "udp://[2001:0db8:85a3:0000:0000:8a2e:0370:7334]:8080"
      let url = parseUri(org)
      doAssert url.hostname == "2001:0db8:85a3:0000:0000:8a2e:0370:7334" # true
      let newUrl = parseUri($url)
      doAssert newUrl.hostname == "2001:0db8:85a3:0000:0000:8a2e:0370:7334" # true

    block:
      let str = "http://localhost"
      let test = parseUri(str)
      doAssert test.path == ""

    block:
      let str = "http://localhost/"
      let test = parseUri(str)
      doAssert test.path == "/"

    block:
      let str = "http://localhost:8080/test"
      let test = parseUri(str)
      doAssert test.scheme == "http"
      doAssert test.port == "8080"
      doAssert test.path == "/test"
      doAssert test.hostname == "localhost"
      doAssert($test == str)

    block:
      let str = "foo://username:password@example.com:8042/over/there" &
                "/index.dtb?type=animal&name=narwhal#nose"
      let test = parseUri(str)
      doAssert test.scheme == "foo"
      doAssert test.username == "username"
      doAssert test.password == "password"
      doAssert test.hostname == "example.com"
      doAssert test.port == "8042"
      doAssert test.path == "/over/there/index.dtb"
      doAssert test.query == "type=animal&name=narwhal"
      doAssert test.anchor == "nose"
      doAssert($test == str)

    block:
      # IPv6 address
      let str = "foo://[::1]:1234/bar?baz=true&qux#quux"
      let uri = parseUri(str)
      doAssert uri.scheme == "foo"
      doAssert uri.hostname == "::1"
      doAssert uri.port == "1234"
      doAssert uri.path == "/bar"
      doAssert uri.query == "baz=true&qux"
      doAssert uri.anchor == "quux"

    block:
      let str = "urn:example:animal:ferret:nose"
      let test = parseUri(str)
      doAssert test.scheme == "urn"
      doAssert test.path == "example:animal:ferret:nose"
      doAssert($test == str)

    block:
      let str = "mailto:username@example.com?subject=Topic"
      let test = parseUri(str)
      doAssert test.scheme == "mailto"
      doAssert test.username == "username"
      doAssert test.hostname == "example.com"
      doAssert test.query == "subject=Topic"
      doAssert($test == str)

    block:
      let str = "magnet:?xt=urn:sha1:72hsga62ba515sbd62&dn=foobar"
      let test = parseUri(str)
      doAssert test.scheme == "magnet"
      doAssert test.query == "xt=urn:sha1:72hsga62ba515sbd62&dn=foobar"
      doAssert($test == str)

    block:
      let str = "/test/foo/bar?q=2#asdf"
      let test = parseUri(str)
      doAssert test.scheme == ""
      doAssert test.path == "/test/foo/bar"
      doAssert test.query == "q=2"
      doAssert test.anchor == "asdf"
      doAssert($test == str)

    block:
      let str = "test/no/slash"
      let test = parseUri(str)
      doAssert test.path == "test/no/slash"
      doAssert($test == str)

    block:
      let str = "//git@github.com:dom96/packages"
      let test = parseUri(str)
      doAssert test.scheme == ""
      doAssert test.username == "git"
      doAssert test.hostname == "github.com"
      doAssert test.port == "dom96"
      doAssert test.path == "/packages"

    block:
      let str = "file:///foo/bar/baz.txt"
      let test = parseUri(str)
      doAssert test.scheme == "file"
      doAssert test.username == ""
      doAssert test.hostname == ""
      doAssert test.port == ""
      doAssert test.path == "/foo/bar/baz.txt"

  block: # combine
    block:
      let concat = combine(parseUri("http://google.com/foo/bar/"), parseUri("baz"))
      doAssert concat.path == "/foo/bar/baz"
      doAssert concat.hostname == "google.com"
      doAssert concat.scheme == "http"

    block:
      let concat = combine(parseUri("http://google.com/foo"), parseUri("/baz"))
      doAssert concat.path == "/baz"
      doAssert concat.hostname == "google.com"
      doAssert concat.scheme == "http"

    block:
      let concat = combine(parseUri("http://google.com/foo/test"), parseUri("bar"))
      doAssert concat.path == "/foo/bar"

    block:
      let concat = combine(parseUri("http://google.com/foo/test"), parseUri("/bar"))
      doAssert concat.path == "/bar"

    block:
      let concat = combine(parseUri("http://google.com/foo/test"), parseUri("bar"))
      doAssert concat.path == "/foo/bar"

    block:
      let concat = combine(parseUri("http://google.com/foo/test/"), parseUri("bar"))
      doAssert concat.path == "/foo/test/bar"

    block:
      let concat = combine(parseUri("http://google.com/foo/test/"), parseUri("bar/"))
      doAssert concat.path == "/foo/test/bar/"

    block:
      let concat = combine(parseUri("http://google.com/foo/test/"), parseUri("bar/"),
                           parseUri("baz"))
      doAssert concat.path == "/foo/test/bar/baz"

  block: # `/`
    block:
      let test = parseUri("http://example.com/foo") / "bar/asd"
      doAssert test.path == "/foo/bar/asd"

    block:
      let test = parseUri("http://example.com/foo/") / "/bar/asd"
      doAssert test.path == "/foo/bar/asd"

  block: # bug #3207
    doAssert parseUri("http://qq/1").combine(parseUri("https://qqq")).`$` == "https://qqq"

  block: # bug #4959
    let foo = parseUri("http://example.com") / "/baz"
    doAssert foo.path == "/baz"

  block: # bug found on stream 13/10/17
    let foo = parseUri("http://localhost:9515") / "status"
    doAssert $foo == "http://localhost:9515/status"

  block: # bug #6649 #6652
    var foo = parseUri("http://example.com")
    foo.hostname = "example.com"
    foo.path = "baz"
    doAssert $foo == "http://example.com/baz"

    foo.hostname = "example.com/"
    foo.path = "baz"
    doAssert $foo == "http://example.com/baz"

    foo.hostname = "example.com"
    foo.path = "/baz"
    doAssert $foo == "http://example.com/baz"

    foo.hostname = "example.com/"
    foo.path = "/baz"
    doAssert $foo == "http://example.com/baz"

    foo.hostname = "example.com/"
    foo.port = "8000"
    foo.path = "baz"
    doAssert $foo == "http://example.com:8000/baz"

    foo = parseUri("file:/dir/file")
    foo.path = "relative"
    doAssert $foo == "file:relative"

  block: # isAbsolute tests
    doAssert "www.google.com".parseUri().isAbsolute() == false
    doAssert "http://www.google.com".parseUri().isAbsolute() == true
    doAssert "file:/dir/file".parseUri().isAbsolute() == true
    doAssert "file://localhost/dir/file".parseUri().isAbsolute() == true
    doAssert "urn:ISSN:1535-3613".parseUri().isAbsolute() == true

    # path-relative URL *relative
    doAssert "about".parseUri().isAbsolute == false
    doAssert "about/staff.html".parseUri().isAbsolute == false
    doAssert "about/staff.html?".parseUri().isAbsolute == false
    doAssert "about/staff.html?parameters".parseUri().isAbsolute == false

    # absolute-path-relative URL *relative
    doAssert "/".parseUri().isAbsolute == false
    doAssert "/about".parseUri().isAbsolute == false
    doAssert "/about/staff.html".parseUri().isAbsolute == false
    doAssert "/about/staff.html?".parseUri().isAbsolute == false
    doAssert "/about/staff.html?parameters".parseUri().isAbsolute == false

    # scheme-relative URL *relative
    doAssert "//username:password@example.com:8888".parseUri().isAbsolute == false
    doAssert "//username@example.com".parseUri().isAbsolute == false
    doAssert "//example.com".parseUri().isAbsolute == false
    doAssert "//example.com/".parseUri().isAbsolute == false
    doAssert "//example.com/about".parseUri().isAbsolute == false
    doAssert "//example.com/about/staff.html".parseUri().isAbsolute == false
    doAssert "//example.com/about/staff.html?".parseUri().isAbsolute == false
    doAssert "//example.com/about/staff.html?parameters".parseUri().isAbsolute == false

    # absolute URL *absolute
    doAssert "https://username:password@example.com:8888".parseUri().isAbsolute == true
    doAssert "https://username@example.com".parseUri().isAbsolute == true
    doAssert "https://example.com".parseUri().isAbsolute == true
    doAssert "https://example.com/".parseUri().isAbsolute == true
    doAssert "https://example.com/about".parseUri().isAbsolute == true
    doAssert "https://example.com/about/staff.html".parseUri().isAbsolute == true
    doAssert "https://example.com/about/staff.html?".parseUri().isAbsolute == true
    doAssert "https://example.com/about/staff.html?parameters".parseUri().isAbsolute == true

  block: # encodeQuery tests
    doAssert encodeQuery({:}) == ""
    doAssert encodeQuery({"foo": "bar"}) == "foo=bar"
    doAssert encodeQuery({"foo": "bar & baz"}) == "foo=bar+%26+baz"
    doAssert encodeQuery({"foo": "bar & baz"}, usePlus = false) == "foo=bar%20%26%20baz"
    doAssert encodeQuery({"foo": ""}) == "foo"
    doAssert encodeQuery({"foo": ""}, omitEq = false) == "foo="
    doAssert encodeQuery({"a": "1", "b": "", "c": "3"}) == "a=1&b&c=3"
    doAssert encodeQuery({"a": "1", "b": "", "c": "3"}, sep = ';') == "a=1;b;c=3"
    doAssert encodeQuery({"a": "1", "b": "", "c": "3"}, omitEq = false) == "a=1&b=&c=3"
    doAssert encodeQuery({"a": "1", "b": "", "c": "3"}, omitEq = false, sep = ';') == "a=1;b=;c=3"

  block: # `?`
    block:
      var foo = parseUri("http://example.com") / "foo" ? {"bar": "1", "baz": "qux"}
      var foo1 = parseUri("http://example.com/foo?bar=1&baz=qux")
      doAssert foo == foo1
    block:
      var foo = parseUri("http://example.com") / "foo" ? {"do": "do", "bar": ""}
      var foo1 = parseUri("http://example.com/foo?do=do&bar")
      doAssert foo == foo1
    block: # issue #19782: appends to existing query string
      var foo = parseUri("http://example.com/foo?existing=1") ? {"bar": "qux"}
      doAssert $foo == "http://example.com/foo?existing=1&bar=qux"
    block: # issue #19782: empty params list preserves existing query
      var foo = parseUri("http://example.com/foo?existing=1") ? {:}
      doAssert $foo == "http://example.com/foo?existing=1"
    block: # issue #19782: empty params on uri without query is a no-op
      var foo = parseUri("http://example.com/foo") ? {:}
      doAssert $foo == "http://example.com/foo"

  block: # getDataUri, dataUriBase64
    doAssert getDataUri("", "text/plain") == "data:text/plain;charset=utf-8;base64,"
    doAssert getDataUri(" ", "text/plain") == "data:text/plain;charset=utf-8;base64,IA=="
    doAssert getDataUri("c\xf7>", "text/plain") == "data:text/plain;charset=utf-8;base64,Y/c+"
    doAssert getDataUri("Hello World", "text/plain") == "data:text/plain;charset=utf-8;base64,SGVsbG8gV29ybGQ="
    doAssert getDataUri("leasure.", "text/plain") == "data:text/plain;charset=utf-8;base64,bGVhc3VyZS4="
    doAssert getDataUri("""!@#$%^&*()_+""", "text/plain") == "data:text/plain;charset=utf-8;base64,IUAjJCVeJiooKV8r"
    doAssert(getDataUri("the quick brown dog jumps over the lazy fox", "text/plain") ==
      "data:text/plain;charset=utf-8;base64,dGhlIHF1aWNrIGJyb3duIGRvZyBqdW1wcyBvdmVyIHRoZSBsYXp5IGZveA==")
    doAssert(getDataUri("The present is theirs\n      The future, for which I really worked, is mine.", "text/plain") ==
      "data:text/plain;charset=utf-8;base64,VGhlIHByZXNlbnQgaXMgdGhlaXJzCiAgICAgIFRoZSBmdXR1cmUsIGZvciB3aGljaCBJIHJlYWxseSB3b3JrZWQsIGlzIG1pbmUu")

  block: # decodeQuery
    doAssert toSeq(decodeQuery("a=1&b=0")) == @[("a", "1"), ("b", "0")]
    doAssert toSeq(decodeQuery("a=1;b=0", sep = ';')) == @[("a", "1"), ("b", "0")]
    doAssert toSeq(decodeQuery("a=1&b=2c=6")) == @[("a", "1"), ("b", "2c=6")]
    doAssert toSeq(decodeQuery("a=1;b=2c=6", sep = ';')) == @[("a", "1"), ("b", "2c=6")]
    doAssert toSeq(decodeQuery("a;b", sep = ';')) == @[("a", ""), ("b", "")]
    doAssert toSeq(decodeQuery("a;b=2;c", sep = ';')) == @[("a", ""), ("b", "2"), ("c", "")]
    doAssert toSeq(decodeQuery("a=b&c;d=e", sep = ';')) == @[("a", "b&c"), ("d", "e")]

  block: # bug #17481
    let u1 = parseUri("./")
    let u2 = parseUri("./path")
    let u3 = parseUri("a/path")
    doAssert u1.scheme.len == 0
    doAssert u1.path == "./"
    doAssert u2.scheme.len == 0
    doAssert u2.path == "./path"
    doAssert u3.scheme.len == 0
    doAssert u3.path == "a/path"

  block: # $ keeps parts that are one character long
    doAssert $parseUri("x://h/p") == "x://h/p"
    doAssert $parseUri("http://u@h") == "http://u@h"
    doAssert $parseUri("http://u:p@h") == "http://u:p@h"
    doAssert $parseUri("http://h:8/p") == "http://h:8/p"
    doAssert $parseUri("http://h/") == "http://h/"
    doAssert $parseUri("/p?a") == "/p?a"
    doAssert $parseUri("/p#a") == "/p#a"
    var u = parseUri("http://h")
    u.path = "p"
    doAssert $u == "http://h/p"

  block: # $ brackets an IPv6 hostname that ends in a slash
    var u = initUri(isIpv6 = true)
    u.scheme = "http"
    u.hostname = "::1/"
    doAssert $u == "http://[::1]"

  block: # / with a root path and with paths of one character
    doAssert (parseUri("http://h") / "/").path == "/"
    doAssert (parseUri("http://h/") / "/baz").path == "/baz"
    doAssert (parseUri("http://h/") / "baz").path == "/baz"
    doAssert (parseUri("http://h/a/") / "/").path == "/a/"
    doAssert (parseUri("http://h/a/") / "baz").path == "/a/baz"
    doAssert (parseUri("http://h/a") / "/b").path == "/a/b"
    doAssert (parseUri("http://h/a") / "/").path == "/a/"
    doAssert (parseUri("http://h/a") / "x/y").path == "/a/x/y"

  block: # combine: merging paths, the authority and the query of the reference
    doAssert combine(parseUri("http://example.com"), parseUri("baz")).path == "/baz"
    doAssert combine(parseUri("http://h/foo"), parseUri("bar")).path == "/bar"
    let c = combine(parseUri("http://a/b"), parseUri("//u:p@h:81/x"))
    doAssert c.scheme == "http"
    doAssert c.username == "u"
    doAssert c.password == "p"
    doAssert c.hostname == "h"
    doAssert c.port == "81"
    doAssert c.path == "/x"
    doAssert combine(parseUri("http://h/p?a=1"), parseUri("?b=2")).query == "b=2"
    doAssert combine(parseUri("http://h/p?a=1"), parseUri("")).query == "a=1"

  block: # ? and encodeQuery with parts of one character
    doAssert encodeQuery({"a": "", "b": ""}) == "a&b"
    doAssert $(parseUri("http://h/p") ? {"a": ""}) == "http://h/p?a"
    doAssert (parseUri("http://h/p?a") ? {"b": "c"}).query == "a&b=c"

  block: # removeDotSegments: '..' as the first and as the last segment
    doAssert removeDotSegments("../x") == "x"
    doAssert removeDotSegments("a/../b") == "b"
    doAssert removeDotSegments("a/../") == "/"

  block: # decodeUrl keeps '+' without decodePlus; decodeQuery decodes '%xx' and '+'
    doAssert decodeUrl("a+b", false) == "a+b"
    doAssert toSeq(decodeQuery("a%20b=c%41")) == @[("a b", "cA")]
    doAssert toSeq(decodeQuery("a+b=c+d")) == @[("a b", "c d")]

  block: # parseUri into a Uri that was used before clears every field
    var r = parseUri("http://u:p@h:1/x?q#a")
    parseUri("/y", r)
    doAssert r.path == "/y"
    doAssert r.scheme == "" and r.username == "" and r.password == ""
    doAssert r.hostname == "" and r.port == "" and r.query == "" and r.anchor == ""
    parseUri("http://[::1]/", r)
    doAssert r.isIpv6
    parseUri("/y", r)
    doAssert not r.isIpv6
    doAssert not initUri().isIpv6

  block: # a scheme may contain digits, '+', '-' and '.'
    let s3 = parseUri("s3://bucket/key")
    doAssert s3.scheme == "s3"
    doAssert s3.hostname == "bucket"
    doAssert s3.path == "/key"
    doAssert parseUri("svn+ssh://h/p").scheme == "svn+ssh"
    doAssert parseUri("a-b.c://h").scheme == "a-b.c"

  block: # parseUri: an empty authority, and an authority of one character
    doAssert parseUri("//").path == ""
    let a = parseUri("a://")
    doAssert a.scheme == "a"
    doAssert not a.opaque
    doAssert a.path == ""
    let urn = parseUri("urn:a/b")
    doAssert urn.opaque
    doAssert urn.hostname == ""
    doAssert urn.path == "a/b"
    doAssert parseUri("http://a/b").hostname == "a"

  block: # getDataUri with a mime type and an encoding of one character
    doAssert getDataUri("a", "t") == "data:t;charset=utf-8;base64,YQ=="
    doAssert getDataUri("a", "text/plain", "x") == "data:text/plain;charset=x;base64,YQ=="

  block: # getDataUri preconditions are checked in every build mode
    doAssertRaises(AssertionDefect): discard getDataUri("x", "")
    doAssertRaises(AssertionDefect): discard getDataUri("x", "text/plain", "")

static: main()
main()
