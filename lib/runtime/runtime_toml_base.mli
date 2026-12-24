(** The parts of the Runtime TOML parser that every layer reader uses: the
    error value and its accumulation helpers, the protocol-to-api-format
    table and the transport extraction. *)

type parse_error =
  { path : string
  ; message : string
  }
[@@deriving show]

(* --- Error accumulation --- *)

val error : string -> string -> parse_error list

val text_of_errors : parse_error list -> string
(** On one line, each under its path. *)

val unknown_table_keys :
  path:string ->
  expected:string list -> (string * Otoml.t) list -> parse_error list

val typed_find :
  string ->
  string ->
  Otoml.t ->
  string -> (Otoml.t -> 'a) -> ('a option, parse_error list) result

val typed_find_or :
  string ->
  string ->
  Otoml.t ->
  string -> (Otoml.t -> 'a) -> default:'a -> ('a, parse_error list) result

val strict_float_find :
  string -> Otoml.t -> string -> (float option, parse_error list) result

val positive_finite_float_opt_field :
  path:string ->
  key:string ->
  (float option, parse_error list) result ->
  (float option, parse_error list) result

val required_non_empty_string :
  ?trim_result:bool ->
  Otoml.t ->
  path:string ->
  key:string -> message:string -> (string, parse_error list) result

val partition_results :
  ('a, parse_error list) result list -> ('a list, parse_error list) result

val dotted : string list -> string
(** The path of a key: its parts joined with dots. *)

val no_errors : parse_error list -> (unit, parse_error list) result

val table_fields :
  path:string -> what:string -> Otoml.t -> ((string * Otoml.t) list, parse_error list) result
(** The fields of a table, written as a section or inline. *)

val fields_or :
  otherwise:string
  -> path:string
  -> Otoml.t
  -> ((string * Otoml.t) list, parse_error list) result
(** {!table_fields} with [otherwise] for what is no table. *)

val only_keys :
  path:string -> string list -> (string * Otoml.t) list -> (unit, parse_error list) result
(** Refuse every field but the ones listed. *)

val single_row : path:string -> 'a list -> ('a, parse_error list) result
(** The row of a list that holds one. *)

type editor_transport = Runtime_protocol.editor_transport = Endpoint | Command

type editor_semantics = Runtime_protocol.editor_semantics = Http_provider | Official_client

type editor_credential_policy = Runtime_protocol.editor_credential_policy =
  | Credentials_optional
  | Credentials_forbidden

type editor_protocol = Runtime_protocol.editor_protocol =
  { protocol : string
  ; transport : editor_transport
  ; semantics : editor_semantics
  ; credential_policy : editor_credential_policy
  ; provider_fields : string list
  ; required_provider_fields : string list
  }

val editor_protocols : editor_protocol list

val transport_of_provider :
  path:string ->
  Otoml.t -> string -> (Runtime_schema.transport, parse_error list) result

module Ns = Runtime_toml_namespace

val validate_runtime_id_component :
  kind:string -> path:string -> string -> (unit, parse_error list) result

val unread_names : Otoml.t -> parse_error list
(** What stands at the top of the file and nothing reads: the tables in one
    refusal that says to remove them, and where an account or a model in them
    goes, and the keys in another. *)
