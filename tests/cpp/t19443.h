#pragma once
#include <set>

// Every constructor and destructor is recorded by address, so a hook or a
// destructor that runs on something that was never constructed is noticed.
struct Tracker {
  std::set<const void*> live;
  int errors = 0, defaults = 0, assigns = 0;
};
inline Tracker& tracker() { static Tracker t; return t; }

class Tracked {
public:
  int id;
  Tracked(): id(0) { ++tracker().defaults; born(); }
  explicit Tracked(int i): id(i) { born(); }
  Tracked(const Tracked& other): id(other.id) { check(&other); born(); }
  ~Tracked() { if (!tracker().live.erase(this)) ++tracker().errors; }
  static void check(const void* p) { if (!tracker().live.count(p)) ++tracker().errors; }
#ifndef T19443_PUBLIC_ASSIGN
private:
#endif
  Tracked& operator=(const Tracked& other) { ++tracker().assigns; id = other.id; return *this; }
private:
  void born() {
    bool isNew = tracker().live.insert(this).second;
#ifndef T19443_CAPTURED // the C++ destructor does not run for a closure's environment
    if (!isNew) ++tracker().errors;
#endif
  }
};
struct TrackedPair {
  Tracked a, b;
  TrackedPair(int i, int j): a(i), b(j) {}
};
inline Tracked makeTracked(int i) { if (i < 0) throw i; return Tracked(i); }
inline void resetTracked(Tracked& t) { Tracked::check(&t); t.id = 0; }
inline void checkTracked(const Tracked& t) { Tracked::check(&t); }
inline int liveTracked() { return (int)tracker().live.size(); }
inline int errorsTracked() { return tracker().errors; }
inline int defaultsTracked() { return tracker().defaults; }
