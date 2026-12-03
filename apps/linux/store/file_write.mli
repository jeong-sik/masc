(** A file written whole: to a temporary name beside it, then renamed over
    it, so a crash leaves the old contents or the new, never part. *)

val replace : perm:int -> Eio.Fs.dir_ty Eio.Path.t -> string -> string -> (unit, string) result
(** [replace ~perm folder name contents] makes [folder] (mode 0700) if it
    is missing and writes [folder/name] with mode [perm]. A leftover
    temporary file of an earlier crash is removed first, so [perm] always
    holds. An I/O error comes back with Eio's words. *)
