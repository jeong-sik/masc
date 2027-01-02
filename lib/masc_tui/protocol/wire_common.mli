(** Strict JSON wire decoding combinators, timestamp parsers, [Observed.t]
    adapters, server health identity, and shared v2 response/error envelopes.

    All decoders return [Result.t] and reject missing required fields, malformed
    types, or unknown enum values without silent defaults. *)

open Masc_tui_core

val max_error_json_parse_bytes : int
(** Shared decoding bound for TUI HTTP error envelopes. *)

val validate_response_json : Yojson.Safe.t -> (unit, string) result
(** Check the parsed response before any field lookup. Reject repeated
    keys within an object, including inside lists, and non-finite numbers.
    The failure message contains no response keys or values. *)

val parse_response_json : string -> (Yojson.Safe.t, string) result
(** Parse and validate without normalizing, copying or reordering fields. *)

type envelope_meta = {
  schema_version : int;
  instance_id : string;
  generated_at_unix : float;
}

val unwrap_v2_envelope :
  Yojson.Safe.t -> (envelope_meta * Yojson.Safe.t, string) result
(** Decode a v2 envelope [{ schema_version; instance_id; generated_at_unix; data }].
    Rejects non-positive [schema_version], blank [instance_id], non-finite
    timestamps, and absent [data]. *)

val unwrap_v2_or_raw :
  Yojson.Safe.t -> (envelope_meta option * Yojson.Safe.t, string) result
(** Unwrap a v2 envelope when [schema_version] and [data] are present;
    otherwise validate that the payload is a JSON object and return it directly
    with [None] metadata. *)

(** {1 Strict Field Combinators} *)

val has_field : Yojson.Safe.t -> string -> bool
(** True iff the JSON value is an object containing key [name] (even when its
    value is [null]). *)

val required_finite_float : Yojson.Safe.t -> string -> (float, string) result
val optional_finite_float : Yojson.Safe.t -> string -> (float option, string) result
val required_nonnegative_float : Yojson.Safe.t -> string -> (float, string) result
(** An identifier exactly as sent by the server, using the Authz_id alphabet
    and path rules. User input can be trimmed before calling this. *)
val authz_id : field:string -> string -> (string, string) result

val required_nonblank_string : Yojson.Safe.t -> string -> (string, string) result
val optional_nonblank_string : Yojson.Safe.t -> string -> (string option, string) result
val required_string_list : Yojson.Safe.t -> string -> (string list, string) result
val optional_string_list : Yojson.Safe.t -> string -> (string list, string) result

(** Check the raw [ok] flag and conflicting error fields on a mutation.
    The caller must also check the operation and its target. *)
val require_write_ok : Yojson.Safe.t -> (unit, string) result

(** The field must contain exactly the nonblank value sent on the wire. *)
val require_string_value : Yojson.Safe.t -> string -> string -> (unit, string) result

(** An HTTP tool reply confirms this tool completed. The operation-specific
    decoder must still validate its returned data or metadata. *)
val completed_tool_result : tool_name:string -> Yojson.Safe.t -> (Yojson.Safe.t, string) result

val decode_enum :
  field:string -> (string -> 'a option) -> Yojson.Safe.t -> ('a, string) result

val decode_optional_enum :
  field:string ->
  (string -> 'a option) ->
  Yojson.Safe.t ->
  ('a option, string) result

(** {1 RFC3339 & Unix Timestamp Helpers} *)

val parse_rfc3339_unix : string -> (float, string) result
(** {!Time_codec.parse_rfc3339} in its lenient reading, without the spaces around
    the text. The error quotes the text. *)

val unix_on_local_clock : tz_offset_sec:int -> float -> (string * string) option
(** The date and time of day at a Unix timestamp in seconds. [None] if the
    clock offset puts the instant outside the RFC 3339 calendar. *)

val on_local_clock : tz_offset_sec:int -> string -> (string * string) option
(** The date and the time of day that an RFC3339 timestamp has on a clock
    [tz_offset_sec] ahead of UTC, as [("2026-11-21", "18:04:28")]. [None] for a
    text that is no timestamp, or a year of other than four digits. *)

val decode_timestamp_unix : Yojson.Safe.t -> string -> (float, string) result
(** Accept a finite Unix timestamp number or a valid RFC3339 string. *)

val decode_optional_timestamp_unix :
  Yojson.Safe.t -> string -> (float option, string) result

(** {1 URL Encoding} *)

val percent_encode : string -> string
(** RFC 3986 unreserved-safe percent encoding for path segments and query values. *)

(** {1 Server Identity & Health ([GET /health])} *)

type workspace_identity = {
  instance_id : string option;
  base_path : string;
  masc_root : string;
  workspace_sha256 : string option;
}

type health_scope =
  | Public_health
  | Full_health of workspace_identity

type server_gc_stats = {
  live_words : int option;
  heap_words : int option;
  major_collections : int option;
  minor_collections : int option;
}

type server_health = {
  ok : bool;
  live : bool option;
  ready : bool option;
  phase : string option;
  status : string;
  version : string;
  binary_commit : string option;
  uptime_display : string option;
  uptime_sec : float option;
  auth_methods : Rbac.auth_methods;
  scope : health_scope;
  gc : server_gc_stats option;
  active_keepers : int option;
}

val health_path : string
val readiness_path : string
val decode_readiness : Yojson.Safe.t -> (bool, string) result
(** A readiness probe answers explicitly. The liveness and identity routes
    cannot stand in for it. *)

val confirm_local_health : Yojson.Safe.t -> (bool, string) result
(** Match the MASC public identity after a positive readiness probe. A
    negative health flag still rules out a successful start. *)

val decode_server_health : Yojson.Safe.t -> (server_health, string) result
(** Decode [GET /health] in public or authenticated full form. [account_mode]
    must be [Multi_account], in any case and with surrounding whitespace; a
    missing mode, any other mode and malformed [auth_methods] payloads are
    rejected. Workspace paths and
    instance IDs come from the server response. *)

(** {1 Server Identity Probes} *)

type auth_whoami = {
  principal : Rbac.principal;
  role : Rbac.role;
  binding : Rbac.credential_binding;
}

val auth_whoami_path : string
val decode_auth_whoami : Yojson.Safe.t -> (auth_whoami, string) result
(** Strictly decode [GET /api/v1/auth/whoami]. Rejects missing fields, unknown
    roles, unknown principal kinds, and unknown credential binding kinds. *)


(** {1 Structured API Error Envelope} *)

type api_error_code =
  | Invalid_param
  | Unauthorized
  | Not_found
  | Conflict_cas
  | Workspace_mismatch
  | Workspace_precondition_failed
  | Server_booting
  | Authorization_zone_uncertain
  | Validation_failed
  | Store_unavailable
  | Turn_refused
  | Native_tools_refused
  | Conversation_changed
  | Answer_unrecorded
  | Conversation_not_deleted
  | Deletion_refused
  | Runtime_account_changed
  | Workspace_sandbox_not_running
  | Other_code of string

type api_error = {
  code : api_error_code;
  message : string;
  field : string option;
  expected_instance : string option;
  observed_instance : string option;
  observed_workspace_sha256 : string option;
}

val equal_api_error_code : api_error_code -> api_error_code -> bool
val api_error_code_to_string : api_error_code -> string
val decode_api_error : Yojson.Safe.t -> (api_error, string) result
(** Decode structured server error JSON [{ "error": { "code"; "message"; ... } }]
    or flat [{ "code"; "error"|"message"; ... }]. *)

val optional_nonnegative_count_field : Yojson.Safe.t -> string -> (int option, string) result

val optional_nonnegative_count : Yojson.Safe.t -> string -> (int, string) result

val nonnegative : what:string -> int -> (int, string) result

val required_text : what:string -> string -> (string, string) result

val nonblank_text : string -> string option

val int_or_0_kc : Yojson.Safe.t -> string -> int

val float_or_0_kc : Yojson.Safe.t -> string -> float

type expected_workspace = {
  base_path : string;
  masc_root : string;
}

val encode_expected_workspace : expected_workspace -> Yojson.Safe.t
(** Encode [{"base_path": ..., "masc_root": ...}] for workspace precondition checks. *)

val gql_require_nonblank : field:string -> string -> (string, string) result

val gql_require_finite_float : field:string -> float -> (float, string) result

val is_lowercase_sha256_hex : string -> bool

val observed_of_nullable : observed_at:Masc_tui_core.Clock.Mono.t -> 'a option -> 'a Masc_tui_core.Observed.t

val map_result : ('a -> ('b, 'c) result) -> 'a list -> ('b list, 'c) result

val nonblank_opt_str : string option -> string option
