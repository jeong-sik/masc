(** Runs a jq program over a whole stored result, for [keeper_artifact_read]
    with [filter].

    The program runs in [masc-result-filter], a process installed beside MASC
    that holds the filter as a WebAssembly module with no file, network, clock
    or environment (tools/result-filter). *)

val program_name : string

val maximum_filter_bytes : int
(** Longest filter a call may give. The tool's TOML states the same number. *)

(** How the stored bytes were read: one JSON value, several as one array, or
    anything else as one string. *)
type input =
  | Json
  | Json_lines
  | Text

val input_to_string : input -> string

(** Why the filter gave no answer. A part of an answer is never returned. The
    text of [Answer_too_long] says by how much, as a clause. *)
type refusal =
  | Not_compiled of string
  | Failed of string
  | Answer_too_long of string
  | Memory_exceeded
  | Fuel_exceeded
  | Stopped

type reply =
  | Answer of
      { input : input
      ; content : string
      }
  | Refused of refusal

type error =
  | Not_installed of string
  | Program_failed of string

val with_slot : (unit -> 'a) -> 'a
(** Runs the function while holding one of the [result_filter.concurrent]
    places, waiting for one when all are taken. Read the stored bytes inside
    it, so that waiting calls hold none. *)

val run :
  base_path:string -> answer_bytes:int -> filter:string -> string -> (reply, error) result
(** [run ~base_path ~answer_bytes ~filter content]. *)

val reply_of_output : string -> (reply, error) result
(** Reads what the program printed. *)
