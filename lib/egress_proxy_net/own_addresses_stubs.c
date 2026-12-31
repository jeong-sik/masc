#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/unixsupport.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <ifaddrs.h>

/* The octets of every IPv4 and IPv6 address on a network interface, each with
   the octets of its netmask. A netmask the system leaves out is empty. */
CAMLprim value masc_own_address_octets(value unit) {
  CAMLparam1(unit);
  CAMLlocal5(found, octets, mask, pair, cell);
  struct ifaddrs *interfaces;
  if (getifaddrs(&interfaces) != 0) caml_uerror("getifaddrs", Nothing);
  found = Val_emptylist;
  for (struct ifaddrs *at = interfaces; at != NULL; at = at->ifa_next) {
    if (at->ifa_addr == NULL) continue;
    if (at->ifa_addr->sa_family == AF_INET) {
      struct sockaddr_in *v4 = (struct sockaddr_in *)at->ifa_addr;
      struct sockaddr_in *m4 = (struct sockaddr_in *)at->ifa_netmask;
      octets = caml_alloc_initialized_string(4, (const char *)&v4->sin_addr);
      mask = m4 == NULL ? caml_alloc_string(0)
        : caml_alloc_initialized_string(4, (const char *)&m4->sin_addr);
    } else if (at->ifa_addr->sa_family == AF_INET6) {
      struct sockaddr_in6 *v6 = (struct sockaddr_in6 *)at->ifa_addr;
      struct sockaddr_in6 *m6 = (struct sockaddr_in6 *)at->ifa_netmask;
      octets = caml_alloc_initialized_string(16, (const char *)&v6->sin6_addr);
      mask = m6 == NULL ? caml_alloc_string(0)
        : caml_alloc_initialized_string(16, (const char *)&m6->sin6_addr);
    } else {
      continue;
    }
    pair = caml_alloc_small(2, 0);
    Field(pair, 0) = octets;
    Field(pair, 1) = mask;
    cell = caml_alloc_small(2, Tag_cons);
    Field(cell, 0) = pair;
    Field(cell, 1) = found;
    found = cell;
  }
  freeifaddrs(interfaces);
  CAMLreturn(found);
}
