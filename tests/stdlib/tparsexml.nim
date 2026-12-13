discard """
  matrix: "--mm:refc; --mm:orc"
"""

import std/[parsexml, streams, strutils, assertions, xmltree, xmlparser]

block: # '/' in a <! > declaration is part of its data
  var x: XmlParser
  x.open(newStringStream(
    """<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0//EN"><a/>"""), "test")
  var special = ""
  while true:
    x.next()
    case x.kind
    of xmlSpecial: special = x.charData
    of xmlEof: break
    else: discard
  x.close()
  doAssert special == """DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0//EN"""", special

block: # unquoted attribute value crossing the 8 KB buffer refill point
  # The '/' in `c=</d>` is the last refill character in the first buffer, so
  # the error recovery for the unquoted value must refill instead of
  # scanning past it.
  let prefix = "<a>" & repeat('x', 8150) & "<b c=<"
  let input = prefix & "/d>" & repeat('y', 100) & "</a>"
  doAssert input.find('/') < 8192
  var x: XmlParser
  x.open(newStringStream(input), "test")
  var sawError = false
  while true:
    x.next()
    case x.kind
    of xmlError: sawError = true
    of xmlEof: break
    else: discard
  x.close()
  doAssert sawError

block: # whitespace before a '/' in a quoted attribute value
  # '/' is a refill character with its own branch, which must place the
  # pending space before the slash rather than after it.
  var x: XmlParser
  x.open(newStringStream("""<a b="1 / 2" c=" /x" d="x/ y"/>"""), "test")
  var values: seq[string]
  while true:
    x.next()
    case x.kind
    of xmlAttribute: values.add x.attrValue
    of xmlEof: break
    else: discard
  x.close()
  doAssert values == @["1 / 2", " /x", "x/ y"], $values

block: # an attribute value with " / " survives xmltree's `$` and parseXml
  let value = "1 / 2"
  let written = $(<>a(v = value))
  doAssert written == """<a v="1 / 2" />""", written
  doAssert parseXml(written).attr("v") == value

block: # bug #26681; overlong numeric character references must not overflow
  proc charData(xml: string): string =
    var x: XmlParser
    x.open(newStringStream(xml), "test")
    while true:
      x.next()
      case x.kind
      of xmlCharData: result.add x.charData
      of xmlEof: break
      else: discard
    x.close()
  const repl = "�"
  doAssert charData("<a>&#99999999999;</a>") == repl
  doAssert charData("<a>&#99999999999999999999999999;</a>") == repl
  doAssert charData("<a>&#1114112;</a>") == repl
  doAssert charData("<a>&#xFFFFFFFFFFFFFFFFFFFFFFFF;</a>") == repl
  doAssert charData("<a>&#xD800;</a>") == repl
  doAssert charData("<a>&#1114111;</a>") == "\u{10FFFF}"
  doAssert charData("<a>&#x41;&#66;</a>") == "AB"

proc collectEvents(input: string,
                   options: set[XmlParseOption] = {}): seq[string] =
  var x: XmlParser
  x.open(newStringStream(input), "test", options)
  while true:
    x.next()
    case x.kind
    of xmlEof: break
    of xmlCharData, xmlWhitespace, xmlComment, xmlCData, xmlSpecial:
      result.add $x.kind & ":" & x.charData
    of xmlElementStart, xmlElementEnd, xmlElementOpen:
      result.add $x.kind & ":" & x.elementName
    of xmlAttribute:
      result.add "attribute:" & x.attrKey & "=" & x.attrValue
    of xmlEntity:
      result.add "entity:" & x.entityName
    of xmlPI:
      result.add "pi:" & x.piName & "|" & x.piRest
    of xmlElementClose:
      result.add "close"
    of xmlError:
      discard x.errorMsg()
      result.add "error"
  x.close()

block: # closing a parser closes its input stream
  let input = newStringStream("<a/>")
  var x: XmlParser
  x.open(input, "test")
  x.close()
  doAssert input.data.len == 0

block: # comments, CDATA, and whitespace preserve their text
  doAssert collectEvents("<![CDATA[a]]><!--b-->", {reportComments}) ==
    @["xmlCData:a", "xmlComment:b"]

block: # character references and named entities produce their values
  doAssert collectEvents("&#xAF;&#65;&#1114111;&#xDFFF;") ==
    @["xmlCharData:¯", "xmlCharData:A", "xmlCharData:\u{10FFFF}",
      "xmlCharData:�"]
  doAssert collectEvents("&lt;&gt;&amp;&apos;&quot;;x") ==
    @["xmlCharData:<", "xmlCharData:>", "xmlCharData:&", "xmlCharData:'",
      "xmlCharData:\"", "xmlCharData:;x"]
  doAssert collectEvents("&missing;") == @["entity:missing"]

block: # processing instructions expose their target and remaining text
  doAssert collectEvents("<a x=\"1\"/><?p q?>") ==
    @["xmlElementOpen:a", "attribute:x=1", "close", "xmlElementEnd:a",
      "pi:p| q"]

block: # malformed markup reports an error event
  for input in ["<![CDATA[x", "<?a ?", "<?1?>x", "&;", "&", "<!--x", "<", "<a", "</",
      "<a b=\"c\"", "<a x", "<a x=\"", "<!", "<a x=1>"]:
    doAssert "error" in collectEvents(input, {reportComments}), input
  doAssert "error" in collectEvents("<a x=>", {allowUnquotedAttribs})

block: # markup text preserves delimiter characters and line endings
  let cases = [
    ("<![CDATA[a]-/\nb\rc]]>", @["xmlCData:a]-/\nb\nc"]),
    ("<![CDATA[a]x>b]]>", @["xmlCData:a]x>b"]),
    ("<!--a]-/\nb\rc-->", @["xmlComment:a]-/\nb\nc"]),
    ("<!--a-x>b-->", @["xmlComment:a-x>b"]),
    ("<?p a]-/\nb\rc?>", @["pi:p| a]-/\nb\nc"]),
    ("<?a a\rb?>", @["pi:a| a\nb"]),
    ("\r", @["xmlWhitespace:\n"]),
    ("<!--a-->tail", @["xmlComment:a", "xmlCharData:tail"])]
  for (input, expected) in cases:
    let events = collectEvents(input, {reportComments, reportWhitespace})
    doAssert events == expected, $events
  doAssert collectEvents("<!Aa\rb>z") == @[
    "xmlSpecial:Aa\nb", "xmlCharData:z"]
  doAssert collectEvents("<!Aa\nb>z") == @[
    "xmlSpecial:Aa\nb", "xmlCharData:z"]
  doAssert collectEvents("x\ry") == @["xmlCharData:x\ny"]

block: # numeric character references accept hexadecimal case and valid limits
  doAssert collectEvents("&#xaF;&#xAf;&#xE000;&#x10FFFF;") ==
    @["xmlCharData:¯", "xmlCharData:¯", "xmlCharData:\u{E000}",
      "xmlCharData:\u{10FFFF}"]
  doAssert collectEvents("&#x110000;") == @["xmlCharData:�"]
  doAssert collectEvents("&#x10FFFF0;&#11141110;") ==
    @["xmlCharData:�", "xmlCharData:�"]

block: # named entities end at their name and unknown prefixes remain entities
  let cases = [
    ("&lt;!", @["xmlCharData:<", "xmlCharData:!"]),
    ("&gt;x", @["xmlCharData:>", "xmlCharData:x"]),
    ("&amp;x", @["xmlCharData:&", "xmlCharData:x"]),
    ("&apos;x", @["xmlCharData:'", "xmlCharData:x"]),
    ("&quot;x", @["xmlCharData:\"", "xmlCharData:x"]),
    ("&lt;;x&gt;;x&amp;;x&apos;;x&quot;;x",
      @["xmlCharData:<", "xmlCharData:;x", "xmlCharData:>",
        "xmlCharData:;x", "xmlCharData:&", "xmlCharData:;x",
        "xmlCharData:'", "xmlCharData:;x", "xmlCharData:\"",
        "xmlCharData:;x"]),
    ("&bmp; &axp; &xpos; &axos; &apxs; &xuot; &qxot; &quxt;",
      @["entity:bmp", "xmlWhitespace: ", "entity:axp", "xmlWhitespace: ",
        "entity:xpos", "xmlWhitespace: ", "entity:axos", "xmlWhitespace: ",
        "entity:apxs", "xmlWhitespace: ", "entity:xuot", "xmlWhitespace: ",
        "entity:qxot", "xmlWhitespace: ", "entity:quxt"]),
    ("&gx; &ax; &amx; &ampx; &apx; &apox; &qx; &qux; &quox; &quotx;",
      @["entity:gx", "xmlWhitespace: ", "entity:ax", "xmlWhitespace: ",
        "entity:amx", "xmlWhitespace: ", "entity:ampx", "xmlWhitespace: ",
        "entity:apx", "xmlWhitespace: ", "entity:apox", "xmlWhitespace: ",
        "entity:qx", "xmlWhitespace: ", "entity:qux", "xmlWhitespace: ",
        "entity:quox", "xmlWhitespace: ", "entity:quotx"])]
  for (input, expected) in cases:
    let events = collectEvents(input, {reportWhitespace})
    doAssert events == expected, $events

block: # character data continues across entity references and retains delimiters
  doAssert collectEvents("&amp; ") == @[
    "xmlCharData:&", "xmlWhitespace: "]
  doAssert collectEvents("a/b") == @["xmlCharData:a/b"]
  doAssert collectEvents("<a>&amp; </a>") == @[
    "xmlElementStart:a", "xmlCharData:&", "xmlWhitespace: ",
    "xmlElementEnd:a"]

block: # tags preserve names and empty elements produce matching end events
  let cases = [
    ("<Root><Child></Child></Root>", @[
      "xmlElementStart:Root", "xmlElementStart:Child", "xmlElementEnd:Child",
      "xmlElementEnd:Root"]),
    ("<br/>", @["xmlElementStart:br", "xmlElementEnd:br"])]
  for (input, expected) in cases:
    doAssert collectEvents(input) == expected

block: # attributes preserve names and values across supported quoting styles
  let cases = [
    ("""<a first='one' second="two"/>""", @[
      "xmlElementOpen:a", "attribute:first=one", "attribute:second=two",
      "close", "xmlElementEnd:a"]),
    ("<a x=one y=two />", @["xmlElementOpen:a", "attribute:x=one",
      "attribute:y=two", "close", "xmlElementEnd:a"]),
    ("<a value=\"a &lt;b\" spaced=\"a\nb\r\nc\rd\te\" />", @[
      "xmlElementOpen:a", "attribute:value=a <b",
      "attribute:spaced=a b c d e", "close", "xmlElementEnd:a"])]
  for (input, expected) in cases:
    let options = if input.contains("x=one"): {allowUnquotedAttribs} else: {}
    doAssert collectEvents(input, options) == expected, $collectEvents(input, options)

block: # attribute options allow empty and unquoted HTML attributes
  var x: XmlParser
  x.open(newStringStream("<a disabled x=ok />"), "test",
    {allowEmptyAttribs, allowUnquotedAttribs})
  var events: seq[string]
  while true:
    x.next()
    case x.kind
    of xmlAttribute: events.add x.attrKey & "=" & x.attrValue
    of xmlEof: break
    else: discard
  x.close()
  doAssert events == @["disabled=", "x=ok"], $events
  doAssert collectEvents("<a x=/ />", {allowUnquotedAttribs}) == @[
    "xmlElementOpen:a", "attribute:x=/", "close", "xmlElementEnd:a"]
  doAssert collectEvents("<a x>", {allowEmptyAttribs}) == @[
    "xmlElementOpen:a", "attribute:x=", "close"],
    $collectEvents("<a x>", {allowEmptyAttribs})

block: # whitespace options distinguish markup spacing from character data
  doAssert collectEvents("<a>text \n more</a>") == @[
    "xmlElementStart:a", "xmlCharData:text \n more",
    "xmlElementEnd:a"]
  doAssert collectEvents("  <a/>  ", {reportWhitespace}) == @[
    "xmlWhitespace:  ", "xmlElementStart:a", "xmlElementEnd:a",
    "xmlWhitespace:  "]

block: # XML declaration is skipped and special declarations retain their text
  doAssert collectEvents("<?xml version='1.0'?><a/>") == @[
    "xmlElementStart:a", "xmlElementEnd:a"]
  doAssert collectEvents("<!DOCTYPE root [<!ELEMENT root (#PCDATA)>]>") == @[
    "xmlSpecial:DOCTYPE root [<!ELEMENT root (#PCDATA)>]"]
  doAssert collectEvents("<!XCDATA[x]>y") == @[
    "xmlSpecial:XCDATA[x]", "xmlCharData:y"]

block: # raw parser accessors identify the current event data
  var x: XmlParser
  x.open(newStringStream("<a key='value'>text</a>"), "test")
  while true:
    x.next()
    case x.kind
    of xmlAttribute:
      doAssert x.rawData == "key"
      doAssert x.rawData2 == "value"
    of xmlEof:
      break
    else:
      discard
  x.close()
