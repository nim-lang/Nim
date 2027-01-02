discard """
  targets: "cpp"
  output: "34"
"""

# bug #19359: a generic wrapper around a non-template importcpp type must not
# turn the C++ type into a template instantiation

type
  RawTensor {.header: "19359.h", importcpp: "torch::Tensor".} = object
    dummy: cint
  Tensor[T] = distinct RawTensor

func toTensor[T](oa: openArray[T]): Tensor[T] =
  discard

var a = @[1, 2, 3, 4, 5, 6].toTensor()
echo RawTensor(a).dummy
