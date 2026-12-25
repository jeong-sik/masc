(** Why the transcription route did not answer with text. The route writes it
    and [masc voice-transcribe] reads it back, so a caller can tell a recording
    that was not sent to a transcription service from one that may have been. *)
type t =
  | Empty_audio
  | Invalid_hints of string
  | Not_set_up of string
      (** No enabled service, or a voice configuration that does not load. *)
  | Services_failed of string
      (** Every enabled service was asked and failed. A service may have
          received the recording. *)

val of_transcription_error : Voice_bridge.transcription_error -> t

val code : t -> string
(** The single ASCII token that names the case. *)

val message : t -> string

val to_json : t -> Yojson.Safe.t

val of_json : Yojson.Safe.t -> t option
(** [None] for an answer {!to_json} does not write. *)
