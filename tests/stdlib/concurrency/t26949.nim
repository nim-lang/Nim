discard """
  matrix: "--cc:vcc --mm:refc; --cc:vcc --mm:orc"
  targets: "c cpp"
  disabled: "linux"
  disabled: "bsd"
  disabled: "osx"
  disabled: "unix"
  disabled: "posix"
"""

# bug #26949: `fence` and `signalFence` were not exported for Visual C++ and
# their importc pattern produced invalid C code.
import std/atomics

fence(moRelaxed)
fence(moConsume)
fence(moAcquire)
fence(moRelease)
fence(moAcquireRelease)
fence(moSequentiallyConsistent)

signalFence(moRelaxed)
signalFence(moConsume)
signalFence(moAcquire)
signalFence(moRelease)
signalFence(moAcquireRelease)
signalFence(moSequentiallyConsistent)
