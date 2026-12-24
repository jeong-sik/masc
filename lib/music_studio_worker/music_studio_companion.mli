(** The program that has the songs: [studio-action.mjs] of the music-studio
    package. It runs beside the worker and answers one question at a time, a
    line of JSON for a line of JSON. *)

(** A program that runs. An [Error] says why the line did not go through. *)
type program = {
  send : string -> (unit, string) result;
  next_line : unit -> (string, string) result;
  stop : unit -> unit;
}

type t

val create : find:(unit -> ('place, string) result) -> start:('place -> (program, string) result) -> t
(** [find] says where the program is, before each question. It is started with
    the first question, and again after it broke off or when it is found
    somewhere else. *)

type place = { node : string; program : string }

val in_package : string -> (place, string) result
(** The program in this package folder with the Node that is on [PATH].
    [Error] says what is missing. *)

val start :
  sw:Eio.Switch.t -> Eio_unix.Stdenv.base -> songs:string -> max_reply_bytes:int ->
  place -> (program, string) result
(** Runs the program on the songs in this folder. *)

val ask : t -> (string * Yojson.Safe.t) list -> Music_studio_reply.heard
(** The question starts with its [kind]. *)

val stop : t -> unit
