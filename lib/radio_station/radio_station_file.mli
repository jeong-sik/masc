(** A file of settings that somebody wrote for the station. *)

val read : string -> most:int -> (string option, string) result
(** Its text, or [None] when it is not there. Refused: a link, a file that is
    not the station's own or that others can write, a folder that others can
    write, and more than [most] bytes. *)
