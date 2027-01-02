#include <stdarg.h>
#include <stddef.h>

enum color { red, green };
typedef struct pair { int a, b; } pair;
typedef void* handle;
typedef int (*callback)(int);

static inline int takeInt(int a) { return a; }
static inline int takeUnsigned(unsigned a) { return (int)a; }
static inline int takeLong(long a) { return (int)a; }
static inline int takeLongLong(long long a) { return (int)a; }
static inline int takeSize(size_t a) { return (int)a; }
static inline int takePtrdiff(ptrdiff_t a) { return (int)a; }
static inline int takeEnum(enum color a) { return (int)a; }
static inline int takeChar(unsigned char a) { return a; }
static inline int takeFloat(float a) { return (int)a; }
static inline int takeDouble(double a) { return (int)a; }
static inline int takePositive(int a)
#if defined(__clang__)
  __attribute__((diagnose_if(a <= 0, "expected a positive argument", "error")))
#endif
{
  return a;
}
static inline int takeVoidPtr(void* a) { return *(int*)a; }
static inline int takeConstPtr(const int* a) { return *a; }
static inline int takeStr(const char* a) { return a[0]; }
static inline int takeHandle(handle a) { return a != NULL; }
static inline int takeCallback(callback a) { return a(7); }
static inline int takePair(pair a) { return a.a + a.b; }
static inline int takeArray(const int* a, ptrdiff_t len) { return a[len - 1]; }
static inline int takeMany(int a, long long b, double c, const char* d, short e) {
  return a + (int)b + (int)c + d[0] + e;
}
static inline int takeSix(int a, int b, int c, int d, int e, int f) {
  return a + b + c + d + e + f;
}
static inline int takeVariadic(int n, ...) {
  va_list ap;
  int result;
  va_start(ap, n);
  result = va_arg(ap, int);
  va_end(ap);
  return result;
}
#define takeMacro(a) ((int)(a))
