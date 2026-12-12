(** Public failures of the workspace render endpoint. Provider response
    text, configuration details and voice input are never part of this type. *)
type t =
  | Empty_message
  | No_tts_configured
  | Invalid_configuration
  | Clip_unavailable
  | Provider of Voice_bridge_transport.tts_failure

val to_json : t -> Yojson.Safe.t
val of_json : status:int -> Yojson.Safe.t -> t option
(** [None] for an unrecognised or malformed error response. *)

val code : t -> string
(** The single ASCII token sent to the requesting speech worker. *)
