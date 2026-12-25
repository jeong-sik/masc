(** Types_auth — authentication, authorization, and rate-limit
    types.

    {b Include runtime:} starts with [include Masc_error] so the
    error type / serialisation surface flows through into
    {!Types}.  Adds:

    - {!agent_role} (Worker / Admin / Player) + serialisers.
    - {!agent_credential} record.
    - {!auth_config} record + JSON round-trip + default value.
    - {!permission} variant + role->permissions table.
    - Rate-limit role multipliers ({!multiplier_for_role},
      {!effective_limit}). *)

include module type of struct
  include Masc_error
end

(** {1 Result type aliases} *)

type rate_limit_config = Masc_error.rate_limit_config = {
  per_minute : int;
  burst_allowed : int;
  priority_agents : string list;
  worker_multiplier : float;
  admin_multiplier : float;
  broadcast_per_minute : int;
  task_ops_per_minute : int;
}
(** Re-declared for record disambiguation in JSON serialisers.
    Type identity is preserved with {!Masc_error.rate_limit_config}. *)

type masc_error = t
(** Alias to {!Masc_error.t}. *)

val masc_error_to_string : masc_error -> string
val show_masc_error : masc_error -> string

type 'a masc_result = ('a, masc_error) result
(** Standard MASC operation result type. *)

(** {1 Agent role} *)

(** Enforced permission level for an agent. *)
type agent_role =
  | Worker  (** Can claim tasks, lock files, broadcast. *)
  | Admin   (** Full access: init, reset, manage agents. *)
  | Player
      (** An invited outsider. Holds [CanPlayMachine] and nothing else, so
          it watches and plays the shared machine but reads no other state. *)
[@@deriving show { with_path = false }]

val agent_role_to_string : agent_role -> string
(** ["worker"] / ["admin"] / ["player"]. *)

val agent_role_of_string : string -> (agent_role, string) result
(** Inverse of {!agent_role_to_string}; returns
    [Error "Unknown agent role: <s>"] for unrecognised inputs. *)

val agent_role_to_yojson : agent_role -> Yojson.Safe.t
(** Serialises as [\`String "worker"] / [\`String "admin"] /
    [\`String "player"]. *)

val all_agent_roles : agent_role list
(** Every role, in declaration order. *)

val valid_agent_role_strings : string list
(** [List.map agent_role_to_string all_agent_roles]. *)

val agent_role_of_yojson : Yojson.Safe.t -> (agent_role, string) result
(** Accepts only [\`String _].  Non-string inputs yield an [Error]
    string that names both the contract (the set of accepted role
    strings derived from {!valid_agent_role_strings}) and the
    canonical {!Json_util.kind_name} of the value actually received
    (e.g. ["int"] / ["object"] / ["null"]) so operators can
    distinguish a wrong-type bug from a wrong-shape bug without
    re-dumping the full payload. *)

(** {1 Agent credential} *)

type agent_credential = {
  id : Ids.Credential_id.t option;  [@default None]
  agent_id : Ids.Agent_id.t option;  [@default None]
  agent_name : string;
  token : string;  (** The id of the binding the gate admitted. *)
  role : agent_role;
  created_at : string;  (** ISO 8601 timestamp. *)
  expires_at : string option;  [@default None]
}
(** The credential [Auth_gate] names for an admitted caller. *)

(** {1 Auth configuration} *)

(** The account model an installation runs in, as health answers report it.
    Every workspace runs in [Multi_account] mode. *)
type account_mode =
  | Multi_account
[@@deriving show]

(** The spelling in health answers: ["Multi_account"]. *)
val account_mode_label : account_mode -> string

(** Exactly the JSON string ["Multi_account"]. Any other value, [null],
    another case, or another JSON kind is [None]. *)
val account_mode_of_json : Yojson.Safe.t -> account_mode option

(** Where the server finds the secret of a login client. The secret is not
    in [config.json]: backups copy that file. A member names exactly one of
    the two. *)
type login_client_secret =
  | Client_secret_env of string
      (** [client_secret_env]: the environment variable of the server process
          that holds the secret. A POSIX name: letters, digits and
          underscores, not beginning with a digit. *)
  | Client_secret_file of string
      (** [client_secret_file]: the absolute path of a file that holds the
          secret alone. The server reads it at boot, so it does not depend
          on the shell that started the server. *)
[@@deriving show]

(** A client that a multi-account installation registered at a login provider
    (plans C2a-5 and C2b-3). Only the multi-account login reads it. *)
type login_client = {
  client_id : string;
  redirect_uri : string;  (** Where the provider sends the browser back. *)
  client_secret : login_client_secret;
}
[@@deriving show]

type auth_config = {
  google : login_client option;  [@default None]
      (** The Google client. [None] when the file has no [google] member, which the encoder also
          writes only for [Some]. A member is an object with [client_id],
          [redirect_uri], and one of [client_secret_env] and
          [client_secret_file], each a non-empty string. *)
  github : login_client option;  [@default None]
      (** The GitHub client, read and written as [google] is, under the member
          [github]. *)
  slack : login_client option;  [@default None]
      (** The Slack client of Sign in with Slack, read and written as [google]
          is, under the member [slack]. It does not sign anyone in: a
          signed-in person links a Slack account to themselves with it
          (user decision 2026-12-14). *)
  slack_apps : (string * login_client) list;  [@default []]
      (** Sign in with Slack clients for Keeper ownership. The keys of
          [slack_apps] are Slack app IDs. Each client has the same fields
          as [slack]. Client IDs must be unique within [slack_apps].
          The personal [slack] login may reuse one of those IDs.
          An absent member gives an empty list. *)
}
[@@deriving show]
(** [config.json]: the login clients of the installation, and nothing else. *)

val min_token_expiry_hours : int
val max_token_expiry_hours : int
(** The window a Play invite credential may be issued for, in hours: an hour
    at the shortest, a year at the longest. *)

val default_auth_config : auth_config
(** No login clients are configured when the file is absent. *)

val auth_config_to_yojson : auth_config -> Yojson.Safe.t
val auth_config_of_yojson : Yojson.Safe.t -> (auth_config, string) result
(** Decodes the exact auth configuration object. Missing members take
    their defaults. Invalid, unknown or duplicate members are rejected. *)

(** {1 Permission matrix} *)

(** What each role can do.  Each constructor maps to an HTTP /
    tool action. *)
type permission =
  | CanInit
  | CanReset
  | CanReadState
  | CanAddTask
  | CanClaimTask
  | CanCompleteTask
  | CanBroadcast
  | CanVote
  | CanAdmin
  | CanPlayMachine
      (** Watch the shared machine and take a hotseat turn on it. The
          machine's controller decides whose turn it is; this decides who
          may sit down. *)
[@@deriving show { with_path = false }, enumerate]

val permission_to_string : permission -> string
(** Stable wire format for {!permission}.  Returns the same string
    {!show_permission} does today (PascalCase constructor name) but
    locks the contract against [@@deriving show] template drift and
    accidental renames.  Public API/SSE/error output depends on these
    exact strings — prefer this over [show_permission] at any
    externally-observable boundary. *)

val permission_of_string : string -> permission option
(** Inverse of {!permission_to_string}. [None] for any other string,
    including a different letter case. *)

val permissions_for_role : agent_role -> permission list
(** Every permission {!has_permission} gives the role, in declaration order.
    [Worker] permissions exclude [CanInit] / [CanReset] / [CanAdmin].
    [Admin] adds those three to the [Worker] set. Both
    hold [CanPlayMachine]. [Player] holds only [CanPlayMachine]. *)

val has_permission : agent_role -> permission -> bool
(** Whether [role] holds [p]. The one place that says so. *)

(** {1 Rate-limit role multipliers} *)

val multiplier_for_role : rate_limit_config -> agent_role -> float
(** [multiplier_for_role cfg role] returns
    [cfg.worker_multiplier] for [Worker] and [Player] and
    [cfg.admin_multiplier] for [Admin]. *)

val effective_limit :
  rate_limit_config ->
  role:agent_role ->
  category:rate_limit_category ->
  int
(** [effective_limit cfg ~role ~category] returns
    [int_of_float (limit_for_category cfg category *
       multiplier_for_role cfg role)]. *)
