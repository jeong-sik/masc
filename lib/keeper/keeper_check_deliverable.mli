(** [deliverable.tar]: the files a group check sees (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3).

    The same files always make the same bytes, so the archive's digest names
    what was checked: entries are sorted by path, and every header has the
    same owner, mode and time. A later submission of the same files packs to
    the same digest. *)

type error =
  | No_files
  | Duplicate_path of string
  | Path_too_long of string
      (** A ustar header holds at most 255 bytes of path, split at a [/] into
          155 and 100. *)
  | Too_large of { cap : int }
      (** The files and their headers together are over [cap] bytes. *)

val error_to_string : error -> string

val max_bytes : int
(** The ceiling on one archive, which is held whole in memory while it is
    packed and stored. *)

val pack : (string * string) list -> (string, error) result
(** [pack files] is the ustar archive of [(path, bytes)] pairs. Each path is
    relative and each is given once. Paths are written as given; the caller
    checks them. *)
