/* bug #18694: needs the generated header to include t18694_foo.h itself */
#include "m18694.h"

int use18694(Foobar* f) {
  return f->x;
}
