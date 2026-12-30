discard """
  matrix: "--mm:refc; --mm:orc"
"""

import std/unicode
import std/assertions

proc asRune(s: static[string]): Rune =
  ## Compile-time conversion proc for converting string literals to a Rune
  ## value. Returns the first Rune of the specified string.
  ##
  ## Shortcuts code like ``"å".runeAt(0)`` to ``"å".asRune`` and returns a
  ## compile-time constant.
  if s.len == 0: Rune(0)
  else: s.runeAt(0)

let
  someString = "öÑ"
  someRunes = toRunes(someString)
  compared = (someString == $someRunes)
doAssert compared == true

proc testReplacements(word: string): string =
  case word
  of "two":
    return "2"
  of "foo":
    return "BAR"
  of "βeta":
    return "beta"
  of "alpha":
    return "αlpha"
  else:
    return "12345"

doAssert translate("two not alpha foo βeta", testReplacements) == "2 12345 αlpha BAR beta"
doAssert translate("  two not foo βeta  ", testReplacements) == "  2 12345 BAR beta  "

doAssert title("foo bar") == "Foo Bar"
doAssert title("αlpha βeta γamma") == "Αlpha Βeta Γamma"
doAssert title("") == ""

doAssert capitalize("βeta") == "Βeta"
doAssert capitalize("foo") == "Foo"
doAssert capitalize("") == ""

doAssert swapCase("FooBar") == "fOObAR"
doAssert swapCase(" ") == " "
doAssert swapCase("Αlpha Βeta Γamma") == "αLPHA βETA γAMMA"
doAssert swapCase("a✓B") == "A✓b"
doAssert swapCase("Јамогујестистаклоитоминештети") == "јАМОГУЈЕСТИСТАКЛОИТОМИНЕШТЕТИ"
doAssert swapCase("ὕαλονϕαγεῖνδύναμαιτοῦτοοὔμεβλάπτει") == "ὝΑΛΟΝΦΑΓΕῖΝΔΎΝΑΜΑΙΤΟῦΤΟΟὔΜΕΒΛΆΠΤΕΙ"
doAssert swapCase("Կրնամապակիուտեևինծիանհանգիստչըներ") == "կՐՆԱՄԱՊԱԿԻՈՒՏԵևԻՆԾԻԱՆՀԱՆԳԻՍՏՉԸՆԵՐ"
doAssert swapCase("") == ""

doAssert isAlpha("r")
doAssert isAlpha("α")
doAssert isAlpha("ϙ")
doAssert isAlpha("ஶ")
doAssert isAlpha("网")
doAssert(not isAlpha("$"))
doAssert(not isAlpha(""))

doAssert isAlpha("Βeta")
doAssert isAlpha("Args")
doAssert isAlpha("𐌼𐌰𐌲𐌲𐌻𐌴𐍃𐍄𐌰𐌽")
doAssert isAlpha("ὕαλονϕαγεῖνδύναμαιτοῦτοοὔμεβλάπτει")
doAssert isAlpha("Јамогујестистаклоитоминештети")
doAssert isAlpha("Կրնամապակիուտեևինծիանհանգիստչըներ")
doAssert isAlpha("编程语言")
doAssert(not isAlpha("$Foo✓"))
doAssert(not isAlpha("⠙⠕⠑⠎⠝⠞"))

doAssert isSpace("\t")
doAssert isSpace("\l")
doAssert(not isSpace("Β"))
doAssert(not isSpace("Βeta"))

doAssert isSpace("\t\l \v\r\f")
doAssert isSpace("       ")
doAssert(not isSpace(""))
doAssert(not isSpace("ΑΓc   \td"))

doAssert(not isLower(' '.Rune))

doAssert(not isUpper(' '.Rune))

doAssert toUpper("Γ") == "Γ"
doAssert toUpper("b") == "B"
doAssert toUpper("α") == "Α"
doAssert toUpper("✓") == "✓"
doAssert toUpper("ϙ") == "Ϙ"
doAssert toUpper("") == ""

doAssert toUpper("ΑΒΓ") == "ΑΒΓ"
doAssert toUpper("AAccβ") == "AACCΒ"
doAssert toUpper("A✓$β") == "A✓$Β"

doAssert toLower("a") == "a"
doAssert toLower("γ") == "γ"
doAssert toLower("Γ") == "γ"
doAssert toLower("4") == "4"
doAssert toLower("Ϙ") == "ϙ"
doAssert toLower("") == ""

doAssert toLower("abcdγ") == "abcdγ"
doAssert toLower("abCDΓ") == "abcdγ"
doAssert toLower("33aaΓ") == "33aaγ"

doAssert reversed("Reverse this!") == "!siht esreveR"
doAssert reversed("先秦兩漢") == "漢兩秦先"
doAssert reversed("as⃝df̅") == "f̅ds⃝a"
doAssert reversed("a⃞b⃞c⃞") == "c⃞b⃞a⃞"
doAssert reversed("ὕαλονϕαγεῖνδύναμαιτοῦτοοὔμεβλάπτει") == "ιετπάλβεμὔοοτῦοτιαμανύδνῖεγαϕνολαὕ"
doAssert reversed("Јамогујестистаклоитоминештети") == "итетшенимотиолкатситсејугомаЈ"
doAssert reversed("Կրնամապակիուտեևինծիանհանգիստչըներ") == "րենըչտսիգնահնաիծնիևետւոիկապամանրԿ"
doAssert len(toRunes("as⃝df̅")) == runeLen("as⃝df̅")
const test = "as⃝"
doAssert lastRune(test, test.len-1)[1] == 3
doAssert graphemeLen("è", 0) == 2

# test for rune positioning and runeSubStr()
let s = "Hänsel  ««: 10,00€"

var t = ""
for c in s.utf8:
  t.add c

doAssert(s == t)

doAssert(runeReverseOffset(s, 1) == (20, 18))
doAssert(runeReverseOffset(s, 19) == (-1, 18))

doAssert(runeStrAtPos(s, 0) == "H")
doAssert(runeSubStr(s, 0, 1) == "H")
doAssert(runeStrAtPos(s, 10) == ":")
doAssert(runeSubStr(s, 10, 1) == ":")
doAssert(runeStrAtPos(s, 9) == "«")
doAssert(runeSubStr(s, 9, 1) == "«")
doAssert(runeStrAtPos(s, 17) == "€")
doAssert(runeSubStr(s, 17, 1) == "€")
# echo runeStrAtPos(s, 18) # index error

doAssert(runeSubStr(s, 0) == "Hänsel  ««: 10,00€")
doAssert(runeSubStr(s, -18) == "Hänsel  ««: 10,00€")
doAssert(runeSubStr(s, 10) == ": 10,00€")
doAssert(runeSubStr(s, 18) == "")
doAssert(runeSubStr(s, 0, 10) == "Hänsel  ««")

doAssert(runeSubStr(s, 12) == "10,00€")
doAssert(runeSubStr(s, -6) == "10,00€")

doAssert(runeSubStr(s, 12, 5) == "10,00")
doAssert(runeSubStr(s, 12, -1) == "10,00")
doAssert(runeSubStr(s, -6, 5) == "10,00")
doAssert(runeSubStr(s, -6, -1) == "10,00")

doAssert(runeSubStr(s, 0, 100) == "Hänsel  ««: 10,00€")
doAssert(runeSubStr(s, -100, 100) == "Hänsel  ««: 10,00€")
doAssert(runeSubStr(s, 0, -100) == "")
doAssert(runeSubStr(s, 100, -100) == "")

block: # runeSubStr: a negative `pos` with a `len` that reaches the end of the string
  doAssert runeSubStr("Hänsel", -2, 2) == "el"
  doAssert runeSubStr("Hänsel", -2, 3) == "el"
  doAssert runeSubStr(s, -6, 6) == "10,00€"

block: # runeSubStr: every combination of `pos` and `len`
  proc expected(s: string, pos, len: int): string =
    let runes = s.toRunes
    let first = if pos < 0: max(runes.len + pos, 0) else: min(pos, runes.len)
    let last = if len < 0: runes.len + len else: min(first + len, runes.len)
    for i in first ..< last:
      result.add runes[i]

  for text in ["", "a", "é", "añyóng", "日本語", "a€𝒳é"]:
    for pos in -8 .. 8:
      doAssert runeSubStr(text, pos) == expected(text, pos, text.len)
      for len in -8 .. 8:
        doAssert runeSubStr(text, pos, len) == expected(text, pos, len)

block: # runeOffset: too few runes
  doAssert runeOffset("", 0) == 0
  doAssert runeOffset("", 1) == -1
  doAssert runeOffset("añ", 2) == -1
  doAssert runeOffset("añ", 3) == -1
  doAssert runeOffset("añ", 1, 3) == -1

block splitTests:
  let s = " this is an example  "
  let s2 = ":this;is;an:example;;"
  let s3 = ":this×is×an:example××"
  doAssert s.split() == @["", "this", "is", "an", "example", "", ""]
  doAssert s2.split(seps = [':'.Rune, ';'.Rune]) == @["", "this", "is", "an",
      "example", "", ""]
  doAssert s3.split(seps = [':'.Rune, "×".asRune]) == @["", "this", "is",
      "an", "example", "", ""]
  doAssert s.split(maxsplit = 4) == @["", "this", "is", "an", "example  "]
  doAssert s.split(' '.Rune, maxsplit = 1) == @["", "this is an example  "]
  doAssert s3.split("×".runeAt(0)) == @[":this", "is", "an:example", "", ""]

block stripTests:
  doAssert(strip("") == "")
  doAssert(strip(" ") == "")
  doAssert(strip("y") == "y")
  doAssert(strip("  foofoofoo  ") == "foofoofoo")
  doAssert(strip("sfoofoofoos", runes = ['s'.Rune]) == "foofoofoo")

  block:
    let stripTestRunes = ['b'.Rune, 'a'.Rune, 'r'.Rune]
    doAssert(strip("barfoofoofoobar", runes = stripTestRunes) == "foofoofoo")
  doAssert(strip("sfoofoofoos", leading = false, runes = ['s'.Rune]) == "sfoofoofoo")
  doAssert(strip("sfoofoofoos", trailing = false, runes = ['s'.Rune]) == "foofoofoos")

  # bug #26761: with leading = false an all-strippable string must still
  # become empty; the trailing scan exhausted without a stop index
  doAssert(strip("  ", leading = false) == "")
  doAssert(strip("", leading = false) == "")
  doAssert(strip("a  ", leading = false) == "a")
  doAssert(strip("  a", leading = false) == "  a")
  doAssert(strip("  a  ", leading = false) == "  a")
  doAssert(strip("\u00A0\u00A0", leading = false) == "")
  doAssert(strip("\u3000x\u3000", leading = false) == "\u3000x")
  doAssert(strip("ss", leading = false, runes = ['s'.Rune]) == "")

  block:
    let stripTestRunes = ["«".asRune, "»".asRune]
    doAssert(strip("«TEXT»", runes = stripTestRunes) == "TEXT")
  doAssert(strip("copyright©", leading = false, runes = ["©".asRune]) == "copyright")
  doAssert(strip("¿Question?", trailing = false, runes = ["¿".asRune]) == "Question?")
  doAssert(strip("×text×", leading = false, runes = ["×".asRune]) == "×text")
  doAssert(strip("×text×", trailing = false, runes = ["×".asRune]) == "text×")

  doAssert(strip("\u2000") == "")
  doAssert(strip("a\u2000") == "a")

  # bug #26415: malformed UTF-8 at the end must not read out of bounds
  doAssert(strip("a\xE2") == "a\xE2")
  doAssert(strip("\xF0") == "\xF0")
  doAssert(strip("\xE2\x82") == "\xE2\x82")
  doAssert(strip("a\xE2\x82 ") == "a\xE2\x82")
  doAssert(strip("\x80") == "\x80")
  doAssert(strip(" \x80\x80 ") == "\x80\x80")
  doAssert(strip("x\xF0\x9F\x98\x80") == "x\xF0\x9F\x98\x80")
  doAssert(strip("\xF0\x9F\x98\x80 ") == "\xF0\x9F\x98\x80")
  doAssert(strip("\u00e9\xA9", leading = false, runes = ["\u00e9".asRune]) == "\u00e9\xA9")

  # bug #19846
  block:
    # check against unicode whose utf8 byteLen > 2
    doAssert(strip("‟„”“‛‚’‘‗•STR•‗‘’‚‛“”„‟", runes = "•‗‘’‚‛“”„‟".toRunes) == "STR")
    let chi = "abc\u8377\u9020"
    doAssert(strip(chi, leading = false, runes = ["\u9020".asRune]) == "abc\u8377")
    doAssert(strip(chi) == chi)  # the last byte of s is \x0a, which is in unicodeSpace

    let
      grinning_face = "\u{1f600}"
      thinking_face = "\u{1f914}"
    doAssert(strip(grinning_face & thinking_face & thinking_face,
                   runes = thinking_face.toRunes) == grinning_face)

block repeatTests:
  doAssert repeat('c'.Rune, 5) == "ccccc"
  doAssert repeat("×".asRune, 5) == "×××××"

block alignTests:
  doAssert align("abc", 4) == " abc"
  doAssert align("a", 0) == "a"
  doAssert align("1232", 6) == "  1232"
  doAssert align("1232", 6, '#'.Rune) == "##1232"
  doAssert align("1232", 6, "×".asRune) == "××1232"
  doAssert alignLeft("abc", 4) == "abc "
  doAssert alignLeft("a", 0) == "a"
  doAssert alignLeft("1232", 6) == "1232  "
  doAssert alignLeft("1232", 6, '#'.Rune) == "1232##"
  doAssert alignLeft("1232", 6, "×".asRune) == "1232××"

block differentSizes:
  # upper and lower variants have different number of bytes
  doAssert toLower("AẞC") == "aßc"
  doAssert toLower("ȺẞCD") == "ⱥßcd"
  doAssert toUpper("ⱥbc") == "ȺBC"
  doAssert toUpper("rsⱦuv") == "RSȾUV"
  doAssert swapCase("ⱥbCd") == "ȺBcD"
  doAssert swapCase("XyꟆaB") == "xYᶎAb"
  doAssert swapCase("aᵹcᲈd") == "AꝽCꙊD"

block: # bug #17768
  let s1 = "abcdef"
  let s2 = "abcdéf"

  doAssert s1.runeSubStr(0, -1) == "abcde"
  doAssert s2.runeSubStr(0, -1) == "abcdé"

block: # split does not read past a truncated sequence at the end
  doAssert split("a\xE2") == @["a\xE2"]
  doAssert split("a b\xF0\x9F") == @["a", "b\xF0\x9F"]
  doAssert split("a;\xE2", ";".runeAt(0)) == @["a", "\xE2"]

block: # bug #23619
  doAssert splitWhitespace("  foo \t bar  baz  ") == @["foo", "bar", "baz"]
  doAssert splitWhitespace("añyóng\u3000\u2003hÃllo") == @["añyóng", "hÃllo"]
  doAssert splitWhitespace("") == newSeq[string]()
  doAssert splitWhitespace(" \t\u3000") == newSeq[string]()
  doAssert splitWhitespace("one") == @["one"]
  # a truncated sequence at the end is kept, not read past
  doAssert splitWhitespace("a \xE2") == @["a", "\xE2"]

block: # bug #26591
  # a lone continuation byte is a rune of its own, like `runeAt` yields
  doAssert lastRune("\x82", 0) == ("\x82".runeAt(0), 1)
  doAssert lastRune("\x82\xA3", 1) == ("\x82\xA3".runeAt(1), 1)
  doAssert lastRune("\xA3\x82\x8F", 2) == ("\xA3\x82\x8F".runeAt(2), 1)
  # a truncated sequence at the end is kept, not read past
  doAssert runeStrAtPos("a\xE2", 1) == "\xE2"
  doAssert runeStrAtPos("\xE2", 0) == "\xE2"
  doAssert runeStrAtPos("a\xF0\x9F", 1) == "\xF0\x9F"
  # valid input is unaffected
  doAssert lastRune("añyóng", 7) == ("g".runeAt(0), 1)
  doAssert runeStrAtPos("Hänsel  ««: 10,00€", 17) == "€"

block: # bug #19333 - validateUtf8 follows RFC 3629
  # valid inputs are unaffected
  doAssert validateUtf8("") == -1
  doAssert validateUtf8("abc") == -1
  doAssert validateUtf8("\x7f") == -1
  doAssert validateUtf8("\xc2\x80") == -1 # U+0080
  doAssert validateUtf8("\xdf\xbf") == -1 # U+07FF
  doAssert validateUtf8("\xe0\xa0\x80") == -1 # U+0800
  doAssert validateUtf8("\xef\xbf\xbf") == -1 # U+FFFF
  doAssert validateUtf8("\xf0\x90\x80\x80") == -1 # U+10000
  doAssert validateUtf8("\xf4\x8f\xbf\xbf") == -1 # U+10FFFF
  doAssert validateUtf8("añyóng") == -1
  # code points above U+10FFFF are rejected
  doAssert validateUtf8("\xf4\x90\x80\x80") == 0 # U+110000
  doAssert validateUtf8("\xf7\xbf\xbf\xbf") == 0 # U+1FFFFF
  doAssert validateUtf8("\xf5\x80\x80\x80") == 0 # lead F5-F7 encodes nothing
  # overlong encodings are rejected
  doAssert validateUtf8("\xc0\xaf") == 0 # overlong '/'
  doAssert validateUtf8("\xc1\xbf") == 0
  doAssert validateUtf8("\xe0\x80\xaf") == 0 # overlong '/'
  doAssert validateUtf8("\xe0\x9f\xbf") == 0 # would-be U+07FF in 3 bytes
  doAssert validateUtf8("\xf0\x8f\xbf\xbf") == 0 # would-be U+FFFF in 4 bytes
  # surrogate code points are rejected
  doAssert validateUtf8("\xed\xa0\x80") == 0 # U+D800
  doAssert validateUtf8("\xed\xbf\xbf") == 0 # U+DFFF
  # malformed structure: the position of the offending sequence is returned
  doAssert validateUtf8("\x80") == 0 # stray continuation byte
  doAssert validateUtf8("a\x80") == 1
  doAssert validateUtf8("\xc2") == 0 # truncated 2-byte sequence
  doAssert validateUtf8("\xc2\xff") == 0 # invalid continuation byte
  doAssert validateUtf8("\xe0\xa0") == 0 # truncated 3-byte sequence
  doAssert validateUtf8("\xf0\x90\x80") == 0 # truncated 4-byte sequence
