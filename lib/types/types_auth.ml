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
[@@deriving show { with_path = false }]

let agent_role_to_string = function
  | Worker -> "worker"
  | Admin -> "admin"
  | Player -> "player"

let agent_role_of_string = function
  | "worker" -> Ok Worker
  | "admin" -> Ok Admin
  | "player" -> Ok Player
  | s -> Error ("Unknown agent role: " ^ s)

let agent_role_to_yojson role = `String (agent_role_to_string role)

let all_agent_roles = [ Worker; Admin; Player ]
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

(** The credential [Auth_gate] names for an admitted caller. *)
type agent_credential = {
  id: Credential_id.t option; [@default None]
  agent_id: Agent_id.t option; [@default None]
  agent_name: string;
  token: string;        (* the id of the binding the gate admitted *)
  role: agent_role;
  created_at: string;
  expires_at: string option; [@default None]
}

type account_mode =
  | Multi_account
[@@deriving show]

let account_mode_label = function
  | Multi_account -> "Multi_account"

let account_mode_of_json = function
  | `String "Multi_account" -> Some Multi_account
  | _ -> None

(* Where the secret of a login client is. The secret is not in config.json:
   backups copy the file, so a member names a variable or a file. *)
type login_client_secret =
  | Client_secret_env of string
  | Client_secret_file of string
[@@deriving show]

(* A client that a multi-account installation registered at a login provider. *)
type login_client = {
  client_id: string;
  redirect_uri: string;
  client_secret: login_client_secret;
} [@@deriving show]

(** config.json: the login clients of the installation *)
type auth_config = {
  google: login_client option; [@default None]
  github: login_client option; [@default None]
  slack: login_client option; [@default None]
  slack_apps: (string * login_client) list; [@default []]
} [@@deriving show]

let default_auth_config = { google = None; github = None; slack = None; slack_apps = [] }

let login_client_to_yojson client =
  `Assoc
    [ "client_id", `String client.client_id
    ; "redirect_uri", `String client.redirect_uri
    ; (match client.client_secret with
       | Client_secret_env variable -> "client_secret_env", `String variable
       | Client_secret_file path -> "client_secret_file", `String path)
    ]

let login_client_member name = function
  | None -> []
  | Some client -> [ name, login_client_to_yojson client ]

let slack_apps_member = "slack_apps"

let auth_config_to_yojson c =
  let apps =
    match c.slack_apps with
    | [] -> []
    | entries ->
      let fields = List.map (fun (id, client) -> id, login_client_to_yojson client) entries in
      [ slack_apps_member, `Assoc fields ]
  in
  `Assoc
    (login_client_member "google" c.google
     @ login_client_member "github" c.github
     @ login_client_member "slack" c.slack
     @ apps)

let auth_config_field_names = [ "google"; "github"; "slack"; slack_apps_member ]

let login_client_field_names =
  [ "client_id"; "redirect_uri"; "client_secret_env"; "client_secret_file" ]

let validate_object_fields ~context ~names = function
  | `Assoc fields ->
    let rec loop seen = function
      | [] -> Ok fields
      | (name, _) :: rest ->
        if not (List.mem name names)
        then
          Error
            (Printf.sprintf
               "%s: unknown field %S (%s)"
               context
               name
               (String.concat ", " names))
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

(* The window a Play invite credential may be issued for. *)
let min_token_expiry_hours = 1
let max_token_expiry_hours = 8_760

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

(* A member names its secret by exactly one of the two fields. *)
let login_client_secret_of_fields ~context fields =
  let open Result.Syntax in
  match List.mem_assoc "client_secret_env" fields, List.mem_assoc "client_secret_file" fields with
  | true, true ->
    Error
      (Printf.sprintf
         "%s: fields \"client_secret_env\" and \"client_secret_file\" are both present; \
          a client names one"
         context)
  | false, false ->
    Error
      (Printf.sprintf
         "%s: field \"client_secret_env\" or \"client_secret_file\" is missing"
         context)
  | true, false ->
    let* name = login_client_string ~context fields "client_secret_env" in
    if is_environment_variable_name name
    then Ok (Client_secret_env name)
    else
      Error
        (Printf.sprintf
           "%s: field \"client_secret_env\" must be an environment variable name: letters, \
            digits and underscores, not beginning with a digit"
           context)
  | false, true ->
    let* path = login_client_string ~context fields "client_secret_file" in
    if Filename.is_relative path
    then
      Error
        (Printf.sprintf "%s: field \"client_secret_file\" must be an absolute path" context)
    else Ok (Client_secret_file path)

let login_client_of_json ~context json =
  let open Result.Syntax in
  let* fields = validate_object_fields ~context ~names:login_client_field_names json in
  let* client_id = login_client_string ~context fields "client_id" in
  let* redirect_uri = login_client_string ~context fields "redirect_uri" in
  let* client_secret = login_client_secret_of_fields ~context fields in
  Ok { client_id; redirect_uri; client_secret }

let slack_apps_of_json json =
  let open Result.Syntax in
  let module App_ids = Set.Make (String) in
  let module By_client = Map.Make (String) in
  let context = member_context slack_apps_member in
  (* Keep Slack IDs exact, using the same alphabet as Authz_types.Slack_id.
     Only a verified installation can identify which app belongs to a Keeper. *)
  let id_byte = function 'A' .. 'Z' | '0' .. '9' -> true | _ -> false in
  let rec read seen by_client clients = function
    | [] -> Ok (List.rev clients)
    | (id, value) :: rest ->
      if String.equal id "" || not (String.for_all id_byte id) then
        Error (context ^ ": invalid Slack app ID")
      else if App_ids.mem id seen then
        Error (Printf.sprintf "%s: duplicate Slack app ID %S" context id)
      else
        let* client = login_client_of_json ~context:(Printf.sprintf "%s: app %S" context id) value in
        match By_client.find_opt client.client_id by_client with
        | Some first ->
          Error (Printf.sprintf "%s: Slack apps %S and %S share a client_id" context first id)
        | None ->
          read (App_ids.add id seen) (By_client.add client.client_id id by_client)
            ((id, client) :: clients) rest
  in
  match json with
  | `Assoc entries -> read App_ids.empty By_client.empty [] entries
  | other ->
    Error (Printf.sprintf "%s: expected JSON object, got %s" context (Json_util.kind_name other))

let auth_config_of_yojson json =
  let open Result.Syntax in
  let* fields = validate_auth_config_fields json in
  let login_client_member member =
    match List.assoc_opt member fields with
    | None -> Ok None
    | Some json -> Result.map Option.some (login_client_of_json ~context:(member_context member) json)
  in
  let* google = login_client_member "google" in
  let* github = login_client_member "github" in
  let* slack = login_client_member "slack" in
  let* slack_apps =
    match List.assoc_opt slack_apps_member fields with
    | None -> Ok []
    | Some json -> slack_apps_of_json json
  in
  Ok { google; github; slack; slack_apps }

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
    ]
  | Player -> [ CanPlayMachine ]

(* Direct (role, permission) variant match — O(1), no per-call list
   allocation.  Hot path: the dispatcher's permission check runs this on
   every protected operation.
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
  | Worker, (CanInit | CanReset | CanAdmin) -> false
  | Worker, ( CanReadState | CanAddTask | CanClaimTask | CanCompleteTask | CanBroadcast
            | CanVote | CanPlayMachine ) -> true
  | Player, CanPlayMachine -> true
  | Player, ( CanInit | CanReset | CanReadState | CanAddTask | CanClaimTask
            | CanCompleteTask | CanBroadcast | CanVote | CanAdmin ) -> false

(* ============================================ *)
(* Rate limit role integration                  *)
(* ============================================ *)

(** Get role multiplier for rate limits *)
let multiplier_for_role config = function
  | Worker -> config.worker_multiplier
  | Admin -> config.admin_multiplier
  (* A Player holds none of the permissions whose tools are rate limited
     today (only masc_broadcast is), so it takes the worker's share rather
     than a config knob no call would read. *)
  | Player -> config.worker_multiplier

(** Compute effective limit for role and category *)
let effective_limit config ~role ~category =
  let base = limit_for_category config category in
  let mult = multiplier_for_role config role in
  int_of_float (float_of_int base *. mult)
