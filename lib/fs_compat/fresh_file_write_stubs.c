#include <sys/resource.h>
#include <caml/mlvalues.h>
#include <caml/memory.h>
#include <caml/unixsupport.h>

/* A write beyond the soft file-size limit can terminate the entire server
   before an OCaml exception is possible. On Darwin it is process-directed.
   Observe the inherited limit without changing any signal dispositions. */
CAMLprim value masc_fresh_file_size_limit(value unit)
{
  CAMLparam1(unit);
  struct rlimit limit;
  if (getrlimit(RLIMIT_FSIZE, &limit) < 0)
    uerror("getrlimit", Nothing);
  if (limit.rlim_cur == RLIM_INFINITY || limit.rlim_cur > (rlim_t)Max_long)
    CAMLreturn(Val_long(Max_long));
  CAMLreturn(Val_long(limit.rlim_cur));
}
