#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif
#include <errno.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/unixsupport.h>

/* The caller holds the parent. The path must name exactly one child. */
CAMLprim value masc_install_mkdir_child(value parent, value child)
{
  CAMLparam2(parent, child);
  const char *name = String_val(child);
  if (!*name || strlen(name) != caml_string_length(child) ||
      strchr(name, '/') || !strcmp(name, ".") || !strcmp(name, ".."))
    caml_unix_error(EINVAL, "mkdirat", child);
  if (mkdirat(Int_val(parent), name, 0700) != 0)
    uerror("mkdirat", child);
  CAMLreturn(Val_unit);
}

CAMLprim value masc_radio_max_socket_bytes(value unused)
{
  (void)unused;
  return Val_long(sizeof(((struct sockaddr_un *)0)->sun_path) - 1);
}

/* Retention order must distinguish releases published within one clock
   tick of the floating point Unix.stats timestamp. */
CAMLprim value masc_radio_directory_mtime(value path)
{
  CAMLparam1(path);
  CAMLlocal2(result, seconds);
  struct stat st;
  if (strlen(String_val(path)) != caml_string_length(path))
    caml_unix_error(EINVAL, "lstat", path);
  if (lstat(String_val(path), &st) < 0)
    uerror("lstat", path);
  if (!S_ISDIR(st.st_mode))
    caml_unix_error(ENOTDIR, "lstat", path);
#if defined(__APPLE__)
  struct timespec timestamp = st.st_mtimespec;
#else
  struct timespec timestamp = st.st_mtim;
#endif
  seconds = caml_copy_int64(timestamp.tv_sec);
  result = caml_alloc_tuple(2);
  Store_field(result, 0, seconds);
  Store_field(result, 1, Val_long(timestamp.tv_nsec));
  CAMLreturn(result);
}
