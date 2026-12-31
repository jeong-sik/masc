#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/unixsupport.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <ifaddrs.h>

/* Every IPv4 and IPv6 address on a network interface: the interface's name,
   the octets of the address, and those of its netmask. The netmask is empty
   when the system leaves it out, and always for IPv4: nothing here uses that
   one, and macOS ends it before its trailing zeros. */
CAMLprim value masc_own_address_octets(value unit) {
  CAMLparam1(unit);
  CAMLlocal5(found, octets, mask, name, one);
  CAMLlocal1(cell);
  struct ifaddrs *interfaces;
  if (getifaddrs(&interfaces) != 0) caml_uerror("getifaddrs", Nothing);
  found = Val_emptylist;
  for (struct ifaddrs *at = interfaces; at != NULL; at = at->ifa_next) {
    if (at->ifa_addr == NULL) continue;
    if (at->ifa_addr->sa_family == AF_INET) {
      struct sockaddr_in *v4 = (struct sockaddr_in *)at->ifa_addr;
      octets = caml_alloc_initialized_string(4, (const char *)&v4->sin_addr);
      mask = caml_alloc_string(0);
    } else if (at->ifa_addr->sa_family == AF_INET6) {
      struct sockaddr_in6 *v6 = (struct sockaddr_in6 *)at->ifa_addr;
      struct sockaddr_in6 *m6 = (struct sockaddr_in6 *)at->ifa_netmask;
      octets = caml_alloc_initialized_string(16, (const char *)&v6->sin6_addr);
      mask = m6 == NULL ? caml_alloc_string(0)
        : caml_alloc_initialized_string(16, (const char *)&m6->sin6_addr);
    } else {
      continue;
    }
    name = caml_copy_string(at->ifa_name);
    one = caml_alloc_small(3, 0);
    Field(one, 0) = name;
    Field(one, 1) = octets;
    Field(one, 2) = mask;
    cell = caml_alloc_small(2, Tag_cons);
    Field(cell, 0) = one;
    Field(cell, 1) = found;
    found = cell;
  }
  freeifaddrs(interfaces);
  CAMLreturn(found);
}
