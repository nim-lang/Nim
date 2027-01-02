# v2.x.x - yyyy-mm-dd


## Changes affecting backward compatibility

- `system.min` and `system.max` for floats now follow IEEE 754-2019
  `minimum`/`maximum`: a NaN operand propagates (the result is NaN; previously
  the other operand won) and the zero tie is signed (`min(0.0, -0.0)` is
  `-0.0`, `max(0.0, -0.0)` is `+0.0`, both regardless of argument order;
  previously the first operand was returned). Use `-d:nimLegacyMinNum` to
  restore the old behaviour for one release cycle.
- `system.deepCopy` now invokes an object type's overridden `=copy` hook when
  copying the object instead of bypassing it with the generic field-wise copy.
  This matches ordinary assignment and prevents hooked resource-owning objects
  from aliasing their resources. Types without an overridden `=copy` use the
  generic deep copy as before.

- With the C and C++ backends, a conversion from a float type to a signed
  integer type is now range checked under `--rangeChecks:on`: a value whose
  truncation does not fit the target type, NaN and the infinities raise a
  `RangeDefect` instead of producing an undefined result. Previously
  `int8(300.0)` silently wrapped to 44 and `int(1e19)` depended on the CPU.
  Unsigned conversions remain unchecked.

- Solaris and illumos are now separate targets (`--os:solaris` and
  `--os:illumos`). Both define `sunos`, `posix`, and `unix`; illumos no longer
  defines `solaris`. Use `defined(sunos)` for code shared by both systems.
  Native illumos compilers report `hostOS == "illumos"`, and NimScript exposes
  `OsPlatform.illumos`. niminst distinguishes SunOS systems using `uname -o`,
  falling back to Solaris when that query is unavailable or unrecognized.
  `koch boot` handles the transition from bootstrap compilers that identify
  illumos as Solaris; source distributions must regenerate their csources
  with the updated compiler and niminst.

- `--compileOnly` no longer implies the host's C compiler settings and no
  longer omits the `/* Compiled for ... */` header comment: cross compilation
  settings (`cpu.os.cc.*`) are honored, which also fixes cross compilation with
  `--spawnCodegen`. The old behavior, needed by niminst to generate C code that
  can be shared among targets, is available via the new `--mergeableCcode`
  switch.

- `-d:nimPreviewFloatRoundtrip` becomes the default. `system.addFloat` and `system.$` now can produce string representations of
floating point numbers that are minimal in size and possess round-trip and correct
rounding guarantees (via the
[Dragonbox](https://raw.githubusercontent.com/jk-jeon/dragonbox/master/other_files/Dragonbox.pdf) algorithm). Use `-d:nimLegacySprintf` to emulate old behaviors.

- The `default` parameter of `tables.getOrDefault` has been renamed to `def` to
  avoid conflicts with `system.default`, so named argument usage for this
  parameter like `getOrDefault(..., default = ...)` will have to be changed.

- With `-d:nimPreviewCheckedClose`, the `close` function in the `std/syncio` module now raises an IO exception in case of an error.

- With `-d:nimPreviewCheckedFlush`, the `flushFile` function in the `std/syncio`
  module raises an IO exception when the buffered data cannot be written.

- On the JS backend, `json.parseJson` raises `JsonParsingError` for input that is
  not JSON, as on the other backends. It used to let the `SyntaxError` of
  `JSON.parse` escape, which `except JsSyntaxError` caught.

- Unknown warnings and hints now gives warnings `warnUnknownNotes` instead of
errors.

- With `-d:nimPreviewAsmSemSymbol`, backticked symbols are type checked in the `asm/emit` statements.

- `std/selectors`, which `std/asyncdispatch` imports on POSIX systems, is a
  compile-time error with `--mm:refc --threads:on -d:threadsafe`. `asyncdispatch`
  crashed at run time with these options.

- The bare `except:` now panics on `Defect`. Use `except Exception:` or `except Defect:` to catch `Defect`. `--legacy:noPanicOnExcept` is provided for a transition period.

- With `-d:nimPreviewCStringComparisons`, comparsions (`<`, `>`, `<=`, `>=`) between cstrings switch from reference semantics to value semantics like `==` and `!=`.

- `std/parsesql` has been moved to a nimble package, use `nimble` or `atlas` to install it.

- With `-d:nimPreviewDuplicateModuleError`, importing two modules that share the same name becomes a compile-time error. This includes importing the same module more than once. Use `import foo as foo1` (or other aliases) to avoid collisions.

- Adds the switch `--mangle:nim|cpp`, which selects `nim` or `cpp` style name mangling when used with `debuginfo` on, defaults to `cpp`.

- The second parameter of `succ`, `pred`, `inc`, and `dec` in `system` now accepts `SomeInteger` (previously `Ordinal`).

- Bitshift operators (`shl`, `shr`, `ashr`) now apply bitmasking to the right operand in the C/C++/VM/JS backends.

- Adds a new warning `--warning:ImplicitRangeConversion` that detects downsizing implicit conversions to range types (e.g., `int -> range[0..255]` or `range[1..256] -> range[0..255]`) that could cause runtime panics. Safe conversions like `range[0..255] -> range[0..65535]` and explicit casts do not trigger warnings. `int` to `Natural` and `Positive` conversions do not trigger warnings, which can be enabled with `--warning:systemRangeConversion`.

- Procedure compatibility also checks the backend representation of the
parameter and result types, not just their source-level shape. Use
`--legacy:procParamTypeBackendAliases` to restore the older behavior.

- In `std/atomics` the memory order is a constant expression now: `MemoryOrder`
  is `static[MemoryOrderKind]`, where `MemoryOrderKind` is the enum that
  `MemoryOrder` used to be. The C and C++ compilers pick the order when they
  expand the atomic operation, so an order that is not constant there silently
  degrades to `seq_cst` (GCC) or to a switch over the order (Clang). A wrapper
  that declares its own parameter as `MemoryOrder` forwards the constant
  through it and needs no change:

  ```nim
  proc load(futex: var Futex; order: MemoryOrder): uint32 {.inline.} =
    futex.value.load(order)
  ```

  A type class may only be used once per signature, so the two orders of
  `compareExchange` are `success: MemoryOrder; failure: FailureOrder`; a wrapper
  that passes both on has to do the same. Use `MemoryOrderKind` where a concrete
  type is required - a variable, an object field, a `seq` of orders, a return
  type or iteration over the orders - and write the `case` over the order
  yourself where it really has to be computed at run time.
- `items` for `array` now yields `lent T`, as it already did for `seq` and
  `openArray`, instead of a copy of each element. A closure cannot capture a
  `lent` value, so a closure that captures the loop variable of such a `for`
  loop no longer compiles ("cannot be captured as it would violate memory
  safety"). Copy the variable first (`for x in a: let x = x`), or use
  `-d:nimNoLentIterators` to restore the old behavior. The JS backend and
  NimScript are unaffected: there `items` yields copies.

- `std/asyncnet` (and `AsyncHttpClient` with it) now checks that the server
  certificate matches the host name when the context uses `CVerifyPeer`, as
  `std/net` already does. Before, any certificate signed by a trusted CA was
  accepted for any host. A mismatch now raises `SslError` from
  `AsyncSocket.connect`, or from the first `send` or `recv` after
  `wrapConnectedSocket`. Connections to IP addresses and contexts created with
  `CVerifyNone` are not checked. A failed TLS handshake now also raises
  `SslError` from `AsyncSocket.connect` instead of being ignored.

- `std/net` and `std/asyncnet` now also check the certificate host name on
  Windows. Before, the check was skipped there because `X509_check_host` was
  imported from the wrong DLL (libssl instead of libcrypto).

- With `--mm:arc` and `--mm:orc`, a variable of a nested scope at module level
  that a routine declared in that scope names (a closure, for example) is now
  destroyed at the end of the program instead of at the end of the scope.
  Before, the routine read freed memory once the scope had ended. Other
  variables of the scope are destroyed with the scope as before.

- An object that has a field whose type declares `=wasMoved` with `{.error.}` can
  no longer be moved either, like it already could not be copied if the field
  declared `=copy` or `=sink` with `{.error.}`.

- `Thread[T]` can no longer be moved: returning a `Thread`, or an object that
  contains one, from a routine, or assigning it, is now a compile-time error.
  Before, the running thread kept pointing at the object it was started on, which
  was zeroed by the move. Declare the `Thread` where it is started, as a global,
  a local or a field of an object that is not moved, and pass it by `var` or `ptr`.
- A conversion involving a range type no longer keeps the l-value of its
  operand, so it cannot be passed to a `var` parameter: `inc int(r)` and
  `proc p(x: var int)` called with `int(r)` for `r: range[0..5]` are errors,
  and so is the same for a tuple whose element types differ by a range type.
  Before, the callee could store a value the range excludes without a range
  check. Conversions between a `distinct` type and its base type are unchanged.

- A conversion of a `ref` or `ptr` object to its parent type no longer keeps the
  l-value of its operand, so it cannot be passed to a `var` parameter. Before,
  `proc p(x: var Parent)` called with `Parent(child)` could store a parent object
  into the variable of a `Child` and make later reads of its fields unsafe. Object
  (not reference) conversions are unchanged.
- On Linux 5.3 and later, `registerProcess` in `std/selectors` (and with it
  `addProcess` in `std/asyncdispatch`) waits for the process with a pidfd
  instead of a signalfd for `SIGCHLD`. It now reports a child that ended
  before it was registered, which before was never reported, and a process
  that is not a child. It raises `IOSelectorsException` for a pid that does
  not exist, as on the BSDs and macOS. Older kernels use the signalfd as
  before.
- A `--cc:` switch given on the command line is now visible while the
  `nim.cfg`/`config.nims` configuration files are evaluated: a config file's
  `cc` setting no longer clobbers it first, so `@if clang:`/`@if gcc:` blocks
  and NimScript's `defined(clang)`/`defined(gcc)` see the compiler chosen on
  the command line. Before, the shipped `config/nim.cfg`'s `cc = gcc` won
  during config-file evaluation even when `--cc:` was passed (bug #26943).

- `std/parseopt` now parses a lone `-` as a `cmdArgument` with key `"-"` instead
  of a `cmdShortOption` with an empty key. Code that recognized `-` by checking
  for an empty short-option key must handle `cmdArgument` instead; `-` as an
  option value is unchanged.


## Standard library additions and changes

[//]: # "Additions:"

- `system` defines `/` for two `int64` operands, so `int64` division compiles
  on the JS backend, where `int` is 32 bits.

- `bitops.byteSwap` reverses the byte order of an integer; the signed overloads
  keep the bit pattern. It complements `bitops.reverseBits` and is what
  `endians` only offered through pointer arguments.

- On Windows, `osproc.startProcess` now raises `OSError` when `command` is a
  `.bat` or `.cmd` file and an argument contains a character that `cmd.exe`
  would interpret (``& | < > ^ % ! "`` or a line break). Previously such
  arguments allowed command injection (the "BatBadBut" issue, CVE-2024-24576).

- `httpclient.newHttpClient` and `newAsyncHttpClient` accept a `maxBodySize`
  parameter (also settable as the `maxBodySize` field). A response whose body
  exceeds it raises `ProtocolError`, which keeps a hostile server from making
  the client buffer an unbounded body. The default `-1` means no limit.

- `httpclient` now rejects header names that are not RFC 9110 tokens (for
  example names containing `:`, spaces or control characters) with
  `ValueError` instead of sending a malformed header line.

- Added `system.readRawDataStable`, a companion to `readRawData` that returns a
  raw `ptr UncheckedArray[char]` into a string's character data which stays valid
  across moves and copies of the string value. It is available under every string
  implementation (refc, ARC/ORC and `--strings:sso`) with the same signature, so
  code can pin an interior buffer pointer today and be ready for `--strings:sso`
  without `when declared` guards. Under `--strings:sso` it promotes a small inline
  string to its heap representation first; under the other implementations the data
  is already heap-resident, so it is equivalent to `readRawData`.

- `setutils.symmetricDifference` along with its operator version
  `` setutils.`-+-` `` and in-place version `setutils.toggle` have been added
  to more efficiently calculate the symmetric difference of bitsets.
- `strutils.multiReplace` overload for character set replacements in a single pass.
	Useful for string sanitation. Follows existing multiReplace semantics.

- `std/files` adds:
  - Exports `CopyFlag` enum and `FilePermission` type for fine-grained control of file operations
  - New file operation procs with `Path` support:
    - `getFilePermissions`, `setFilePermissions` for managing permissions
    - `tryRemoveFile` for file deletion
    - `copyFile` with configurable buffer size and symlink handling
    - `copyFileWithPermissions` to preserve file attributes
    - `copyFileToDir` for copying files into directories

- `std/dirs` adds:
  - New directory operation procs with `Path` support:
    - `copyDir` with special file handling options
    - `copyDirWithPermissions` to recursively preserve attributes

- `system.setLenUninit` now supports refc, JS and VM backends.
- `system.setLenUninit` for the `string` type. Allows setting length without initializing new memory on growth.

- `std/parseopt` now supports multiple parser modes via a `CliMode` enum.
  Modes include `Nim` (default, fully compatible) and two new experimental modes:
  `Lax` and `Gnu` for different option parsing behaviors.

- `std/symlinks.expandSymlink` now supports Windows symlinks and junctions with
  POSIX-like single-hop `readlink` semantics.
- `std/nre2` is added to replace deprecated NRE.

- `std/dec64` adds Douglas Crockford's
  [Dec64](https://www.crockford.com/dec64.html) 64-bit decimal floating-point
  type: a packed `int64` with a 56-bit signed coefficient and an 8-bit signed
  exponent. Provides arithmetic, comparison, hashing, parsing, and `$`,
  plus a `'dec` custom literal (`1.25'dec`) and mixed `(Dec64, int)`
  operator overloads so expressions like `price * 2 + 1` work without
  wrapping every integer. Decimal-native rounding (`floor`, `ceil`,
  `trunc`, `round`), `abs`, `sign`, and integer-exponent `pow` stay in
  pure decimal throughout.
- `std/dec64math` adds elementary mathematical functions for `Dec64`:
  `sqrt`, `exp`, `ln`/`log`, `log2`, `log10`, `sin`, `cos`, `tan`,
  `arcsin`, `arccos`, `arctan`, `arctan2`, `sinh`, `cosh`, `tanh`,
  `pow(Dec64, Dec64)`, `nthRoot`, and exact-integer `factorial`.
  Transcendentals are evaluated by round-tripping through `float64` and
  delegating to `std/math`, which trades ~1 ulp at the 16th decimal
  digit (Dec64's last) for a pure-Nim implementation that wraps the
  battle-tested `libm` rather than reimplementing polynomials. For
  computations that must stay decimal end-to-end (typically money), use
  the operators in `std/dec64` directly; the transcendentals here are
  for scientific or measurement-style work where the last ulp is noise.

- `system.typeof` adds a new parameter `modifierMode` to specify how type modifiers are handled.

- `std/asynchttpserver.newAsyncHttpServer` adds a parameter `readTimeout`, the
  number of milliseconds a client has to deliver a complete request. A client
  that is slower is disconnected (after a `408 Request Timeout` response once its
  request line was received). The default of 0 keeps waiting indefinitely.

[//]: # "Changes:"

- `uri.decodeQuery` now honours a non-default `sep` when splitting keys. Previously
  only the value was terminated by `sep`; the key was terminated by `'='` or a
  hardcoded `'&'`, so `decodeQuery("a;b=2;c", ';')` yielded the key `"a;b"`. A
  literal `'&'` in a query with a custom separator is now data rather than a
  separator.

- `std/math` The `^` symbol now supports floating-point as exponent in addition to the Natural type.
- `min`, `max`, and `sequtils`' `minIndex`, `maxIndex` and `minmax` for `openArray`s now accept a comparison function.
- `system.substr` implementation now uses `copymem` (wrapped C `memcpy`) for copying data, if available at compilation.
- `system.newStringUninit` is now considered free of side-effects allowing it to be used with `--experimental:strictFuncs`.
- `xmlparser.parseXml` and `xmlparser.loadXml` no longer have the effect `Exception`;
  they raise `XmlError`, `IOError`, `OSError` and `ValueError`.
- `htmlparser.parseHtml` and `htmlparser.loadHtml` no longer have the effect
  `Exception`; they raise `IOError`, `OSError` and `ValueError`.
- `os.moveFile`, `os.copyFileWithPermissions` and `os.copyDirWithPermissions`
  no longer have the effect `Exception`; they raise `OSError` and `IOError`.
- `dynlib.loadLibPattern` and `dynlib.checkedSymAddr` no longer have the
  effect `Exception`: they raise what the platform's `loadLib` and `symAddr`
  raise (nothing on POSIX and Windows). The OpenSSL procs that `std/openssl`
  loads at run time are declared `raises: []`, so `net.newContext` and
  `httpclient.newHttpClient` can be called from a `{.raises: [CatchableError].}`
  proc.
- `std/re` and `std/nre` are deprecated as PCRE library is obsolete.
  Use https://github.com/nitely/nim-regex or `std/nre2`.
  See: https://github.com/nim-lang/Nim/issues/23668.
- `std/pegs` now correctly lexes UTF-8 bytes inside bare identifier-style
  terminals, so case-insensitive matching of non-ASCII terms (e.g. ``\i café``)
  works without single-quoting.
- `std/uri`: The `?` operator now appends query parameters to an existing query
  string instead of replacing it. Fixes [#19782](https://github.com/nim-lang/Nim/issues/19782).
- `std/jsonutils`: `fromJson` now throws an exception when converting to `array`/`seq` if the JSON isn't an array instead of silently failing
- `std/jsonutils`: `fromJson` for `HashSet`, `OrderedSet`, `Table` and `OrderedTable` now raises
  `ValueError` (via `checkJson`) when the JSON has the wrong kind, instead of an `AssertionDefect`
  (or, with `-d:danger`, silently accepting it). Fixes [#26958](https://github.com/nim-lang/Nim/issues/26958).
- `std/strutils`: `rsplit` with a string separator that can overlap itself
  (e.g. `".."`, `"aa"`) no longer matches bytes already consumed by the
  separator to its right, so `"a...b".rsplit("..")` is `@["a.", "b"]` instead of
  `@["a", "", "b"]`. Fixes [#24949](https://github.com/nim-lang/Nim/issues/24949).
- `std/pegs` no longer crashes on some patterns: repetition of an expression
  that can match the empty input (e.g. ``('a'?)*``) is now valid (the matcher
  terminates on zero-length matches) instead of aborting with
  `AssertionDefect`; unknown builtin escapes inside character classes
  (e.g. ``[^\n]``) raise `EInvalidPeg` instead of `IndexDefect`. An empty
  capture `{}` with no previous capture is now a no-op instead of
  underflowing the matcher's capture array.
- `std/pegs`: truncated patterns such as ``[a``, ``{`` or ``{@`` no longer read
  past the end of the pattern. `{` and `{@` now raise `EInvalidPeg` instead of
  `IndexDefect`.
- The checks of preconditions on the caller's arguments in `std/times` (the `DateTime`
  getters and the calendar helpers that take a day, month and year), `std/xmltree` (the node kind of
  `tag`, `text`, `add` and similar) and `std/uri` (`getDataUri`) now use `doAssert`, so they raise
  `AssertionDefect` in `-d:danger` builds too, like `count` in `std/strutils`.

- `terminal.eraseScreen` now moves the cursor to home, as documented. Outside
  Windows the cursor did not move; on Windows only its column was reset.

## Language changes

- An experimental option `--experimental:typeBoundOps` has been added that
  implements the RFC https://github.com/nim-lang/RFCs/issues/380.
  This makes the behavior of interfaces like `hash`, `$`, `==` etc. more
  reliable for nominal types across indirect/restricted imports.

  ```nim
  # objs.nim
  import std/hashes

  type
    Obj* = object
      x*, y*: int
      z*: string # to be ignored for equality

  proc `==`*(a, b: Obj): bool =
    a.x == b.x and a.y == b.y

  proc hash*(a: Obj): Hash =
    $!(hash(a.x) &! hash(a.y))
  ```

  ```nim
  # main.nim
  {.experimental: "typeBoundOps".}
  from objs import Obj # objs.hash, objs.`==` not imported
  import std/tables

  var t: Table[Obj, int]
  t[Obj(x: 3, y: 4, z: "debug")] = 34
  echo t[Obj(x: 3, y: 4, z: "ignored")] # 34
  ```

  See the [experimental manual](https://nim-lang.github.io/Nim/manual_experimental.html#typeminusbound-overloads)
  for more information.

- Seven more Unicode characters are now parsed as operators, implementing the RFC
  https://github.com/nim-lang/RFCs/issues/571: `⟑ ⟇ ⩓ ⩔ ■ □ ☆`. They all have the
  same priority as `*` (multiplication). As with the other Unicode operators, Nim
  only lexes them; their meaning is up to user code.

- An experimental option `--experimental:ownedRefs` has been added that
  implements the RFC https://github.com/nim-lang/RFCs/issues/575:
  `owned ref T` and `owned proc` are statically checked unique ownership
  annotations on top of ARC/ORC/YRC. Converting an owned reference to an
  unowned one produces a counted reference, so there is no runtime failure
  mode. A type whose references are all `owned` or `.cursor` cannot form a
  cycle and stays out of the cycle collector, so for example a callback field
  of type `owned proc ()` no longer makes its enclosing type cyclic.
  Without the feature `owned` continues to be erased.

- Sum types, ported from Nimony: an object `case` without a discriminator
  declares a sum type. The branch names construct values, and a pattern
  matching `case` binds the fields of a branch:

  ```nim
  type
    Node = ref object
      case
      of AddOpr, SubOpr:
        a, b: Node
      of Value:
        val: int

  proc eval(n: Node): int =
    case n
    of Value(v): v
    of AddOpr(a, b): eval(a) + eval(b)
    of SubOpr(a, b): eval(a) - eval(b)

  echo eval(AddOpr(a: Value(val: 40), b: Value(val: 2))) # 42
  ```

  The fields of a branch can only be accessed through such a `case`, or in a
  `{.cast(uncheckedAccess).}` section. `$` and `repr` render a sum type like
  its constructor. See the [manual](https://nim-lang.github.io/Nim/manual.html#types-sum-types)
  for more information.

## Compiler changes

- The new switch `--reportLargeStackObjects:N` makes the C/C++ backends report
  every local variable or compiler temporary that occupies at least `N` bytes
  of stack space, via the new warning `LargeStackObject`. Combined with
  `--warningAsError:LargeStackObject` it turns an accidental stack copy of a
  huge object into a compile error.
- The error for a missing lifetime hook (`=copy`, `=sink`, `=dup`, `=wasMoved`) that
  is marked `{.error.}` now ends with the text of `{.error: "msg".}` when there
  is one, like the error for a routine does.

- Hot code reloading no longer keeps a global variable's memory when the
  global's type changed: the old memory was read with the new layout. Such a
  reload is now refused before any module is re-initialized:
  `performCodeReload` raises `CodeReloadRefusedError` naming the global, and
  the program goes on with the old code.

- Hot code reloading does the same for a `{.threadvar.}` whose type changed:
  the slot kept for a thread was read with the new layout.

- Hot code reloading works on Linux on arm64 with glibc; before, it was
  limited to musl there and the HCR runtime did not compile.
- The new switch `--compileTime:restricted` limits what compiling a project
  can do: compile-time code runs only the command lines given with
  `--staticExecWhitelist:"<command line>"`, reads only below the project, `--path`,
  nimble package and Nim `lib` directories, and cannot write files or change
  the environment; configuration files of the project and its parent
  directories are not read. The default, `--compileTime:normal`, is unchanged.
  `{.passC.}`, `{.passL.}`, `{.compile.}`, `{.link.}` and `getEnv` are not
  covered. See "Compiling code you have not read" in the compiler user guide.

- An import annotated with `{.cyclic.}` (`import b {.cyclic.}`) makes the
  modules of an import cycle a group whose types and leading routines are
  visible to each other regardless of declaration order, so procs of different
  modules can call each other. See the manual's section about cyclic imports.
  An import cycle without `{.cyclic.}` is deprecated; the new warning
  `ImplicitCyclicImport` (off by default) reports it.

- Fixed a bug where `sizeof(T)` inside a `typedesc` template called from a generic type's
  `when` clause would error with "'sizeof' requires '.importc' types to be '.completeStruct'".
  The issue was that `hasValuelessStatics` in `semtypinst.nim` didn't recognize
  `tyTypeDesc(tyGenericParam)` as an unresolved generic parameter.

- The JS backend now implements write-through for `var openArray` parameters that
  receive a `toOpenArray` view (bug #15952): mutations reach the caller's storage
  instead of silently writing to a copy. Fixed homogeneous numeric arrays
  (`array[N, T]`, JS typed arrays) slice via `subarray`; `seq` and non-numeric
  arrays slice via a `{base, off, len}` view. This also covers seq/non-numeric-array
  write-through, pass-through, re-slicing and `@` (openArray-to-seq) of such views.

- On `--os:ios`, the default file name for `--app:lib` is now `libfoo.dylib`
  instead of `libfoo.so`, matching `--os:macosx` and the Darwin convention.

- With `--hotCodeReloading:on`, a module can use the thread-local variables
  and the methods of another module, which made the program fail to link or
  to dispatch before; `std/logging` works with it now. A thread-local
  variable keeps its value, for each thread, when its module is reloaded.

- A new warning, `UnreachableExcept`, reports an `except` branch for a type
  whose base type an earlier branch of the same `try` already catches: such a
  branch never runs. A subtype listed next to its base type in one branch
  (`except ValueError, KeyError:`) is not reported, since the branch runs.

- A new parser warning, `NotCmp`, reports `not` as the left operand of a
  comparison: `not a == b` is `(not a) == b`, which for an integer `a`
  compares its bitwise complement. The meaning of the code does not change;
  adding parentheses silences the warning.

- The pragmas `compile`, `link`, `passC`, `passL` and `localPassC` act on the
  whole module, so the compiler now rejects them inside a routine with an error
  that says so. Before, `localPassC` there stopped a compiler built with
  assertions, and the others were accepted. Move the pragma to module level.
- The new warning `TupleTypePragma` reports the pragmas `packed`, `bycopy`,
  `byref`, `union`, `importc`, `importcpp`, `importobjc`, `importjs`, `header`
  and `nodecl` on a tuple type. Tuple types are structural, so such a pragma
  applies to only some of the equal tuple types, which then disagree on the
  representation. Use an object type instead. The warning will become an
  error in the future.
- A proc with `.forbids` now warns (`Effect`) when its body has an effect that
  is a parent of a forbidden one, such as `RootEffect` from a call through a
  proc variable or a method under `{.forbids: [MyEffect].}`: the call may have
  the forbidden effect. It is a warning so that such code keeps compiling;
  assigning that proc to a proc type with the same `.forbids` was already an
  error.

## Tool changes

- Added `--raw` flag when generating JSON docs to not render markup.
- Added `--stdinfile` flag to name of the file used when running program from stdin (defaults to `stdinfile.nim`)
- Added `--styleCheck:warning` flag to treat style check violations as warnings.
- `nim ic` shows a single `[NN%]` progress line (frontend 0..50%, backend
  51..100%, ending in `[100%] done`) instead of the per-module `.` and `CC:`
  output when stdout is a terminal and `--verbosity` is 1 (the default).
  Warnings and errors are still shown.

## Documentation changes

- Added documentation for the `completeStruct` pragma in the manual.
