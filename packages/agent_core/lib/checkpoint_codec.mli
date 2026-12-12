(** Internal codec shared by the checkpoint API and object store.
    Callers that own a complete checkpoint use {!Checkpoint}. *)

val usage_to_json : Types.usage_stats -> Yojson.Safe.t
val usage_of_json : Yojson.Safe.t -> (Types.usage_stats, Error.t) result

val to_json : Checkpoint_types.t -> Yojson.Safe.t
val to_json_result : Checkpoint_types.t -> (Yojson.Safe.t, Error.t) result
val drop_unencodable_json : Checkpoint_types.t -> Checkpoint_types.t option
val of_json : Yojson.Safe.t -> (Checkpoint_types.t, Error.t) result
val to_string : Checkpoint_types.t -> string
val of_string : string -> (Checkpoint_types.t, Error.t) result

val validate_checkpoint_json : context:string -> Yojson.Safe.t -> (unit, Error.t) result
val checkpoint_json_version : Yojson.Safe.t -> (int, Error.t) result

(** Provider blocks include inline media. History messages use media references. *)
val wire_content_block_to_json : Llm_provider.Types.content_block -> Yojson.Safe.t

val wire_content_block_of_json_strict
  :  Yojson.Safe.t
  -> (Llm_provider.Types.content_block, Error.t) result

val messages_field : string
val message_to_json : Types.message -> Yojson.Safe.t
val message_of_json : Yojson.Safe.t -> (Types.message, Error.t) result

(** Equal fields in the same order, comparing floats by bits. *)
val same_printed_json : Yojson.Safe.t -> Yojson.Safe.t -> bool

(** Only the validating encoder produces this pair. [decoded] is the
    message read back from [bytes], which may differ from the input. *)
type encoded_message = private
  { bytes : string
  ; decoded : Types.message
  }

val validated_message_encoding_of_json
  :  Yojson.Safe.t
  -> (encoded_message, Error.t) result

(** Fields before and after the messages array, with the decoded empty
    checkpoint obtained from those fields. *)
val validated_fields_around_messages
  :  Checkpoint_types.t
  -> ( ((string * Yojson.Safe.t) list * (string * Yojson.Safe.t) list) * Checkpoint_types.t
     , Error.t )
     result

val decode_written_bytes
  :  decode:(Yojson.Safe.t -> ('a, Error.t) result)
  -> string
  -> ('a, Error.t) result

val decode_written_slice
  :  decode:(Yojson.Safe.t -> ('a, Error.t) result)
  -> string
  -> off:int
  -> len:int
  -> ('a, Error.t) result

(** One caller owns the memo across consecutive saves. Only the codec
    can populate it, after checking the message and its encoding. *)
type encoding_memo

val create_encoding_memo : unit -> encoding_memo

val to_pieces_with_encoding_memo
  :  encoding_memo
  -> Checkpoint_types.t
  -> string list * Checkpoint_types.t option

val of_string_with_encoding_memo
  :  string
  -> (Checkpoint_types.t * encoding_memo, Error.t) result
