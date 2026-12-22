(** Filesystem entries as observed through validated keys. *)
type path = Eio.Fs.dir_ty Eio.Path.t

type lookup =
  | Visible
  | Legacy_sidecar
  | Reserved
  | Absent  (** Nothing has this name, or its link leads nowhere. *)
  | Not_a_file
      (** A directory or another kind of entry has this name. A reader that
          took it for {!Absent} would start over from an empty record. *)

val lookup : root:path -> key:string -> path -> lookup
(** A link must have a readable key and a public target. Only a direct
    legacy sidecar can be read through the additional ownership check. *)

val may_write : root:path -> key:string -> path -> bool
(** Replacement and deletion operate on the named entry without following
    a link at the leaf. *)

val list : root:path -> prefix:string -> string list
(** Follow links to ordinary data. Omit private entries and stop at links
    to an ancestor of the current branch. *)

val fold_leases :
  root:path ->
  init:'a ->
  native:('a -> Unix.file_descr -> Unix.stats -> 'a) ->
  portable:('a -> Eio.File.ro_ty Eio.Resource.t -> 'a) ->
  'a
(** Visit direct lease records in unspecified order. Respect the configured
    lease root but skip links below it. A missing directory is empty.
    An unusable lease root or an enumeration failure raises an I/O error.
    [native] borrows a descriptor in a blocking worker. *)
