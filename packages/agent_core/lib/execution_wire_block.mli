(** Provider content in durable execution events and response snapshots.
    These blocks may carry inline media. Checkpoint messages use the
    separate {!History} representation. *)

(** Preserve tool outcome provenance and the original text of results
    with nested blocks. The caller validates the enclosing JSON value. *)
val to_json : Llm_provider.Types.content_block -> Yojson.Safe.t

(** Restore the durable fields omitted by the provider decoder. Callers
    that require a canonical representation check the re-encoding. *)
val of_json_strict : Yojson.Safe.t -> (Llm_provider.Types.content_block, Error.t) result
