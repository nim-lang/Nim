discard """
batchable: false
"""

#
#
#            Nim's Runtime Library
#        (c) Copyright 2018 Nim Contributors
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

# This is the Nim hot code reloading run-time for the native targets.
#
# This minimal dynamic library is not subject to reloading when the
# `hotCodeReloading` build mode is enabled. It's responsible for providing
# a permanent memory location for all globals and procs within a program
# and orchestrating the reloading. For globals, this is easily achieved
# by storing them on the heap. For procs, we produce on the fly simple
# trampolines that can be dynamically overwritten to jump to a different
# target. In the host program, all globals and procs are first registered
# here with `hcrRegisterGlobal` and `hcrRegisterProc` and then the
# returned permanent locations are used in every reference to these symbols
# onwards.
#
# Detailed description:
#
# When code is compiled with the hotCodeReloading option for native targets
# a couple of things happen for all modules in a project:
# - the useNimRtl option is forced (including when building the HCR runtime too)
# - all modules of a target get built into separate shared libraries
#   - the smallest granularity of reloads is modules
#   - for each .c (or .cpp) in the corresponding nimcache folder of the project
#     a shared object is built with the name of the source file + DLL extension
#   - only the main module produces whatever the original project type intends
#     (again in nimcache) and is then copied to its original destination
#   - linking is done in parallel - just like compilation
# - function calls to functions from the same project go through function pointers:
#   - with a few exceptions - see the nonReloadable pragma
#   - the forward declarations of the original functions become function
#     pointers as static globals with the same names
#   - the original function definitions get suffixed with <name>_actual
#   - the function pointers get initialized with the address of the corresponding
#     function in the DatInit of their module through a call to either hcrRegisterProc
#     or hcrGetProc. When being registered, the <name>_actual address is passed to
#     hcrRegisterProc and a permanent location is returned and assigned to the pointer.
#     This way the implementation (<name>_actual) can change but the address for it
#     will be the same - this works by just updating a jump instruction (trampoline).
#     For functions from other modules hcrGetProc is used (after they are registered).
# - globals are initialized only once and their state is preserved
#   - including locals with the {.global.} pragma
#   - their definitions are changed into pointer definitions which are initialized
#     in the DatInit() of their module with calls to hcrRegisterGlobal (supplying the
#     size of the type that this HCR runtime should allocate) and a bool is returned
#     which when true triggers the initialization code for the global (only once).
#     Globals from other modules: a global pointer coupled with a hcrGetGlobal call.
#   - globals which have already been initialized cannot have their values changed
#     by changing their initialization - use a handler or some other mechanism
#   - new globals can be introduced when reloading
# - top-level code (global scope) is executed only once - at the first module load
# - the runtime knows every symbol's module owner (globals and procs)
# - both the RTL and HCR shared libraries need to be near the program for execution
#   - same folder, in the PATH or LD_LIBRARY_PATH env var, etc (depending on OS)
# - the main module is responsible for initializing the HCR runtime
#   - the main module loads the RTL and HCR shared objects
#   - after that a call to hcrInit() is done in the main module which triggers
#     the loading of all modules the main one imports, and doing that for the
#     dependencies of each module recursively. Basically a DFS traversal.
#   - then initialization takes place with several passes over all modules:
#     - HcrInit - initializes the pointers for HCR procs such as hcrRegisterProc
#     - HcrCreateTypeInfos - creates globals which will be referenced in the next pass
#     - DatInit - usual dat init + register/get procs and get globals
#     - Init - it does the following multiplexed operations:
#       - register globals (if already registered - then just retrieve pointer)
#       - execute top level scope (only if loaded for the first time)
#   - when modules are loaded the originally built shared libraries get copied in
#     the same folder and the copies are loaded instead of the original files
#   - a module import tree is built in the runtime (and maintained when reloading)
# - hcrPerformCodeReload
#   - named `performCodeReload`, requires the hotcodereloading module
#   - explicitly called by the user - the current active callstack shouldn't contain
#     any functions which are defined in modules that will be reloaded (or crash!).
#     The reason is that old dynamic libraries get unloaded.
#     Example:
#       if A is the main module and it imports B, then only B is reloadable and only
#       if when calling hcrPerformCodeReload there is no function defined in B in the
#       current active callstack at the point of the call (it has to be done from A)
#   - for reloading to take place the user has to have rebuilt parts of the application
#     without changes affecting the main module in any way - it shouldn't be rebuilt.
#   - to determine what needs to be reloaded the runtime starts traversing the import
#     tree from the root and checks the timestamps of the loaded shared objects
#   - modules that are no longer referenced are unloaded and cleaned up properly
#   - symbols (procs/globals) that have been removed in the code are also cleaned up
#     - so changing the init of a global does nothing, but removing it, reloading,
#       and then re-introducing it with a new initializer works
#   - new modules can be imported, and imports can also be reodereded/removed
#   - hcrReloadNeeded() can be used to determine if any module needs reloading
#     - named `hasAnyModuleChanged`, requires the hotcodereloading module
# - code in the beforeCodeReload/afterCodeReload handlers is executed on each reload
#   - require the hotcodereloading module
#   - such handlers can be added and removed
#   - before each reload all "beforeCodeReload" handlers are executed and after
#     that all handlers (including "after") from the particular module are deleted
#   - the order of execution is the same as the order of top-level code execution.
#     Example: if A imports B which imports C, then all handlers in C will be executed
#     first (from top to bottom) followed by all from B and lastly all from A
#   - after the reload all "after" handlers are executed the same way as "before"
#   - the handlers for a reloaded module are always removed when reloading and then
#     registered when the top-level scope is executed (thanks to `executeOnReload`)
#
# TODO next:
#
# - implement the before/after handlers and hasModuleChanged for the javascript target
# - ARM support for the trampolines
# - investigate:
#   - soon the system module might be importing other modules - the init order...?
#     (revert https://github.com/nim-lang/Nim/pull/11971 when working on this)
#   - rethink the closure iterators
#     - ability to keep old versions of dynamic libraries alive
#       - because of async server code
#       - perhaps with refcounting of .dlls for unfinished closures
#   - linking with static libs
#     - all shared objects for each module will (probably) have to link to them
#       - state in static libs gets duplicated
#       - linking is slow and therefore iteration time suffers
#         - have just a single .dll for all .nim files and bulk reload?
#   - think about the compile/link/passc/passl/emit/injectStmt pragmas
#     - if a passc pragma is introduced (either written or dragged in by a new
#       import) the whole command line for compilation changes - for example:
#         winlean.nim: {.passc: "-DWIN32_LEAN_AND_MEAN".}
#   - play with plugins/dlls/lfIndirect/lfDynamicLib/lfExportLib - shouldn't add an extra '*'
# - tests
#   - add a new travis build matrix entry which builds everything with HCR enabled
#     - currently building with useNimRtl is problematic - lots of problems...
#     - how to supply the nimrtl/nimhcr shared objects to all test binaries...?
#     - think about building to C++ instead of only to C - added type safety
#   - run tests through valgrind and the sanitizers!
#
# TODO - nice to have cool stuff:
#
# - separate handling of global state for much faster reloading and manipulation
#   - imagine sliders in an IDE for tweaking variables
#   - perhaps using shared memory
# - multi-dll projects - how everything can be reloaded..?
#   - a single HCR instance shared across multiple .dlls
#   - instead of having to call hcrPerformCodeReload from a function in each dll
#     - which currently renders the main module of each dll not reloadable
# - ability to check with the current callstack if a reload is "legal"
#   - if it is in any function which is in a module about to be reloaded ==> error
# - pragma annotations for files - to be excluded from dll shenanigans
#   - for such file-global pragmas look at codeReordering or injectStmt
#   - how would the initialization order be kept? messy...
# - C code calling stable exportc interface of nim code (for bindings)
#   - generate proxy functions with the stable names
#     - in a non-reloadable part (the main binary) that call the function pointers
#     - parameter passing/forwarding - how? use the same trampoline jumping?
#     - extracting the dependencies for these stubs/proxies will be hard...
# - changing memory layout of types: a reload that changes the type layout of a
#   global or a threadvar is refused before it starts (hcrCheckCodeReload
#   compares the compiler's layout hash). Transferring the state to the new
#   layout is still not supported.
# - implement executeOnReload for global vars too - not just statements (and document!)
# - cleanup at shutdown - freeing all globals
# - fallback mechanism if the program crashes (the program should detect crashes
#   by itself using SEH/signals on Windows/Unix) - should be able to revert to
#   previous versions of the .dlls by calling some function from HCR
# - improve runtime performance - possibilities
#   - implement a way for multiple .nim files to be bundled into the same dll
#     and have all calls within that domain to use the "_actual" versions of
#     procs so there are no indirections (or the ability to just bundle everything
#     except for a few unreloadable modules into a single mega reloadable dll)
#   - try to load the .dlls at specific addresses of memory (close to each other)
#     allocated with execution flags - check this: https://github.com/fancycode/MemoryModule
#
# TODO - unimportant:
#
# - have a "bad call" trampoline that all no-longer-present functions are routed to call there
#     - so the user gets some error msg if he calls a dangling pointer instead of a crash
# - before/afterCodeReload and hasModuleChanged should be accessible only where appropriate
# - nim_program_result is inaccessible in HCR mode from external C code (see nimbase.h)
# - proper .json build file - but the format is different... multiple link commands...
# - avoid registering globals on each loop when using an iterator in global scope
#
# TODO - REPL:
# - proper way (as proposed by Zahary):
#   - parse the input code and put everything in global scope except for
#     statements with side effects only - those go in afterCodeReload blocks
# - my very hacky idea: just append to a closure iterator the new statements
#   followed by a yield statement. So far I can think of 2 problems:
#   - import and some other code cannot be written inside of a proc -
#     has to be parsed and extracted in the outer scope
#   - when new variables are created they are actually locals to the closure
#     so the struct for the closure state grows in memory, but it has already
#     been allocated when the closure was created with the previous smaller size.
#     That would lead to working with memory outside of the initially allocated
#     block. Perhaps something can be done about this - some way of re-allocating
#     the state and transferring the old...

when defined(nimPreviewSlimSystem):
  import std/assertions

when not defined(js) and (defined(hotcodereloading) or
                          defined(createNimHcr) or
                          defined(testNimHcr)):
  const
    dllExt = when defined(windows): "dll"
             elif defined(macosx): "dylib"
             else: "so"
  type
    HcrProcGetter* = proc (libHandle: pointer, procName: cstring): pointer {.nimcall.}
    HcrGcMarkerProc = proc () {.nimcall, raises: [].}
    HcrModuleInitializer* = proc () {.nimcall.}

when defined(createNimHcr):
  when system.appType != "lib":
    {.error: "This file has to be compiled as a library!".}

  import std/[os, tables, sets, times, strutils, reservedmem, dynlib, exitprocs]
  when defined(nimPreviewSlimSystem):
    import std/syncio

  template trace(args: varargs[untyped]) =
    when defined(testNimHcr) or defined(traceHcr):
      echo args

  proc sanitize(arg: Time): string =
    when defined(testNimHcr): return "<time>"
    else: return $arg

  proc sanitize(arg: string|cstring): string =
    when defined(testNimHcr): return ($arg).splitFile.name.splitFile.name
    else: return $arg

  {.pragma: nimhcr, compilerproc, exportc, dynlib.}

  const
    Arm64Jumps = hostCPU == "arm64" and (defined(linux) or defined(macosx))
    JitJumpTable = defined(macosx) and hostCPU == "arm64"
      ## macOS on arm64 refuses memory that is writable and executable unless
      ## it was mapped with `MAP_JIT`, and then a thread has it either
      ## writable or executable, never both.

  when hostCPU notin ["i386", "amd64"] and not Arm64Jumps and not defined(nimdoc):
    {.error: "hot code reloading has no jump table for " & hostCPU & " on " &
      hostOS.}
  type
    ShortJumpInstruction {.packed.} = object
      opcode: byte
      offset: int32

    LongJumpInstruction {.packed.} = object
      opcode1: byte
      opcode2: byte
      offset: int32
      when Arm64Jumps:
        padding: uint16
      absoluteAddr: pointer

  proc writeJump(jumpTableEntry: ptr LongJumpInstruction, targetFn: pointer) =
    ## Writes a jump to the current procedure implementation.
    when Arm64Jumps:
      proc clearCache(first, last: cstring) {.
        importc: "__builtin___clear_cache", nodecl, raises: [].}
        ## Flushes the instruction cache after writing a jump. The builtin
        ## takes `char*`, which C++ does not make from a `void*`.

      when JitJumpTable:
        proc jitWriteProtect(enabled: cint) {.
          importc: "pthread_jit_write_protect_np", header: "<pthread.h>", raises: [].}
        jitWriteProtect(0)
      # Load the target address at offset eight, then branch to it in X16.
      let instructions = cast[ptr array[2, uint32]](jumpTableEntry)
      instructions[][0] = 0x58000050'u32
      instructions[][1] = 0xd61f0200'u32
      jumpTableEntry.absoluteAddr = targetFn
      when JitJumpTable:
        jitWriteProtect(1)
      let first = cast[pointer](jumpTableEntry)
      clearCache(cast[cstring](first),
                 cast[cstring](first.shift(sizeof(LongJumpInstruction))))
      return

    let
      jumpFrom = jumpTableEntry.shift(sizeof(ShortJumpInstruction))
      jumpDistance = distance(jumpFrom, targetFn)

    if abs(jumpDistance) < 0x7fff0000:
      let shortJump = cast[ptr ShortJumpInstruction](jumpTableEntry)
      shortJump.opcode = 0xE9 # relative jump
      shortJump.offset = int32(jumpDistance)
    else:
      jumpTableEntry.opcode1 = 0xff # indirect absolute jump
      jumpTableEntry.opcode2 = 0x25
      when hostCPU == "i386":
        # on x86 we write the absolute address of the following pointer
        jumpTableEntry.offset = cast[int32](addr jumpTableEntry.absoluteAddr)
      else:
        # on x64, we use a relative address for the same location
        jumpTableEntry.offset = 0
      jumpTableEntry.absoluteAddr = targetFn

  if hostCPU == "arm":
    const jumpSize = 8
  elif hostCPU == "arm64":
    const jumpSize = 16

  const defaultJumpTableSize = case hostCPU
                               of "i386": 50
                               of "amd64": 500
                               else: 50

  let jumpTableSizeStr = getEnv("HOT_CODE_RELOADING_JUMP_TABLE_SIZE")
  let jumpTableSize = if jumpTableSizeStr.len > 0: parseInt(jumpTableSizeStr)
                      else: defaultJumpTableSize

  when JitJumpTable:
    from std/posix import mmap, MAP_FAILED, MAP_PRIVATE, MAP_ANONYMOUS,
      PROT_READ, PROT_WRITE, PROT_EXEC

    type
      JitMemSeq = object
        ## What the jump table needs of a `ReservedMemSeq`, in memory mapped
        ## with `MAP_JIT`. The entries never move; the pages are zero and
        ## get their memory when they are first written.
        mem: ptr UncheckedArray[LongJumpInstruction]
        len, maxLen: int

    proc initJitMemSeq(maxLen: int): JitMemSeq =
      const MAP_JIT = 0x0800.cint
      let mem = mmap(nil, maxLen * sizeof(LongJumpInstruction),
                     PROT_READ or PROT_WRITE or PROT_EXEC,
                     MAP_PRIVATE or MAP_ANONYMOUS or MAP_JIT, -1, 0)
      if mem == MAP_FAILED: raiseOSError(osLastError())
      JitMemSeq(mem: cast[ptr UncheckedArray[LongJumpInstruction]](mem),
                len: 0, maxLen: maxLen)

    proc len(s: JitMemSeq): int = s.len

    proc setLen(s: var JitMemSeq, newLen: int) =
      if newLen > s.maxLen:
        raise newException(RangeDefect,
          "the jump table is full; raise HOT_CODE_RELOADING_JUMP_TABLE_SIZE")
      s.len = newLen

    proc `[]`(s: var JitMemSeq, i: int): var LongJumpInstruction = s.mem[i]

  # TODO: perhaps keep track of free slots due to removed procs using a free list
  when JitJumpTable:
    var jumpTable = initJitMemSeq(
      jumpTableSize * 1024 * 1024 div sizeof(LongJumpInstruction))
  else:
    var jumpTable = ReservedMemSeq[LongJumpInstruction].init(
      memStart = cast[pointer](0x10000000),
      maxLen = jumpTableSize * 1024 * 1024 div sizeof(LongJumpInstruction),
      accessFlags = memExecReadWrite)

  type
    ProcSym = object
      jump: ptr LongJumpInstruction
      gen: int

    GlobalVarSym = object
      p: pointer
      markerProc: HcrGcMarkerProc
      gen: int
      size: int
      typeKey: string ## The compiler's hash of the global's type layout; "" for
                      ## the runtime's own globals, whose size may change.

    ModuleDesc = object
      procs: Table[string, ProcSym]
      globals: Table[string, GlobalVarSym]
      imports: seq[string]
      handle: LibHandle
      hash: string
      gen: int
      loadedIn: int # the generation whose reload loaded the library
      lastModification: Time
      handlers: seq[tuple[isBefore: bool, cb: proc () {.nimcall.}]]

  proc newModuleDesc(): ModuleDesc =
    result.procs = initTable[string, ProcSym]()
    result.globals = initTable[string, GlobalVarSym]()
    result.handle = nil
    result.gen = -1
    result.loadedIn = -1
    result.lastModification = low(Time)

  # the global state necessary for traversing and reloading the module import tree
  var modules = initTable[string, ModuleDesc]()
  var root: string
  var system: string
  var mainDatInit: HcrModuleInitializer
  var generation = 0
  # true while the `afterCodeReload` handlers of a reload run
  var runningAfterHandlers = false

  # necessary for queries such as "has module X changed" - contains all but the main module
  var hashToModuleMap = initTable[string, string]()

  # necessary for registering handlers and keeping them up-to-date
  var currentModule: string

  # supplied from the main module - used by others to initialize pointers to this runtime
  var hcrDynlibHandle: pointer
  var getProcAddr: HcrProcGetter

  proc procSlot(module, name: string): ptr LongJumpInstruction =
    ## The permanent address callers jump through for `name` of `module`,
    ## made on first use. Where it jumps to is written by `hcrRegisterProc`.
    modules[module].procs.withValue(name, p):
      trace "    update proc: ", name
      result = p.jump
      p.gen = generation
    do:
      let len = jumpTable.len
      jumpTable.setLen(len + 1)
      result = addr jumpTable[len]
      modules[module].procs[name] = ProcSym(jump: result, gen: generation)

  proc hcrRegisterProc*(module: cstring, name: cstring, fn: pointer): pointer {.nimhcr.} =
    trace "  register proc: ", module.sanitize, " ", name
    # Please note: We must allocate a local copy of the strings, because the supplied
    # `cstring` will reside in the data segment of a DLL that will be later unloaded.
    let name = $name
    let module = $module

    let jumpTableEntryAddr = procSlot(module, name)
    writeJump jumpTableEntryAddr, fn
    return jumpTableEntryAddr

  proc hcrGetProc*(module: cstring, name: cstring): pointer {.nimhcr.} =
    trace "  get proc: ", module.sanitize, " ", name
    # The proc may not be registered yet: a module asks for the procs it uses
    # in its `DatInit`, and with ARC/ORC a module can use a proc of a module
    # that is initialized after it (the hooks of a type are emitted with the
    # type, and a generic instantiated for that type is emitted with the
    # generic). The slot is handed out now and filled when the owner registers.
    return procSlot($module, $name)

  proc layoutChanged(oldSize: int, oldKey: cstring, size: int, key: cstring): bool =
    ## Whether the memory kept from before, laid out for the old type, does not
    ## fit the type the new code asks for. The compiler's layout hash is "" for
    ## the runtime's own globals, whose size may change.
    oldKey.len > 0 and (oldSize != size or oldKey != key)

  proc stopForChangedLayout(kind, module, name: string,
                            oldSize, size: int) {.noreturn.} =
    ## The new code would read the memory with the new layout. Not an
    ## exception: the reload has already started and its state cannot be
    ## handed back.
    stderr.writeLine "hot code reloading: the type of ", kind, " '", name,
      "' in module '", module, "' changed (size ", oldSize, " -> ", size,
      "); reloading cannot keep its value, restart the program"
    quit(QuitFailure)

  proc hcrRegisterGlobal*(module: cstring,
                          name: cstring,
                          size: Natural,
                          typeKey: cstring,
                          gcMarker: HcrGcMarkerProc,
                          outPtr: ptr pointer): bool {.nimhcr.} =
    trace "  register global: ", module.sanitize, " ", name
    # Please note: We must allocate local copies of the strings, because the supplied
    # `cstring` will reside in the data segment of a DLL that will be later unloaded.
    # Also using a ptr pointer instead of a var pointer (an output parameter)
    # because for the C++ backend var parameters use references and in this use case
    # it is not possible to cast an int* (for example) to a void* and then pass it
    # to void*& since the casting yields an rvalue and references bind only to lvalues.
    let name = $name
    let module = $module
    let typeKey = $typeKey

    modules[module].globals.withValue(name, global):
      trace "    update global: ", name
      if layoutChanged(global.size, cstring global.typeKey, size, cstring typeKey):
        # The memory kept from before was laid out for the old type; the new
        # code would read it with the new layout. Not an exception: the reload
        # has already started and its state cannot be handed back.
        # `performCodeReload` asks `hcrCheckCodeReload` first, so this is
        # reached only for globals that list leaves out or when
        # `hcrPerformCodeReload` is called directly.
        stopForChangedLayout("global", module, name, global.size, size)
      outPtr[] = global.p
      global.gen = generation
      global.markerProc = gcMarker
      return false
    do:
      outPtr[] = alloc0(size)
      modules[module].globals[name] = GlobalVarSym(p: outPtr[],
                                                   gen: generation,
                                                   markerProc: gcMarker,
                                                   size: size,
                                                   typeKey: typeKey)
      return true

  proc hcrGetGlobal*(module: cstring, name: cstring): pointer {.nimhcr.} =
    trace "  get global: ", module.sanitize, " ", name
    return modules[$module].globals[$name].p

  # Threadvars live here and not in the library of their module, as globals
  # do: a reload replaces that library. Each thread has its own list of slots,
  # found through a key that is made when this library is loaded, before the
  # program starts a thread. This library may be built with --threads:off,
  # so the slots come from C's allocator and not from Nim's, which would be
  # shared between threads without a lock.
  type
    ThreadVarSlot = object
      next: ptr ThreadVarSlot
      data: pointer
      key: cstring # "module" & '\0' & "name", owned by the slot
      size: int
      typeKey: cstring # the compiler's hash of the type's layout, owned by the slot

  proc c_calloc(n, size: csize_t): pointer {.importc: "calloc", header: "<stdlib.h>".}
  proc c_free(p: pointer) {.importc: "free", header: "<stdlib.h>".}
  proc c_memcmp(a, b: pointer, size: csize_t): cint {.importc: "memcmp", header: "<string.h>".}

  proc freeThreadVarSlots(first: pointer) {.noconv.} =
    ## At the end of a thread: its slots go, and what they hold is not
    ## destroyed, as a threadvar is not destroyed at the end of a thread
    ## without HCR either.
    var slot = cast[ptr ThreadVarSlot](first)
    while slot != nil:
      let next = slot.next
      c_free(slot.data)
      c_free(slot.key)
      c_free(slot.typeKey)
      c_free(slot)
      slot = next

  when defined(windows):
    proc FlsAlloc(callback: proc (data: pointer) {.stdcall.}): uint32 {.
      importc, stdcall, dynlib: "kernel32".}
    proc FlsGetValue(index: uint32): pointer {.importc, stdcall, dynlib: "kernel32".}
    proc FlsSetValue(index: uint32, data: pointer): int32 {.importc, stdcall, dynlib: "kernel32".}
    proc freeAtThreadEnd(first: pointer) {.stdcall.} = freeThreadVarSlots(first)
    let threadVarsKey = FlsAlloc(freeAtThreadEnd)
    doAssert threadVarsKey != 0xFFFF_FFFF'u32, "FlsAlloc failed"
    template firstSlot(): pointer = FlsGetValue(threadVarsKey)
    template setFirstSlot(slot: pointer) = discard FlsSetValue(threadVarsKey, slot)
  else:
    when not defined(macosx):
      {.passl: "-pthread".}
    type PthreadKey {.importc: "pthread_key_t", header: "<pthread.h>".} = object
    proc pthread_key_create(key: ptr PthreadKey,
                            destructor: proc (data: pointer) {.noconv.}): cint {.
      importc, header: "<pthread.h>".}
    proc pthread_getspecific(key: PthreadKey): pointer {.importc, header: "<pthread.h>".}
    proc pthread_setspecific(key: PthreadKey, data: pointer): cint {.
      importc, header: "<pthread.h>".}
    var threadVarsKey: PthreadKey
    doAssert pthread_key_create(addr threadVarsKey, freeThreadVarSlots) == 0,
      "pthread_key_create failed"
    template firstSlot(): pointer = pthread_getspecific(threadVarsKey)
    template setFirstSlot(slot: pointer) =
      doAssert pthread_setspecific(threadVarsKey, slot) == 0, "pthread_setspecific failed"

  proc hcrGetThreadVar*(module: cstring, name: cstring, size: int,
                        typeKey: cstring): pointer {.nimhcr.} =
    ## The slot of the calling thread for the threadvar `name` of `module`,
    ## `size` bytes made zero on first use. A slot kept from before a reload
    ## was laid out for the old type: like a global, it stops the program when
    ## the layout `typeKey` stands for is not the same. `performCodeReload`
    ## asks `hcrCheckCodeReload` first, so this is reached only when
    ## `hcrPerformCodeReload` is called directly.
    let keyLen = module.len + 1 + name.len + 1
    var slot = cast[ptr ThreadVarSlot](firstSlot())
    while slot != nil:
      if slot.key.len == module.len and
          c_memcmp(slot.key, module, csize_t(module.len)) == 0 and
          c_memcmp(addr slot.key[module.len + 1], name, csize_t(name.len + 1)) == 0:
        if layoutChanged(slot.size, slot.typeKey, size, typeKey):
          stopForChangedLayout("threadvar", $module, $name, slot.size, size)
        return slot.data
      slot = slot.next
    trace "  new threadvar slot: ", module.sanitize, " ", name
    slot = cast[ptr ThreadVarSlot](c_calloc(1, csize_t(sizeof(ThreadVarSlot))))
    doAssert slot != nil, "out of memory"
    slot.data = c_calloc(1, csize_t(max(size, 1)))
    slot.key = cast[cstring](c_calloc(1, csize_t(keyLen)))
    slot.typeKey = cast[cstring](c_calloc(1, csize_t(typeKey.len + 1)))
    doAssert slot.data != nil and slot.key != nil and slot.typeKey != nil, "out of memory"
    copyMem(slot.key, module, module.len)
    copyMem(addr slot.key[module.len + 1], name, name.len)
    copyMem(slot.typeKey, typeKey, typeKey.len)
    slot.size = size
    slot.next = cast[ptr ThreadVarSlot](firstSlot())
    setFirstSlot(slot)
    return slot.data

  proc getListOfModules(cstringArray: ptr pointer): seq[string] =
    var curr = cast[ptr cstring](cstringArray)
    while len(curr[]) > 0:
      result.add($curr[])
      curr = cast[ptr cstring](cast[int64](curr) + sizeof(ptr cstring))

  template cleanup(collection, body) =
    var toDelete: seq[string]
    for name, data in collection.pairs:
      if data.gen < generation:
        toDelete.add(name)
        trace "HCR Cleaning ", astToStr(collection), " :: ", name, " ", data.gen
    for name {.inject.} in toDelete:
      body

  proc cleanupGlobal(module: string, name: string) =
    var g: GlobalVarSym
    if modules[module].globals.take(name, g):
      dealloc g.p

  proc cleanupSymbols(module: string) =
    cleanup modules[module].globals:
      cleanupGlobal(module, name)

    cleanup modules[module].procs:
      modules[module].procs.del(name)

  const KeepsReplacedLibs = defined(gcArc) or defined(gcOrc) or
                            defined(gcAtomicArc) or defined(gcYrc)
    ## With ARC/ORC a string or seq literal is not copied when it is stored:
    ## a global that outlives the reload can point into the constant data of
    ## the library it was set from. Such a library stays loaded.

  proc unloadDll(name: string) =
    when not KeepsReplacedLibs:
      if modules[name].handle != nil:
        unloadLib(modules[name].handle)

  type
    VarLayout = tuple[name: string, size: int, typeKey: string, isThreadVar: bool]

  var layoutsOfLib: seq[VarLayout]

  proc addGlobalLayout(name: cstring, size: int, typeKey: cstring,
                       isThreadVar: bool) {.nimcall.} =
    layoutsOfLib.add(($name, size, $typeKey, isThreadVar))

  proc readLayouts(lib: LibHandle) =
    ## Fills `layoutsOfLib` with the globals and threadvars that the module of
    ## `lib` declares.
    layoutsOfLib.setLen(0)
    cast[proc (add: typeof(addGlobalLayout)) {.nimcall.}](
      checkedSymAddr(lib, "HcrGetGlobalLayouts"))(addGlobalLayout)

  # The layouts of the threadvars of every library loaded so far. The slots of
  # the other threads cannot be seen from here, and a slot stays when its
  # threadvar or its module is removed, so an entry is never removed either.
  var threadVarLayouts = initTable[tuple[module, name: string],
                                   tuple[size: int, typeKey: string]]()

  # A library is loaded from a copy. The copy is named after the process: two
  # programs built into the same nimcache would otherwise write the copy that
  # the other one has loaded, and the other one crashes.
  let processTag = $getCurrentProcessId()
  var copiesOfProcess: seq[string]

  proc copyLib(lib, purpose: string, withGeneration: bool): string =
    ## Copies `lib` to a name of this process and returns that name.
    result = lib & "." & purpose & "." & processTag
    if withGeneration:
      result.add "." & $generation
    result.add "." & dllExt
    copyFileWithPermissions(lib, result)

  when not defined(windows):
    # A loaded library can be removed here; Windows refuses that, so there the
    # copies stay in the nimcache.
    addExitProc(proc () =
      for copy in copiesOfProcess:
        removeFile(copy))

  proc loadDll(name: cstring) {.nimhcr.} =
    let name = $name
    trace "HCR LOADING: ", name.sanitize
    if modules.contains(name):
      unloadDll(name)
    else:
      modules[name] = newModuleDesc()

    # a library that stays loaded is not loaded again under its name
    let copiedName = copyLib(name, "copy",
                             withGeneration = defined(musl) or KeepsReplacedLibs)
    if copiedName notin copiesOfProcess:
      copiesOfProcess.add copiedName

    let lib = loadLib(copiedName)
    assert lib != nil
    modules[name].handle = lib
    modules[name].gen = generation
    modules[name].loadedIn = generation
    modules[name].lastModification = getLastModificationTime(name)

    # update the list of imports by the module
    let getImportsProc = cast[proc (): ptr pointer {.nimcall.}](
      checkedSymAddr(lib, "HcrGetImportedModules"))
    modules[name].imports = getListOfModules(getImportsProc())
    # get the hash of the module
    let getHashProc = cast[proc (): cstring {.nimcall.}](
      checkedSymAddr(lib, "HcrGetSigHash"))
    modules[name].hash = $getHashProc()
    hashToModuleMap[modules[name].hash] = name

    readLayouts(lib)
    for layout in layoutsOfLib:
      if layout.isThreadVar:
        discard threadVarLayouts.hasKeyOrPut((name, layout.name),
                                             (layout.size, layout.typeKey))

    # Remove handlers for this module if reloading - they will be re-registered.
    # In order for them to be re-registered we need to de-register all globals
    # that trigger the registering of handlers through calls to hcrAddEventHandler
    modules[name].handlers.setLen(0)

  proc initHcrData(name: cstring) {.nimhcr.} =
    trace "HCR Hcr init: ", name.sanitize
    cast[proc (h: pointer, gpa: HcrProcGetter) {.nimcall.}](
      checkedSymAddr(modules[$name].handle, "HcrInit000"))(hcrDynlibHandle, getProcAddr)

  proc initTypeInfoGlobals(name: cstring) {.nimhcr.} =
    trace "HCR TypeInfo globals init: ", name.sanitize
    cast[HcrModuleInitializer](checkedSymAddr(modules[$name].handle, "HcrCreateTypeInfos"))()

  proc initPointerData(name: cstring) {.nimhcr.} =
    trace "HCR Dat init: ", name.sanitize
    cast[HcrModuleInitializer](checkedSymAddr(modules[$name].handle, "DatInit000"))()

  proc initGlobalScope(name: cstring) {.nimhcr.} =
    trace "HCR Init000: ", name.sanitize
    # set the currently inited module - necessary for registering the before/after HCR handlers
    currentModule = $name
    cast[HcrModuleInitializer](checkedSymAddr(modules[$name].handle, "Init000"))()

  var modulesToInit: seq[string] = @[]
  var allModulesOrderedByDFS: seq[string] = @[]

  proc recursiveDiscovery(dlls: seq[string]) =
    for curr in dlls:
      if modules.contains(curr):
        # skip updating modules that have already been updated to the latest generation
        if modules[curr].gen >= generation:
          trace "HCR SKIP: ", curr.sanitize, " gen is already: ", modules[curr].gen
          continue
        # skip updating an unmodified module but continue traversing its dependencies
        if modules[curr].lastModification >= getLastModificationTime(curr):
          trace "HCR SKIP (not modified): ", curr.sanitize, " ", modules[curr].lastModification.sanitize
          # update generation so module doesn't get collected
          modules[curr].gen = generation
          # recurse to imported modules - they might be changed
          recursiveDiscovery(modules[curr].imports)
          allModulesOrderedByDFS.add(curr)
          continue
      loadDll(curr.cstring)
      # first load all dependencies of the current module and init it after that
      recursiveDiscovery(modules[curr].imports)

      allModulesOrderedByDFS.add(curr)
      modulesToInit.add(curr)

  proc initModules() =
    # first init the pointers to hcr functions and also do the registering of typeinfo globals
    for curr in modulesToInit:
      initHcrData(curr.cstring)
      initTypeInfoGlobals(curr.cstring)
    # for now system always gets fully inited before any other module (including when reloading)
    initPointerData(system.cstring)
    initGlobalScope(system.cstring)
    # proceed with the DatInit calls - for all modules - including the main one!
    for curr in allModulesOrderedByDFS:
      if curr != system:
        initPointerData(curr.cstring)
    mainDatInit()
    # execute top-level code (in global scope)
    for curr in modulesToInit:
      if curr != system:
        initGlobalScope(curr.cstring)
    # cleanup old symbols which are gone now
    for curr in modulesToInit:
      cleanupSymbols(curr)

  proc hcrInit*(moduleList: ptr pointer, main, sys: cstring,
                datInit: HcrModuleInitializer, handle: pointer, gpa: HcrProcGetter) {.nimhcr.} =
    trace "HCR INITING: ", main.sanitize, " gen: ", generation
    # initialize globals
    root = $main
    system = $sys
    mainDatInit = datInit
    hcrDynlibHandle = handle
    getProcAddr = gpa
    # the root is already added and we need it because symbols from it will also be registered in the HCR system
    modules[root].imports = getListOfModules(moduleList)
    modules[root].gen = high(int) # something huge so it doesn't get collected
    # recursively initialize all modules
    recursiveDiscovery(modules[root].imports)
    initModules()
    # the next module to be inited will be the root
    currentModule = root

  proc isNewerOnDisk(module: string): bool =
    modules[module].lastModification < getLastModificationTime(module)

  proc hcrHasModuleChanged*(moduleHash: string): bool {.nimhcr.} =
    ## Before a reload, whether the module's library was rebuilt. In the
    ## `afterCodeReload` handlers, whether that reload loaded it: by then the
    ## library on disk is the loaded one.
    let module = hashToModuleMap[moduleHash]
    return isNewerOnDisk(module) or
      (runningAfterHandlers and modules[module].loadedIn == generation)

  proc hcrReloadNeeded*(): bool {.nimhcr.} =
    for _, module in hashToModuleMap:
      if isNewerOnDisk(module):
        return true
    return false

  proc collectLayoutChanges(dlls: seq[string], seen: var HashSet[string],
                            changes: var seq[string]) =
    # Walks the modules like `recursiveDiscovery`, but loads each rebuilt
    # library only under a temporary name and runs none of its code except
    # `HcrGetGlobalLayouts` and `HcrGetImportedModules`.
    for curr in dlls:
      if seen.containsOrIncl(curr): continue
      if modules.contains(curr) and not isNewerOnDisk(curr):
        collectLayoutChanges(modules[curr].imports, seen, changes)
        continue
      let copiedName = copyLib(curr, "check", withGeneration = true)
      let lib = loadLib(copiedName)
      if lib == nil:
        changes.add "the library '" & curr & "' cannot be loaded"
        removeFile(copiedName)
        continue
      readLayouts(lib)
      for (name, size, typeKey, isThreadVar) in layoutsOfLib:
        var old: tuple[size: int, typeKey: string]
        if isThreadVar:
          old = threadVarLayouts.getOrDefault((curr, name))
        elif modules.contains(curr) and modules[curr].globals.hasKey(name):
          let global = modules[curr].globals[name]
          old = (global.size, global.typeKey)
        if layoutChanged(old.size, cstring old.typeKey, size, cstring typeKey):
          changes.add "the type of " & (if isThreadVar: "threadvar" else: "global") &
            " '" & name & "' in module '" & curr & "' changed (size " &
            $old.size & " -> " & $size & ")"
      let imports = getListOfModules(cast[proc (): ptr pointer {.nimcall.}](
        checkedSymAddr(lib, "HcrGetImportedModules"))())
      unloadLib(lib)
      removeFile(copiedName)
      collectLayoutChanges(imports, seen, changes)

  var refusal: string

  proc hcrCheckCodeReload*(): cstring {.nimhcr.} =
    ## Before `hcrPerformCodeReload`: why the reload cannot keep the memory of
    ## the globals and threadvars, one reason per line, or "" when it can. Nothing has been
    ## reloaded yet, so the program can go on with the old code.
    var seen = initHashSet[string]()
    var changes: seq[string]
    collectLayoutChanges(modules[root].imports, seen, changes)
    refusal = changes.join("\n")
    result = cstring(refusal)

  proc hcrPerformCodeReload*() {.nimhcr.} =
    if not hcrReloadNeeded():
      trace "HCR - no changes"
      return

    # We disable the GC during the reload, because the reloading procedures
    # will replace type info objects and GC marker procs. This seems to create
    # problems when the GC is executed while the reload is underway.
    # Future versions of NIMHCR won't use the GC, because all globals and the
    # metadata needed to access them will be placed in shared memory, so they
    # can be manipulated from external programs without reloading.
    when declared(GC_disable):
      GC_disable()
      defer: GC_enable()
    elif declared(GC_disableOrc):
      GC_disableOrc()
      defer: GC_enableOrc()

    inc(generation)
    trace "HCR RELOADING: ", generation

    var traversedHandlerModules = initHashSet[string]()

    proc recursiveExecuteHandlers(isBefore: bool, module: string) =
      # do not process an already traversed module
      if traversedHandlerModules.containsOrIncl(module): return
      traversedHandlerModules.incl module
      # first recurse to do a DFS traversal
      for curr in modules[module].imports:
        recursiveExecuteHandlers(isBefore, curr)
      # and then execute the handlers - from leaf modules all the way up to the root module
      for curr in modules[module].handlers:
        if curr.isBefore == isBefore:
         curr.cb()

    # first execute the before reload handlers
    traversedHandlerModules.clear()
    recursiveExecuteHandlers(true, root)

    # do the reloading
    modulesToInit = @[]
    allModulesOrderedByDFS = @[]
    recursiveDiscovery(modules[root].imports)
    initModules()

    # execute the after reload handlers
    traversedHandlerModules.clear()
    runningAfterHandlers = true
    try:
      recursiveExecuteHandlers(false, root)
    finally:
      runningAfterHandlers = false

    # collecting no longer referenced modules - based on their generation
    cleanup modules:
      cleanupSymbols(name)
      unloadDll(name)
      hashToModuleMap.del(modules[name].hash)
      modules.del(name)

  proc hcrAddEventHandler*(isBefore: bool, cb: proc () {.nimcall.}) {.nimhcr.} =
    modules[currentModule].handlers.add(
      (isBefore: isBefore, cb: cb))

  proc hcrAddModule*(module: cstring) {.nimhcr.} =
    if not modules.contains($module):
      modules[$module] = newModuleDesc()

  proc hcrGeneration*(): int {.nimhcr.} =
    generation

  proc hcrMarkGlobals*() {.compilerproc, exportc, dynlib, nimcall, gcsafe.} =
    # This is gcsafe, because it will be registered
    # only in the GC of the main thread.
    {.gcsafe.}:
      for _, module in modules:
        for _, global in module.globals:
          if global.markerProc != nil:
            global.markerProc()

elif defined(hotcodereloading) or defined(testNimHcr):
  when not defined(js):
    const
      nimhcrLibname = when defined(windows): "nimhcr." & dllExt
                      elif defined(macosx): "libnimhcr." & dllExt
                      else: "libnimhcr." & dllExt

    {.pragma: nimhcr, compilerproc, importc, dynlib: nimhcrLibname.}

    proc hcrRegisterProc*(module: cstring, name: cstring, fn: pointer): pointer {.nimhcr.}

    proc hcrGetProc*(module: cstring, name: cstring): pointer {.nimhcr.}

    proc hcrRegisterGlobal*(module: cstring, name: cstring, size: Natural,
                            typeKey: cstring, gcMarker: HcrGcMarkerProc,
                            outPtr: ptr pointer): bool {.nimhcr.}
    proc hcrGetGlobal*(module: cstring, name: cstring): pointer {.nimhcr.}

    proc hcrGetThreadVar*(module: cstring, name: cstring, size: int,
                          typeKey: cstring): pointer {.nimhcr.}

    proc hcrInit*(moduleList: ptr pointer,
                  main, sys: cstring,
                  datInit: HcrModuleInitializer,
                  handle: pointer,
                  gpa: HcrProcGetter) {.nimhcr.}

    proc hcrAddModule*(module: cstring) {.nimhcr.}

    proc hcrHasModuleChanged*(moduleHash: string): bool {.nimhcr.}

    proc hcrReloadNeeded*(): bool {.nimhcr.}

    proc hcrCheckCodeReload*(): cstring {.nimhcr.}

    proc hcrPerformCodeReload*() {.nimhcr.}

    proc hcrAddEventHandler*(isBefore: bool, cb: proc () {.nimcall.}) {.nimhcr.}

    proc hcrMarkGlobals*() {.raises: [], nimhcr, nimcall, gcsafe.}

    when declared(nimRegisterGlobalMarker):
      nimRegisterGlobalMarker(cast[GlobalMarkerProc](hcrMarkGlobals))

  else:
    proc hcrHasModuleChanged*(moduleHash: string): bool =
      # TODO
      false

    proc hcrAddEventHandler*(isBefore: bool, cb: proc () {.nimcall.}) =
      # TODO
      discard

