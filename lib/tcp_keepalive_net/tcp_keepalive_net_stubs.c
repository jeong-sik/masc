#include <caml/mlvalues.h>
#include <caml/unixsupport.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>

/* The time without traffic before the first probe, in seconds. */
#ifdef __APPLE__
#define MASC_TCP_QUIET TCP_KEEPALIVE
#else
#define MASC_TCP_QUIET TCP_KEEPIDLE
#endif

static void set_option(int fd, int level, int name, int number) {
  if (setsockopt(fd, level, name, &number, sizeof number) < 0)
    caml_uerror("setsockopt", Nothing);
}

/* The switch goes first and the quiet time last. Setting the quiet time is what
   starts the timer, and macOS starts it with the host's own two hours while the
   switch is off. Turning the switch on later does not start it again. */
CAMLprim value masc_tcp_keepalive_set(value socket, value every_s, value probes) {
  int fd = Int_val(socket);
  set_option(fd, SOL_SOCKET, SO_KEEPALIVE, 1);
  set_option(fd, IPPROTO_TCP, TCP_KEEPINTVL, Int_val(every_s));
  set_option(fd, IPPROTO_TCP, TCP_KEEPCNT, Int_val(probes));
  set_option(fd, IPPROTO_TCP, MASC_TCP_QUIET, Int_val(every_s));
  return Val_unit;
}
