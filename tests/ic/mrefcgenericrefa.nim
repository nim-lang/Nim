type
  FutureBase* = ref object of RootObj
    child*: FutureBase
  Future*[T] = ref object of FutureBase
    value*: T
  RaisesFuture*[T] = ref object of Future[T]

proc mkRaises*(): RaisesFuture[int] = RaisesFuture[int]()
