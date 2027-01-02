/* The companion receives an absolute deadline in CPython time.monotonic()
   seconds. On macOS the clock used to wait locally includes suspension,
   while the companion's mach_absolute_time clock does not. */
#if !defined(__APPLE__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#ifdef __APPLE__
#include <mach/kern_return.h>
#include <mach/mach_time.h>
#else
#include <time.h>
#endif

CAMLprim value caml_masc_radio_voice_monotonic_seconds(value unit)
{
  CAMLparam1(unit);
  double seconds;
#ifdef __APPLE__
  mach_timebase_info_data_t scale;
  if (mach_timebase_info(&scale) != KERN_SUCCESS || scale.denom == 0)
    CAMLreturn(caml_copy_double(-1.0));
  seconds = ((double)mach_absolute_time() * scale.numer / scale.denom) / 1e9;
#else
  struct timespec now;
  if (clock_gettime(CLOCK_MONOTONIC, &now) != 0)
    CAMLreturn(caml_copy_double(-1.0));
  seconds = (double)now.tv_sec + (double)now.tv_nsec / 1e9;
#endif
  CAMLreturn(caml_copy_double(seconds));
}
