import minlineglobala

type Lamp* = object

# top-level code, runs before the main module's init
inc started()[]

proc bump*() =
  inc started()[]
  inc counterOf[Lamp]()[]
