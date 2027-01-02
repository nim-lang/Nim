discard """
  matrix: "--mm:refc; --mm:orc"
  targets: "c js"
"""

import parsecfg, streams, sequtils, tables
import std/assertions

when not defined(js):
  from stdtest/specialpaths import buildDir
  import os
  # bug #6046
  block:
    var config = newConfig()
    config.setSectionKey("foo", "bar", "-1")
    config.setSectionKey("foo", "foo", "abc")

    const file = buildDir / "tparsecfg.ini"
    config.writeConfig(file)

    # file now contains
    # [foo]
    # bar=-1
    # foo=abc

    var config2 = loadConfig(file)
    let bar = config2.getSectionValue("foo", "bar")
    let foo = config2.getSectionValue("foo", "foo")
    doAssert(bar == "-1")
    doAssert(foo == "abc")

## Creating a configuration file.
var dict1 = newConfig()
dict1.setSectionKey("", "charset", "utf-8")
dict1.setSectionKey("Package", "name", "hello")
dict1.setSectionKey("Package", "--threads", "on")
dict1.setSectionKey("Author", "name", "lihf8515")
dict1.setSectionKey("Author", "qq", "10214028")
dict1.setSectionKey("Author", "email", "lihaifeng@wxm.com")
var ss = newStringStream()
dict1.writeConfig(ss)

## Reading a configuration file.
let dict2 = loadConfig(newStringStream(ss.data))
doAssert dict2.getSectionValue("", "charset") == "utf-8"
doAssert dict2.getSectionValue("Package", "--threads") == "on"
doAssert dict2.getSectionValue("Package", "name") == "hello"
doAssert dict2.getSectionValue("Author", "name") == "lihf8515"
doAssert dict2.getSectionValue("Author", "qq") == "10214028"
doAssert dict2.getSectionValue("Author", "email") == "lihaifeng@wxm.com"
doAssert toSeq(dict2.sections) == @["", "Package", "Author"]

## Modifying a configuration file.
var dict3 = loadConfig(newStringStream(ss.data))
dict3.setSectionKey("Author", "name", "lhf")
doAssert $dict3 == """charset=utf-8
[Package]
name=hello
--threads:on
[Author]
name=lhf
qq=10214028
email="lihaifeng@wxm.com"
"""

## Deleting a section key in a configuration file.
var dict4 = loadConfig(newStringStream(ss.data))
dict4.delSectionKey("Author", "email")
doAssert $dict4 == """charset=utf-8
[Package]
name=hello
--threads:on
[Author]
name=lihf8515
qq=10214028
"""

block:
  var dict = loadConfig(newStringStream("""[Simple Values]
  key=value
  spaces in keys=allowed
  spaces in values=allowed as well
  spaces around the delimiter = obviously
  you can also use : to delimit keys from values
  [All Values Are Strings]
  values like this: 19990429
  or this: 3.14159265359
  are they treated as numbers : no
  integers floats and booleans are held as: strings
  can use the API to get converted values directly: true
  [No Values]
  key_without_value
  # empty string value is not allowed =
  [ Seletion A   ]
  space around section name will be ignored
  [You can use comments]
  # like this
  ; or this
  # By default only in an empty line.
  # Inline comments can be harmful because they prevent users
  # from using the delimiting characters as parts of values.
  # That being said, this can be customized.
      [Sections Can Be Indented]
          can_values_be_as_well = True
          does_that_mean_anything_special = False
          purpose = formatting for readability
          # Did I mention we can indent comments, too?
  """)
  )

  let section1 = "Simple Values"
  doAssert dict.getSectionValue(section1, "key") == "value"
  doAssert dict.getSectionValue(section1, "spaces in keys") == "allowed"
  doAssert dict.getSectionValue(section1, "spaces in values") == "allowed as well"
  doAssert dict.getSectionValue(section1, "spaces around the delimiter") == "obviously"
  doAssert dict.getSectionValue(section1, "you can also use") == "to delimit keys from values"

  let section2 = "All Values Are Strings"
  doAssert dict.getSectionValue(section2, "values like this") == "19990429"
  doAssert dict.getSectionValue(section2, "or this") == "3.14159265359"
  doAssert dict.getSectionValue(section2, "are they treated as numbers") == "no"
  doAssert dict.getSectionValue(section2, "integers floats and booleans are held as") == "strings"
  doAssert dict.getSectionValue(section2, "can use the API to get converted values directly") == "true"

  let section3 = "Seletion A"
  doAssert dict.getSectionValue(section3, 
    "space around section name will be ignored", "not an empty value") == ""

  let section4 = "Sections Can Be Indented"
  doAssert dict.getSectionValue(section4, "can_values_be_as_well") == "True"
  doAssert dict.getSectionValue(section4, "does_that_mean_anything_special") == "False"
  doAssert dict.getSectionValue(section4, "purpose") == "formatting for readability"

block: # bug #25674
  var dict = newConfig()
  dict.setSectionKey("", "key", "value\c")
  var s = newStringStream()
  dict.writeConfig(s)

proc events(s: string): seq[string] =
  ## Collects at most 16 events, so that a parser that stops advancing fails the
  ## comparison instead of hanging the test.
  var p: CfgParser
  p.open(newStringStream(s), "test.cfg")
  for _ in 0 ..< 16:
    let e = p.next()
    case e.kind
    of cfgEof: break
    of cfgSectionStart: result.add "S:" & e.section
    of cfgKeyValuePair: result.add "K:" & e.key & "=" & e.value
    of cfgOption: result.add "O:" & e.key & "=" & e.value
    of cfgError: result.add "E"
  p.close()

block: # open() applies lineOffset, close() closes the input stream
  var p: CfgParser
  p.open(newStringStream("a=1"), "test.cfg")
  doAssert p.getLine == 1
  p.close()

  var q: CfgParser
  let input = newStringStream("a=1")
  q.open(input, "test.cfg", 5)
  doAssert q.getLine == 6
  doAssert input.data == "a=1"
  q.close()
  doAssert input.data == ""

block: # single-character escapes in a quoted string
  for (escape, expected) in [
      ("\\n", "\n"), ("\\r", "\r"), ("\\c", "\r"), ("\\l", "\L"),
      ("\\f", "\f"), ("\\e", "\e"), ("\\a", "\a"), ("\\b", "\b"),
      ("\\v", "\v"), ("\\t", "\t"), ("\\\"", "\""), ("\\\\", "\\")]:
    doAssert events("k=\"a" & escape & "b\"") == @["K:k=a" & expected & "b"], escape

block: # hexadecimal and decimal escapes in a quoted string
  for (escape, expected) in [("\\x41", "A"), ("\\x414", "A4"), ("\\x7", "\7"),
      ("\\65", "A"), ("\\65B", "AB"), ("\\0065", "A"), ("\\255", "\255")]:
    doAssert events("k=\"" & escape & "\"") == @["K:k=" & expected], escape
  doAssert events("k=\"\\256\"")[0] == "E"

block: # an empty or one-character string is not a long string
  doAssert events("k=\"\"") == @["K:k="]
  doAssert events("k=\"a\"") == @["K:k=a"]
  doAssert events("k=\"\"\nj=\"x\"") == @["K:k=", "K:j=x"]
  doAssert events("k=\"a\"\nj=2") == @["K:k=a", "K:j=2"]

block: # triple-quoted long strings
  doAssert events("k=\"\"\"abc\"\"\"") == @["K:k=abc"]
  doAssert events("k=\"\"\"\nabc\"\"\"") == @["K:k=abc"], "leading newline is skipped"
  doAssert events("k=\"\"\"a\"b\"\"c\"\"\"") == @["K:k=a\"b\"\"c"]
  doAssert events("k=\"\"\"a\nb\"\"\"") == @["K:k=a\nb"]
  doAssert events("k=\"\"\"a\r\nb\"\"\"") == @["K:k=a\nb"]
  doAssert events("k=\"\"\"v\"\"\"\nj=2") == @["K:k=v", "K:j=2"]
  doAssert events("k=\"\"\"v\"\"\"") == @["K:k=v"]
  var p: CfgParser
  p.open(newStringStream("k=\"\"\"v\"\"\"\nj=2"), "test.cfg")
  doAssert p.next().kind == cfgKeyValuePair
  doAssert p.getLine == 2, "the newline after the closing quotes is counted"
  p.close()

block: # raw strings do not process escapes, symbols may start with r
  doAssert events("k=r\"a\\nb\"") == @["K:k=a\\nb"]
  doAssert events("k=R\"a\\\\b\"") == @["K:k=a\\\\b"]
  doAssert events("rabc=1") == @["K:rabc=1"]
  doAssert events("k=rabc") == @["K:k=rabc"]
  doAssert events("r=1") == @["K:r=1"]

block: # command-line options and stray tokens
  doAssert events("--opt:val") == @["O:opt=val"]
  doAssert events("--opt=val") == @["O:opt=val"]
  # After an invalid token the parser moves on, so the loop in the module
  # documentation reaches cfgEof.
  let stray = events("=x")
  doAssert stray.len < 16 and "E" in stray
  let bracket = events("a=1\n]\nb=2")
  doAssert bracket.len < 16 and "E" in bracket and bracket[^1] == "K:b=2"

block: # writeConfig escapes values
  var dict = newConfig()
  for (value, written) in [("a:b\\c", "k=\"a:b\\\\c\""), ("a\r\nb", "k=\"a\\c\\lb\""),
      ("a\r\n", "k=\"a\\c\\l\""), ("a\nb", "k=\"a\\nb\""),
      ("say \"hi\" now", "k=\"\"\"say \"hi\" now\"\"\"")]:
    dict.setSectionKey("", "k", value)
    doAssert $dict == written & "\n", value
    doAssert loadConfig(newStringStream($dict)).getSectionValue("", "k") == value, value

block: # writeConfig quotes sections and command keys that are not symbols
  var dict = newConfig()
  dict.setSectionKey("a:b", "k", "v")
  doAssert $dict == "[\"a:b\"]\nk=v\n"
  for (key, written) in [("k", "k=v"), ("-", "-=v"), ("ab", "ab=v"), ("a-b", "a-b=v"), ("-x", "-x=v"),
      ("--opt", "--opt:v"), ("--a:b", "--\"a:b\":v"), ("--a!", "--\"a!\":v"),
      ("--!", "--\"!\":v")]:
    var d = newConfig()
    d.setSectionKey("", key, "v")
    doAssert $d == written & "\n", key
    doAssert loadConfig(newStringStream($d)).getSectionValue("", key) == "v", key

block: # bug #18032: names of keys, command keys and sections survive a round trip
  for name in ["key(with parens)", "some.key", "some\\other\\key", "a\\n(b)", "a:b", "a=b",
      "#a", ";a", "[a]", "say \"hi\"", "\"", "\"\"", "a\nb", "a\rb", "a\r\nb", "a\tb",
      " a", "a ", " ", "-a", "--a"]:
    var dict = newConfig()
    dict.setSectionKey("", name, "v")
    dict.setSectionKey("", "--" & name, "v")
    dict.setSectionKey(name, "k", "v")
    doAssert loadConfig(newStringStream($dict)) == dict, name

  var dict = newConfig()
  dict.setSectionKey("", "", "v")
  dict.setSectionKey("", "--", "v")
  doAssert loadConfig(newStringStream($dict)) == dict

  dict = newConfig()
  dict.setSectionKey("example", "some\\other\\key", "bar")
  dict.setSectionKey("example", "key(with parens)", "")
  doAssert $dict == "[example]\nsome\\other\\key=bar\n\"key(with parens)\"\n"

block: # deleting sections and keys
  var dict = newConfig()
  dict.setSectionKey("one", "a", "1")
  dict.setSectionKey("two", "a", "1")
  dict.setSectionKey("two", "b", "2")
  dict.delSection("one")
  doAssert toSeq(dict.sections) == @["two"]
  dict.delSectionKey("two", "a")
  doAssert dict.getSectionValue("two", "a", "absent") == "absent"
  doAssert dict.getSectionValue("two", "b") == "2"
  dict.delSectionKey("two", "b")
  doAssert dict.getSectionValue("two", "b", "absent") == "absent"
