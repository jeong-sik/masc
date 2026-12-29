#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#ifdef __APPLE__
#include <sys/attr.h>
#include <uuid/uuid.h>
#endif
#include <caml/alloc.h>
#include <caml/fail.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/signals.h>
#include <caml/unixsupport.h>

/* Like the shared-audit directory boundary: canonical root, then no-follow
   descriptor-relative components. Never resolve a replacement symlink. */

/* An OCaml string is length-delimited but strdup is not: an embedded NUL
   would silently truncate the path the descriptor boundary walks. The check
   itself is the runtime's caml_string_is_c_safe (mlvalues.h). */
static void require_c_safe(value s, const char *field)
{
  if (!caml_string_is_c_safe(s)) caml_invalid_argument(field);
}

static value open_directory_at(value v_parent, value v_path, int access_mode)
{
  CAMLparam2(v_parent, v_path);
  require_c_safe(v_path, "owned directory: path holds a NUL byte");
  char *path = caml_stat_strdup(String_val(v_path));
  int parent = Int_val(v_parent), result, saved_errno;
  caml_enter_blocking_section();
  result = openat(parent, path, access_mode | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  saved_errno = errno;
  caml_leave_blocking_section();
  caml_stat_free(path);
  if (result == -1) { errno = saved_errno; uerror("openat", v_path); }
  CAMLreturn(Val_int(result));
}

CAMLprim value caml_masc_owned_directory_open(value v_parent, value v_path)
{
  return open_directory_at(v_parent, v_path, O_RDONLY);
}

/* Opening a file by name requires search permission on its parents.
   Directory enumeration and the existing inventory operations still use
   readable handles. Keep the search-only walk on the same no-follow path. */
CAMLprim value caml_masc_owned_directory_search(value v_parent, value v_path)
{
#if defined(O_PATH)
  return open_directory_at(v_parent, v_path, O_PATH);
#elif defined(O_SEARCH)
  return open_directory_at(v_parent, v_path, O_SEARCH);
#else
#error "descriptor-relative traversal requires O_PATH or O_SEARCH"
#endif
}

CAMLprim value caml_masc_owned_directory_search_root(value v_path)
{
  CAMLparam1(v_path);
  CAMLreturn(caml_masc_owned_directory_search(Val_int(AT_FDCWD), v_path));
}

/* On Darwin realpath returns the stored spelling, even for a different
   case or Unicode normalization. Get the name *before* following a link,
   so each spelling of that link has the same key as a physical component.
   No directory enumeration or read permission on the parent is needed. */
CAMLprim value caml_masc_owned_stored_name(value v_parent, value v_name)
{
  CAMLparam2(v_parent, v_name);
#ifdef __APPLE__
  require_c_safe(v_name, "owned name holds a NUL byte");
  struct attrlist attrs = { .bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_NAME };
  struct { uint32_t length; attrreference_t ref; char text[PATH_MAX]; } entry = {0};
  int parent = Int_val(v_parent), saved_errno = 0;
  char *name = caml_stat_strdup(String_val(v_name));
  caml_enter_blocking_section();
  if (getattrlistat(parent, name, &attrs, &entry, sizeof(entry), FSOPT_NOFOLLOW) < 0)
    saved_errno = errno;
  else if (entry.length > sizeof(entry) || entry.ref.attr_dataoffset != sizeof(entry.ref) ||
           entry.ref.attr_length < 2 || entry.ref.attr_length > sizeof(entry.text) ||
           sizeof(entry.length) + sizeof(entry.ref) + entry.ref.attr_length > entry.length ||
           entry.text[entry.ref.attr_length - 1] != '\0')
    saved_errno = EINVAL;
  else if (strcmp(name, entry.text) != 0) {
    struct stat a, b;
    if (fstatat(parent, name, &a, AT_SYMLINK_NOFOLLOW) < 0 ||
        fstatat(parent, entry.text, &b, AT_SYMLINK_NOFOLLOW) < 0)
      saved_errno = errno;
    else if (a.st_dev != b.st_dev || a.st_ino != b.st_ino)
      saved_errno = EINVAL;
  }
  caml_leave_blocking_section();
  caml_stat_free(name);
  if (saved_errno) { errno = saved_errno; uerror("getattrlistat", v_name); }
  CAMLreturn(caml_alloc_initialized_string(entry.ref.attr_length - 1, entry.text));
#else
  CAMLreturn(v_name);
#endif
}

/* The UUID of the volume that holds an open directory. Ask which attributes
   came back: a filesystem without a UUID answers a plain request with EINVAL,
   as it does a wrong one. A nil UUID names no volume. */
CAMLprim value caml_masc_owned_directory_volume_uuid(value v_fd)
{
  CAMLparam1(v_fd);
#ifdef __APPLE__
  CAMLlocal1(uuid);
  struct attrlist attrs = {
    .bitmapcount = ATTR_BIT_MAP_COUNT,
    .commonattr = ATTR_CMN_RETURNED_ATTRS,
    .volattr = ATTR_VOL_INFO | ATTR_VOL_UUID,
  };
  struct { uint32_t length; attribute_set_t returned; uuid_t uuid; } entry = {0};
  int fd = Int_val(v_fd), result, saved_errno;
  caml_enter_blocking_section();
  result = fgetattrlist(fd, &attrs, &entry, sizeof(entry), 0);
  saved_errno = errno;
  caml_leave_blocking_section();
  if (result == -1) {
    if (saved_errno == ENOTSUP) CAMLreturn(Val_none);
    errno = saved_errno;
    uerror("fgetattrlist", Nothing);
  }
  size_t bitmap_end = sizeof(entry.length) + sizeof(entry.returned);
  if (entry.length < bitmap_end || entry.length > sizeof(entry)) {
    errno = EIO;
    uerror("fgetattrlist", Nothing);
  }
  if (!(entry.returned.volattr & ATTR_VOL_UUID)) CAMLreturn(Val_none);
  if (entry.length < bitmap_end + sizeof(entry.uuid)) {
    errno = EIO;
    uerror("fgetattrlist", Nothing);
  }
  if (uuid_is_null(entry.uuid)) CAMLreturn(Val_none);
  uuid = caml_alloc_initialized_string(sizeof(entry.uuid), (const char *)entry.uuid);
  CAMLreturn(caml_alloc_some(uuid));
#else
  CAMLreturn(Val_none);
#endif
}

/* Read the leaf in the directory we opened. A full buffer may be a
   truncated destination: it must never be interpreted as a path. */
CAMLprim value caml_masc_owned_read_link(value v_parent, value v_name)
{
  CAMLparam2(v_parent, v_name);
  CAMLlocal1(result);
  require_c_safe(v_name, "owned link: name holds a NUL byte");
  int parent = Int_val(v_parent);
  for (size_t capacity = PATH_MAX; ; capacity *= 2) {
    char *buffer = caml_stat_alloc(capacity);
    char *name = caml_stat_strdup(String_val(v_name));
    caml_enter_blocking_section();
    ssize_t length = readlinkat(parent, name, buffer, capacity);
    int saved_errno = errno;
    caml_leave_blocking_section();
    caml_stat_free(name);
    if (length >= 0 && (size_t)length < capacity) {
      result = caml_alloc_initialized_string((mlsize_t)length, buffer);
      caml_stat_free(buffer);
      CAMLreturn(result);
    }
    caml_stat_free(buffer);
    if (length < 0 || capacity > SSIZE_MAX / 2) {
      errno = length < 0 ? saved_errno : ENAMETOOLONG;
      uerror("readlinkat", v_name);
    }
  }
}

CAMLprim value caml_masc_owned_directory_root(value v_path)
{
  CAMLparam1(v_path);
  CAMLreturn(caml_masc_owned_directory_open(Val_int(AT_FDCWD), v_path));
}

CAMLprim value caml_masc_owned_entry_open(value v_parent, value v_name)
{
  CAMLparam2(v_parent, v_name);
  require_c_safe(v_name, "owned entry: name holds a NUL byte");
  char *name = caml_stat_strdup(String_val(v_name));
  int parent = Int_val(v_parent), result, saved_errno;
  caml_enter_blocking_section();
  struct stat observed;
  result = fstatat(parent, name, &observed, AT_SYMLINK_NOFOLLOW);
  if (result == 0 && !S_ISREG(observed.st_mode) && !S_ISDIR(observed.st_mode)) {
    errno = EINVAL; result = -1;
  }
  if (result == 0)
    result = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
  saved_errno = errno;
  caml_leave_blocking_section();
  caml_stat_free(name);
  if (result == -1) { errno = saved_errno; uerror("openat", v_name); }
  CAMLreturn(Val_int(result));
}

enum entry_kind { ENTRY_REGULAR, ENTRY_DIRECTORY, ENTRY_INSPECT };
struct inventory_name {
  struct inventory_name *next;
  enum entry_kind kind;
  char name[];
};

/* Regular descriptors only; the open boundary rejects other kinds. Copy into
   stable native storage while the runtime lock is released. Never seek the
   shared descriptor cursor, including for concurrent range readers. */
CAMLprim value caml_masc_owned_reader_pread(value v_fd, value v_offset, value v_length)
{
  CAMLparam3(v_fd, v_offset, v_length);
  CAMLlocal1(result);
  int fd = Int_val(v_fd);
  intnat length = Long_val(v_length);
  int64_t offset = Int64_val(v_offset);
  if (length < 0 || offset < 0 || (int64_t)(off_t)offset != offset)
    caml_invalid_argument("owned reader range");
  char *buffer = caml_stat_alloc(length > 0 ? (asize_t)length : 1);
  ssize_t n;
  int saved_errno;
  caml_enter_blocking_section();
  do { n = pread(fd, buffer, (size_t)length, (off_t)offset); } while (n < 0 && errno == EINTR);
  saved_errno = errno;
  caml_leave_blocking_section();
  if (n < 0) { caml_stat_free(buffer); errno = saved_errno; uerror("pread", Nothing); }
  result = caml_alloc_initialized_string((mlsize_t)n, buffer);
  caml_stat_free(buffer);
  CAMLreturn(result);
}

/* A duplicated descriptor owns the DIR stream, so closedir cannot close the
   caller's descriptor used for fstat and chain validation. */
static value read_directory_entries(value v_fd, int typed,
                                    value regular, value dir, value inspect)
{
  CAMLparam4(v_fd, regular, dir, inspect);
  CAMLlocal4(result, cell, name, entry_value);
  struct inventory_name *names = NULL;
  int saved_errno = 0;
  caml_enter_blocking_section();
  int duplicate = fcntl(Int_val(v_fd), F_DUPFD_CLOEXEC, 0);
  DIR *directory = duplicate == -1 ? NULL : fdopendir(duplicate);
  if (directory == NULL) {
    saved_errno = errno;
    if (duplicate != -1) close(duplicate);
  } else {
    /* dup shares the directory offset. Each inventory read starts at the
       beginning, including aliases that enumerate the held root again. */
    rewinddir(directory);
    for (;;) {
      errno = 0;
      struct dirent *entry = readdir(directory);
      if (entry == NULL) { saved_errno = errno; break; }
      if (typed && (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, ".."))) continue;
      size_t length = strlen(entry->d_name);
      if (length > SIZE_MAX - sizeof(struct inventory_name) - 1) {
        saved_errno = EOVERFLOW; break;
      }
      struct inventory_name *item = malloc(sizeof *item + length + 1);
      if (item == NULL) { saved_errno = ENOMEM; break; }
      item->kind = ENTRY_INSPECT;
#if defined(DT_REG) && defined(DT_DIR)
      if (entry->d_type == DT_REG) item->kind = ENTRY_REGULAR;
      if (entry->d_type == DT_DIR) item->kind = ENTRY_DIRECTORY;
#endif
      memcpy(item->name, entry->d_name, length + 1);
      item->next = names;
      names = item;
    }
    if (closedir(directory) == -1 && saved_errno == 0) saved_errno = errno;
  }
  caml_leave_blocking_section();
  if (saved_errno != 0) {
    while (names != NULL) {
      struct inventory_name *next = names->next;
      free(names); names = next;
    }
    errno = saved_errno; uerror("readdir", Nothing);
  }
  result = Val_emptylist;
  while (names != NULL) {
    struct inventory_name *next = names->next;
    name = caml_copy_string(names->name);
    if (typed) {
      entry_value = caml_alloc(2, 0);
      Store_field(entry_value, 0, name);
      Store_field(entry_value, 1, names->kind == ENTRY_REGULAR ? regular :
                                  names->kind == ENTRY_DIRECTORY ? dir : inspect);
    } else {
      entry_value = name;
    }
    free(names); names = next;
    cell = caml_alloc(2, 0);
    Store_field(cell, 0, entry_value); Store_field(cell, 1, result);
    result = cell;
  }
  CAMLreturn(result);
}

CAMLprim value caml_masc_owned_directory_names(value v_fd)
{
  return read_directory_entries(v_fd, 0, Val_unit, Val_unit, Val_unit);
}

CAMLprim value caml_masc_directory_entries(value v_fd, value regular, value dir, value inspect)
{
  return read_directory_entries(v_fd, 1, regular, dir, inspect);
}
