open Ids
include Masc_error

type rate_limit_config = Masc_error.rate_limit_config = {
  per_minute: int;
  burst_allowed: int;
  priority_agents: string list;
  worker_multiplier: float;
  admin_multiplier: float;
  broadcast_per_minute: int;
  task_ops_per_minute: int;
}

type masc_error = t
let masc_error_to_string = to_string
let show_masc_error = show

(** Result type alias for MASC operations *)
type 'a masc_result = ('a, masc_error) result

(* ============================================ *)
(* Authentication & Authorization Types         *)
(* ============================================ *)

(** Agent role - enforced permission levels *)
type agent_role =
  | Worker    (* Can claim tasks, lock files, broadcast *)
  | Admin     (* Full access: init, reset, manage agents *)
  | Player    (* An invited outsider: plays the shared machine, nothing else *)
  | Reader    (* A same-host reader of what the operator chose to share, nothing else *)
[@@deriving show { with_path = false }]

let agent_role_to_string = function
  | Worker -> "worker"
  | Admin -> "admin"
  | Player -> "player"
  | Reader -> "reader"

let agent_role_of_string = function
  | "worker" -> Ok Worker
  | "admin" -> Ok Admin
  | "player" -> Ok Player
  | "reader" -> Ok Reader
  | s -> Error ("Unknown agent role: " ^ s)

let agent_role_to_yojson role = `String (agent_role_to_string role)

let all_agent_roles = [ Worker; Admin; Player; Reader ]
let valid_agent_role_strings = List.map agent_role_to_string all_agent_roles

let agent_role_of_yojson = function
  | `String s -> agent_role_of_string s
  | other ->
    (* Bind the actual JSON kind we received so operators can tell a
       wrong-type bug ([`Int 1] / [`Bool true]) apart from a wrong-shape
       bug ([`Assoc] containing a [role] field by mistake).  The
       previous ["Expected string for agent_role"] message identified
       neither the contract nor the offender. *)
    Error
      (Printf.sprintf
         "agent_role_of_yojson: expected JSON string (one of %s), got %s"
         (String.concat " | "
            (List.map (Printf.sprintf "%S") valid_agent_role_strings))
         (Json_util.kind_name other))

module Credential_expiry = struct
  type t = No_expiry | At of float
  type error = Invalid_timestamp of string

  let parse = function
    | None -> Ok No_expiry
    | Some stamp ->
      (match Time_codec.parse_rfc3339_whole_seconds stamp with
       | Ok seconds -> Ok (At seconds)
       | Error Time_codec.Invalid_rfc3339 -> Error (Invalid_timestamp stamp))

  let normalize expires_at =
    Result.map
      (function No_expiry -> None | At seconds -> Some (Time_codec.rfc3339_of_unix seconds))
      (parse expires_at)

  let is_expired ~now = function
    | No_expiry -> false
    | At seconds -> Float.floor now > seconds
end

(** Agent credential - used for token-based auth *)
type agent_credential = {
  id: Credential_id.t option; [@default None]
  agent_id: Agent_id.t option; [@default None]
  agent_name: string;
  token: string;        (* SHA256 hash of secret *)
  role: agent_role;
  created_at: string;
  expires_at: string option; [@default None]
}

let agent_credential_to_yojson (c : agent_credential) =
  `Assoc [
    ("id", match c.id with Some id -> `String (Credential_id.to_string id) | None -> `Null);
    ("agent_id", match c.agent_id with Some aid -> `String (Agent_id.to_string aid) | None -> `Null);
    ("agent_name", `String c.agent_name);
    ("token", `String c.token);
    ("role", `String (agent_role_to_string c.role));
    ("created_at", `String c.created_at);
    ("expires_at", Json_util.string_opt_to_json c.expires_at);
  ]

let agent_credential_field_names =
  [ "id"; "agent_id"; "agent_name"; "token"; "role"; "created_at"; "expires_at" ]

let validate_agent_credential_fields = function
  | `Assoc fields ->
    let rec loop seen = function
      | [] -> Ok fields
      | (name, _) :: rest ->
        if not (List.mem name agent_credential_field_names)
        then Error (Printf.sprintf "agent_credential_of_yojson: unknown field %S" name)
        else if List.mem name seen
        then Error (Printf.sprintf "agent_credential_of_yojson: duplicate field %S" name)
        else loop (name :: seen) rest
    in
    loop [] fields
  | other ->
    Error
      (Printf.sprintf
         "agent_credential_of_yojson: expected JSON object, got %s"
         (Json_util.kind_name other))

let require_credential_string fields name =
  match List.assoc_opt name fields with
  | Some (`String value) -> Ok value
  | Some value ->
    Error
      (Printf.sprintf
         "agent_credential_of_yojson: field %S must be a string, got %s"
         name
         (Json_util.kind_name value))
  | None ->
    Error
      (Printf.sprintf "agent_credential_of_yojson: missing required field %S" name)

let require_credential_optional_string fields name =
  match List.assoc_opt name fields with
  | Some `Null -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some value ->
    Error
      (Printf.sprintf
         "agent_credential_of_yojson: field %S must be a string or null, got %s"
         name
         (Json_util.kind_name value))
  | None -> Ok None

let agent_credential_of_yojson json =
  let open Result.Syntax in
  let* fields = validate_agent_credential_fields json in
  let* id = require_credential_optional_string fields "id" in
  let* agent_id = require_credential_optional_string fields "agent_id" in
  let* agent_name = require_credential_string fields "agent_name" in
  let* token = require_credential_string fields "token" in
  let* role_name = require_credential_string fields "role" in
  let* role = agent_role_of_string role_name in
  let* created_at = require_credential_string fields "created_at" in
  let* expires_at = require_credential_optional_string fields "expires_at" in
  let* expires_at =
    Credential_expiry.normalize expires_at
    |> Result.map_error (fun (Credential_expiry.Invalid_timestamp stamp) ->
      Printf.sprintf "agent_credential_of_yojson: invalid RFC3339 expires_at %S" stamp)
  in
  Ok
    {
      id = Option.map Credential_id.of_string id;
      agent_id = Option.map Agent_id.of_string agent_id;
      agent_name;
      token;
      role;
      created_at;
      expires_at;
    }

type account_mode =
  | Single_user
  | Multi_account
[@@deriving show]

let account_mode_label = function
  | Single_user -> "Single_user"
  | Multi_account -> "Multi_account"

let account_mode_of_json = function
  | `String "Single_user" -> Some Single_user
  | `String "Multi_account" -> Some Multi_account
  | _ -> None

(* A client that a multi-account installation registered at a login provider.
   The secret is not here: the file is rewritten by [save_auth_config] and
   copied by backups, so it names the environment variable that holds it. *)
type login_client = {
  client_id: string;
  redirect_uri: string;
  client_secret_env: string;
} [@@deriving show]

(* The installation a multi-account server reads its members' shared records
   from. The token is not here: the file is rewritten by [save_auth_config] and
   copied by backups, so it names the file that holds the token. *)
type shared_source = {
  url: string;
  token_file: string;
} [@@deriving show]

(** Auth configuration *)
type auth_config = {
  enabled: bool;
  workspace_secret_hash: string option; [@default None]
  require_token: bool; [@default true]
  token_expiry_hours: int; [@default 24]
  account_mode: account_mode option; [@default None]
  google: login_client option; [@default None]
  github: login_client option; [@default None]
  shared_source: shared_source option; [@default None]
} [@@deriving show]

let default_auth_config = {
  enabled = true;
  workspace_secret_hash = None;
  require_token = true;
  token_expiry_hours = 24;
  account_mode = None;
  google = None;
  github = None;
  shared_source = None;
}

let login_client_member name = function
  | None -> []
  | Some client ->
    [ ( name
      , `Assoc
          [ ("client_id", `String client.client_id)
          ; ("redirect_uri", `String client.redirect_uri)
          ; ("client_secret_env", `String client.client_secret_env)
          ] )
    ]

let auth_config_to_yojson c =
  `Assoc ([
    ("enabled", `Bool c.enabled);
    ("workspace_secret_hash", Json_util.string_opt_to_json c.workspace_secret_hash);
    ("require_token", `Bool c.require_token);
    ("token_expiry_hours", `Int c.token_expiry_hours);
  ]
  @ (match c.account_mode with
     | None -> []
     | Some mode -> [ ("account_mode", `String (account_mode_label mode)) ])
  @ login_client_member "google" c.google
  @ login_client_member "github" c.github
  @ (match c.shared_source with
     | None -> []
     | Some source ->
       [ ( "shared_source"
         , `Assoc
             [ ("url", `String source.url)
             ; ("token_file", `String source.token_file)
             ] )
       ]))

let auth_config_field_names =
  [ "enabled"; "workspace_secret_hash"; "require_token"; "token_expiry_hours"; "account_mode"; "google"; "github"; "shared_source" ]

let login_client_field_names = [ "client_id"; "redirect_uri"; "client_secret_env" ]

let shared_source_field_names = [ "url"; "token_file" ]

let validate_object_fields ~context ~names = function
  | `Assoc fields ->
    let rec loop seen = function
      | [] -> Ok fields
      | (name, _) :: rest ->
        if not (List.mem name names)
        then Error (Printf.sprintf "%s: unknown field %S" context name)
        else if List.mem name seen
        then Error (Printf.sprintf "%s: duplicate field %S" context name)
        else loop (name :: seen) rest
    in
    loop [] fields
  | other ->
    Error
      (Printf.sprintf
         "%s: expected JSON object, got %s"
         context
         (Json_util.kind_name other))

let validate_auth_config_fields =
  validate_object_fields ~context:"auth_config_of_yojson" ~names:auth_config_field_names

let auth_config_bool fields name ~default =
  match List.assoc_opt name fields with
  | None -> Ok default
  | Some (`Bool value) -> Ok value
  | Some value ->
    Error
      (Printf.sprintf
         "auth_config_of_yojson: field %S must be a boolean, got %s"
         name
         (Json_util.kind_name value))

let auth_config_optional_string fields name =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some value ->
    Error
      (Printf.sprintf
         "auth_config_of_yojson: field %S must be a string or null, got %s"
         name
         (Json_util.kind_name value))

let auth_config_int fields name ~default =
  match List.assoc_opt name fields with
  | None -> Ok default
  | Some (`Int value) -> Ok value
  | Some value ->
    Error
      (Printf.sprintf
         "auth_config_of_yojson: field %S must be an integer, got %s"
         name
         (Json_util.kind_name value))

(* One predicate for "is this a sha256 digest in lowercase hex", shared with
   the capability heads and the official-client session store. Four copies
   decided it before this line; a fix to any one of them reached none of the
   others, and this one guards a workspace secret hash. *)
let is_sha256_hex = String_util.is_lowercase_sha256_hex
;;

let validate_workspace_secret_hash = function
  | None -> Ok None
  | Some value when is_sha256_hex value -> Ok (Some value)
  | Some _ ->
    Error
      "auth_config_of_yojson: field \"workspace_secret_hash\" must be 64 lowercase hexadecimal characters"
;;

(* The window a bearer credential may be issued for. One owner for the pair: the
   config decoder below and every caller that names its own window instead of
   taking the config's read the same two numbers. *)
let min_token_expiry_hours = 1
let max_token_expiry_hours = 8_760

let validate_token_expiry_hours value =
  if value >= min_token_expiry_hours && value <= max_token_expiry_hours
  then Ok value
  else
    Error
      (Printf.sprintf
         "auth_config_of_yojson: field \"token_expiry_hours\" must be between %d and %d"
         min_token_expiry_hours
         max_token_expiry_hours)
;;

let member_context member = Printf.sprintf "auth_config_of_yojson: field %S" member

let login_client_string ~context fields name =
  match List.assoc_opt name fields with
  | Some (`String "") -> Error (Printf.sprintf "%s: field %S is empty" context name)
  | Some (`String value) -> Ok value
  | None -> Error (Printf.sprintf "%s: field %S is missing" context name)
  | Some value ->
    Error
      (Printf.sprintf
         "%s: field %S must be a string, got %s"
         context
         name
         (Json_util.kind_name value))

(* POSIX.1-2017 8.1: a name of the portable character set, which is letters,
   digits and underscores, and does not begin with a digit. *)
let is_environment_variable_name text =
  String.length text > 0
  && (match text.[0] with
      | 'A' .. 'Z' | 'a' .. 'z' | '_' -> true
      | _ -> false)
  && String.for_all
       (function
         | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true
         | _ -> false)
       text

let login_client_of_json ~member json =
  let open Result.Syntax in
  let context = member_context member in
  let* fields = validate_object_fields ~context ~names:login_client_field_names json in
  let* client_id = login_client_string ~context fields "client_id" in
  let* redirect_uri = login_client_string ~context fields "redirect_uri" in
  let* client_secret_env = login_client_string ~context fields "client_secret_env" in
  if is_environment_variable_name client_secret_env
  then Ok { client_id; redirect_uri; client_secret_env }
  else
    Error
      (Printf.sprintf
         "%s: field \"client_secret_env\" must be an environment variable name: letters, \
          digits and underscores, not beginning with a digit"
         context)

let shared_source_of_json json =
  let open Result.Syntax in
  let context = member_context "shared_source" in
  let* fields = validate_object_fields ~context ~names:shared_source_field_names json in
  let* url = login_client_string ~context fields "url" in
  let* token_file = login_client_string ~context fields "token_file" in
  Ok { url; token_file }

let auth_config_of_yojson json =
  let open Result.Syntax in
  let* fields = validate_auth_config_fields json in
  let* enabled = auth_config_bool fields "enabled" ~default:true in
  let* workspace_secret_hash = auth_config_optional_string fields "workspace_secret_hash" in
  let* workspace_secret_hash = validate_workspace_secret_hash workspace_secret_hash in
  let* require_token = auth_config_bool fields "require_token" ~default:true in
  let* token_expiry_hours = auth_config_int fields "token_expiry_hours" ~default:24 in
  let* token_expiry_hours = validate_token_expiry_hours token_expiry_hours in
  let* account_mode =
    match List.assoc_opt "account_mode" fields with
    | None -> Ok None
    | Some json ->
      (match account_mode_of_json json with
       | Some mode -> Ok (Some mode)
       | None ->
         Error
           "auth_config_of_yojson: field \"account_mode\" must be the string \"Single_user\" or \"Multi_account\"")
  in
  let login_client_member member =
    match List.assoc_opt member fields with
    | None -> Ok None
    | Some json -> Result.map Option.some (login_client_of_json ~member json)
  in
  let* google = login_client_member "google" in
  let* github = login_client_member "github" in
  let* shared_source =
    match List.assoc_opt "shared_source" fields with
    | None -> Ok None
    | Some json -> Result.map Option.some (shared_source_of_json json)
  in
  Ok
    { enabled
    ; workspace_secret_hash
    ; require_token
    ; token_expiry_hours
    ; account_mode
    ; google
    ; github
    ; shared_source
    }

(** Permission matrix - what each role can do *)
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
      (* Watch the shared machine and take a hotseat turn on it. Which
         turn is the controller's; this only says who may sit down. *)
  | CanReadShared
      (* Read the Board hearths, wiki pages and artifacts the operator chose
         to share, through the [/api/v1/shared] routes. *)
[@@deriving show { with_path = false }, enumerate]

(** Stable wire format for [permission].  Returns the same string as
    [show_permission] does today (PascalCase constructor name), but
    locks the contract: future renames of the variant constructor will
    NOT change the wire string, because callers must update this
    explicit match at the same time.  Public API/SSE/error output
    (tool_catalog requiredPermission, Auth_error.Forbidden action)
    depends on these exact strings. *)
let permission_to_string = function
  | CanInit -> "CanInit"
  | CanReset -> "CanReset"
  | CanReadState -> "CanReadState"
  | CanAddTask -> "CanAddTask"
  | CanClaimTask -> "CanClaimTask"
  | CanCompleteTask -> "CanCompleteTask"
  | CanBroadcast -> "CanBroadcast"
  | CanVote -> "CanVote"
  | CanAdmin -> "CanAdmin"
  | CanPlayMachine -> "CanPlayMachine"
  | CanReadShared -> "CanReadShared"

(* Searches the derived constructor list, so a new constructor parses as
   soon as [permission_to_string] spells it. *)
let permission_of_string raw =
  List.find_opt
    (fun permission -> String.equal (permission_to_string permission) raw)
    all_of_permission

(** Get permissions for a role *)
let permissions_for_role = function
  | Worker -> [
      CanReadState;
      CanAddTask; CanClaimTask; CanCompleteTask;
      CanBroadcast;
      CanVote;
      CanPlayMachine;
    ]
  | Admin -> [
      CanInit; CanReset;
      CanReadState;
      CanAddTask; CanClaimTask; CanCompleteTask;
      CanBroadcast;
      CanVote; CanAdmin;
      CanPlayMachine;
      CanReadShared;
    ]
  | Player -> [ CanPlayMachine ]
  | Reader -> [ CanReadShared ]

(* Direct (role, permission) variant match — O(1), no per-call list
   allocation.  Hot path: [Auth.check_permission] runs this on every
   protected operation; [auth diagnostics] runs it 10+ times per snapshot.
   The previous [List.mem permission (permissions_for_role role)] form
   built a fresh 12-element (Worker) / 15-element (Admin) list each
   call.

   Parallel to [permissions_for_role]: both forms are compiler-checked
   exhaustive against the [permission] variant, so adding a new
   constructor breaks both at compile time rather than letting one
   silently fall through to a default. *)
let has_permission role permission =
  match role, permission with
  | Admin, _ -> true
  | Worker, (CanInit | CanReset | CanAdmin | CanReadShared) -> false
  | Worker, ( CanReadState | CanAddTask | CanClaimTask | CanCompleteTask | CanBroadcast
            | CanVote | CanPlayMachine ) -> true
  | Player, CanPlayMachine -> true
  | Player, ( CanInit | CanReset | CanReadState | CanAddTask | CanClaimTask
            | CanCompleteTask | CanBroadcast | CanVote | CanAdmin | CanReadShared ) -> false
  | Reader, CanReadShared -> true
  | Reader, ( CanInit | CanReset | CanReadState | CanAddTask | CanClaimTask
            | CanCompleteTask | CanBroadcast | CanVote | CanAdmin | CanPlayMachine ) -> false

(* ============================================ *)
(* Rate limit role integration                  *)
(* ============================================ *)

(** Get role multiplier for rate limits *)
let multiplier_for_role config = function
  | Worker -> config.worker_multiplier
  | Admin -> config.admin_multiplier
  (* A Player holds none of the permissions whose tools are rate limited
     today (only masc_broadcast is), so it takes the worker's share rather
     than a config knob no call would read. A Reader holds none of them
     either. *)
  | Player | Reader -> config.worker_multiplier

(** Compute effective limit for role and category *)
let effective_limit config ~role ~category =
  let base = limit_for_category config category in
  let mult = multiplier_for_role config role in
  int_of_float (float_of_int base *. mult)
