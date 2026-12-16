import ./m26976a

type Lamp* = object

# top-level code, runs before the main module's init
inc started()[]
history()[].add 2

proc bump*() =
  inc counterOf[Lamp]()[]
  greeting()[].add "!"
  inc perThread()[]
  inc started()[]
