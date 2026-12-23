#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/signals.h>
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#endif

/* The constructors of [Mac_login_session.standing], in their order:
 * 0 = Inside, 1 = Outside, 2 = Not_mac.
 * CGSession.h: the dictionary is NULL "if the caller is not running within a
 * Quartz GUI session or the window server is disabled". A process that lost
 * its route to macOS services gets NULL too. */
CAMLprim value masc_mac_login_session_standing(value unit) {
  CAMLparam1(unit);
  int standing = 2;
#ifdef __APPLE__
  caml_enter_blocking_section();
  CFDictionaryRef session = CGSessionCopyCurrentDictionary();
  standing = session ? 0 : 1;
  if (session) CFRelease(session);
  caml_leave_blocking_section();
#endif
  CAMLreturn(Val_int(standing));
}
