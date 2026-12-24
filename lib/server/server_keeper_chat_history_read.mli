(** Read boundary for the aggregate transcript endpoint. History
    authority includes retained stores, independently of live mutation rights.
    Callers validate [keeper_name] with [Keeper_config.validate_name] first. *)

type error = Unknown_keeper | History_unavailable of string

val error_to_string : error -> string
(** Static public refusal text. Internal diagnostic detail is retained only
    in [History_unavailable], never interpolated into the HTTP body. *)

val read_json :
  config:Workspace.config -> keeper_name:string ->
  render:(Keeper_chat_store.chat_message list ->
          Keeper_autonomous_turn_source.turn list -> Yojson.Safe.t) ->
  (Yojson.Safe.t, error) result

(** Unknown names and failed reads are errors, never an empty transcript. The
    stores are read one after another: this is not an atomic snapshot. *)
