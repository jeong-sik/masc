(** The program that has the songs: [studio-action.mjs] of the music-studio
    package. It runs beside the worker and answers one question at a time, a
    line of JSON for a line of JSON. *)

type t

val create : find:(unit -> ('place, string) result) -> start:('place -> (Line_program.t, string) result) -> t
(** [find] says where the program is, before each question. It is started with
    the first question, and again after it broke off or when it is found
    somewhere else. *)

val in_package : string -> (Line_program.place, string) result
(** The program in this package folder with the Node that is on [PATH].
    [Error] says what is missing. *)

val start :
  sw:Eio.Switch.t -> Eio_unix.Stdenv.base -> songs:string -> max_reply_bytes:int ->
  Line_program.place -> (Line_program.t, string) result
(** Runs the program on the songs in this folder. *)

val ask : t -> (string * Yojson.Safe.t) list -> Music_studio_reply.heard
(** The question starts with its [kind]. *)

val stop : t -> unit
