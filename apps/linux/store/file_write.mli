(** A file written whole: to a temporary name beside it, synced, renamed
    over it, then the folder synced, so a crash or a power cut leaves the
    old contents or the new, never part. *)

val replace : perm:int -> Eio.Fs.dir_ty Eio.Path.t -> string -> string -> (unit, string) result
(** [replace ~perm folder name contents] makes [folder] (mode 0700) if it
    is missing and writes [folder/name] with mode [perm]. A folder that
    others than its owner can enter is refused and nothing is written: the
    files hold the token and the messages. A leftover temporary file of an
    earlier crash is removed first, so [perm] always holds. An I/O error
    comes back with Eio's words. *)
