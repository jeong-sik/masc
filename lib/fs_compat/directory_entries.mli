(** File types observed while reading one directory. *)
type kind = Regular | Directory | Inspect

val read : Eio.Fs.dir_ty Eio.Path.t -> (string * kind) list
(** Read the immediate entries, excluding [.] and [..], in unspecified order.
    An entry reported as [Inspect] needs an ordinary Eio query. This includes
    symbolic links, unknown file types and filesystems without native directory
    descriptors. A name or a type may change after the observation. *)

val fold_regular_files :
  Eio.Fs.dir_ty Eio.Path.t ->
  descend:(string -> bool) ->
  accept:(at_root:bool -> string -> bool) ->
  init:'a ->
  native:('a -> Unix.file_descr -> Unix.stats -> 'a) ->
  portable:('a -> Eio.Fs.dir_ty Eio.Path.t -> 'a) ->
  'a
(** Fold selected regular files in a directory tree, skipping links and
    entries that disappeared. [descend] and [accept] see individual names.
    With a native directory descriptor the entire fold runs in a blocking
    worker. [native] borrows the open file only for the callback. Neither it
    nor the predicates may suspend. Otherwise [portable] receives an Eio
    path and must handle changes since the file kind was observed. *)
