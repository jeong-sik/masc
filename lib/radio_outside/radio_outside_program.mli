(** A program on this computer that asks others. *)

val run : Eio_unix.Stdenv.base -> string -> Radio_search.Yt_dlp.run
(** Runs the program at this path and gives all that it wrote. It is stopped when
    the time is over, when it has written 16 MiB, and when the one that waits for it is
    cancelled. [Error] in the first two cases, and when it could not start or
    said that it failed. *)

val feed :
  Eio_unix.Stdenv.base -> words:string -> string -> string list -> seconds:float -> (string, string) result
(** {!run} for a program that reads these words. When it says that it failed, the
    [Error] ends with the last 500 bytes of what it wrote about that. *)

val feed_with_status :
  Eio_unix.Stdenv.base -> words:string -> string -> (int -> string list) -> seconds:float ->
  (string, [ `Refused of string | `Timeout | `Unavailable ]) result
(** Give the argument builder an inherited descriptor for a short machine code.
    Only exit 1 can report a refusal. Stderr is discarded, and only a successful
    exit can supply audio. The child receives the words on stdin as in {!feed}. *)

val follow :
  Eio_unix.Stdenv.base -> words:string -> string -> string list -> seconds:float -> (string -> unit) ->
  (unit, string) result
(** {!feed} for a program that works for minutes: hands over each line as soon as
    the program has written it. *)
