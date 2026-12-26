(** Reads the JSON of an OpenAI Responses stream event.

    A field that should be a string and is not, or a field of something that is
    not an object, raises [Yojson.Safe.Util.Type_error]. The event then fails
    as a whole: {!Json_util.decode_json_with} gives the reason. *)

(** [None] when the field is absent or null. *)
val string : string -> Yojson.Safe.t -> string option

(** As {!string}, and [None] for a blank one. *)
val nonblank : string -> Yojson.Safe.t -> string option

(** A place in a list. 0 when the field is absent or no number. *)
val index : string -> Yojson.Safe.t -> int

(** {1 Response objects} *)

val incomplete_reason : Yojson.Safe.t -> string option

(** [None] when the object has no status. [refusal_seen] and [output_items]
    retain refusals and call dispositions that the object may leave out. *)
val stop_reason :
  refusal_seen:bool ->
  output_items:Types.response_output_item list ->
  Yojson.Safe.t ->
  Types.stop_reason option

(** {1 Errors} *)

val error_message : Yojson.Safe.t -> string
val error_type : Yojson.Safe.t -> string option
