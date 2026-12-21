(** File types observed while reading one directory. *)
type kind = Regular | Directory | Inspect

val read : Eio.Fs.dir_ty Eio.Path.t -> (string * kind) list
(** Read the immediate entries, excluding [.] and [..], in unspecified order.
    An entry reported as [Inspect] needs an ordinary Eio query. This includes
    symbolic links, unknown file types and filesystems without native directory
    descriptors. A name or a type may change after the observation. *)
