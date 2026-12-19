(** The places file and the device file, read and replaced whole.

    A write goes to a 0600 temp file that is renamed over the old one, so a
    reader sees the old file or the new one, never half of either. Writers
    in this server process take turns on the path; a second process, or a
    hand edit made while the dashboard saves, is not locked out, and the
    later rename wins. *)

val read : path:string -> (string, string) result
(** The file's text, [""] when there is none, or why it could not be read.
    Reading creates nothing and changes no mode. *)

val replace : path:string -> (string -> string option * 'a) -> ('a, string) result
(** Reads the file ([""] when there is none) in this process's turn on the
    path, and replaces it with the text the decision gives, if any. The
    decision's value, or why the file could not be read or written. *)
