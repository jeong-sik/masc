module Registry = Keeper_runtime_setting_registry
module Sandbox_profile = Keeper_types_profile_sandbox
module Config_field_kind = Shared_types.Config_field_kind

type config_target =
  | Target_runtime
  | Target_keeper of string
  | Target_keeper_create
  | Target_group of string

type config_category =
  | Cat_runtime_providers
  | Cat_routing_failover
  | Cat_keepers_autonomy
  | Cat_sandbox_infra
  | Cat_memory_knowledge
  | Cat_economy_connectors
  | Cat_observability_ops

let all_config_categories =
  [ Cat_runtime_providers
  ; Cat_routing_failover
  ; Cat_keepers_autonomy
  ; Cat_sandbox_infra
  ; Cat_memory_knowledge
  ; Cat_economy_connectors
  ; Cat_observability_ops
  ]
;;

let config_category_to_string = function
  | Cat_runtime_providers -> "runtime_providers"
  | Cat_routing_failover -> "routing_failover"
  | Cat_keepers_autonomy -> "keepers_autonomy"
  | Cat_sandbox_infra -> "sandbox_infra"
  | Cat_memory_knowledge -> "memory_knowledge"
  | Cat_economy_connectors -> "economy_connectors"
  | Cat_observability_ops -> "observability_ops"
;;

let config_category_title = function
  | Cat_runtime_providers -> "Providers & Models"
  | Cat_routing_failover -> "Routing & Failover Lanes"
  | Cat_keepers_autonomy -> "Keepers & Autonomy"
  | Cat_sandbox_infra -> "Sandbox, microVM & SSH"
  | Cat_memory_knowledge -> "Board, Memory & Candle"
  | Cat_economy_connectors -> "Voice & Integrations"
  | Cat_observability_ops -> "General, UI & Observability"
;;

let category_of_registry_category : Registry.category -> config_category = function
  | Registry.Turn | Registry.Bootstrap | Registry.Lifecycle | Registry.Heartbeat ->
    Cat_keepers_autonomy
  | Registry.Sandbox | Registry.Transport | Registry.Session | Registry.Lane_addons
  | Registry.Host_pressure ->
    Cat_sandbox_infra
  | Registry.Memory | Registry.Web_search | Registry.Board -> Cat_memory_knowledge
  | Registry.Media | Registry.Voice -> Cat_economy_connectors
  | Registry.Diagnostics | Registry.Supervisor | Registry.Metrics | Registry.Otel
  | Registry.Dashboard | Registry.Maintenance | Registry.Operator
  | Registry.Shutdown ->
    Cat_observability_ops
;;

type provenance = Shared_types.Config_provenance.t =
  | Prov_default
  | Prov_global
  | Prov_project
  | Prov_keeper
  | Prov_env_override

type reload_scope = Shared_types.Config_reload_scope.t =
  | Hot_reload
  | Next_turn
  | Restart_required

let reload_scope_to_string = Shared_types.Config_reload_scope.to_string

type value_state = Shared_types.Config_value_state.t =
  | Optional_unset
  | Inherited
  | Written_as_shipped
  | Written_unlike_shipped
  | Written_unshipped

type env_precedence =
  | Env_over_file
  | File_over_env
[@@deriving enumerate]

let env_precedence_to_string = function
  | Env_over_file -> "env_over_file"
  | File_over_env -> "file_over_env"
;;

type env_binding =
  { name : string
  ; precedence : env_precedence
  }

(* Every constructor is written out, so a constructor added to [toml_value]
   stops the build here instead of reading as unequal. A table is the same
   content as [x] or x = { ... }, and an array of tables the same as [[x]] or
   x = [{ ... }]. Tables compare as key sets, so key order does not count. *)
let rec equal_toml_value
          (a : Keeper_toml_loader.toml_value)
          (b : Keeper_toml_loader.toml_value)
  =
  let equal_entries xs ys =
    List.compare_lengths xs ys = 0
    && List.for_all
         (fun (key, x) ->
            match List.assoc_opt key ys with
            | Some y -> equal_toml_value x y
            | None -> false)
         xs
  in
  match a, b with
  | Keeper_toml_loader.Toml_string x, Keeper_toml_loader.Toml_string y -> String.equal x y
  | Keeper_toml_loader.Toml_int x, Keeper_toml_loader.Toml_int y -> Int.equal x y
  | Keeper_toml_loader.Toml_float x, Keeper_toml_loader.Toml_float y -> Float.equal x y
  | Keeper_toml_loader.Toml_bool x, Keeper_toml_loader.Toml_bool y -> Bool.equal x y
  | Keeper_toml_loader.Toml_string_array x, Keeper_toml_loader.Toml_string_array y ->
    List.equal String.equal x y
  | ( (Keeper_toml_loader.Toml_array x | Keeper_toml_loader.Toml_table_array x)
    , (Keeper_toml_loader.Toml_array y | Keeper_toml_loader.Toml_table_array y) ) ->
    List.equal equal_toml_value x y
  | ( (Keeper_toml_loader.Toml_table x | Keeper_toml_loader.Toml_inline_table x)
    , (Keeper_toml_loader.Toml_table y | Keeper_toml_loader.Toml_inline_table y) ) ->
    equal_entries x y
  | Keeper_toml_loader.Toml_offset_datetime x, Keeper_toml_loader.Toml_offset_datetime y
  | Keeper_toml_loader.Toml_local_datetime x, Keeper_toml_loader.Toml_local_datetime y
  | Keeper_toml_loader.Toml_local_date x, Keeper_toml_loader.Toml_local_date y
  | Keeper_toml_loader.Toml_local_time x, Keeper_toml_loader.Toml_local_time y ->
    String.equal x y
  | ( ( Keeper_toml_loader.Toml_string _
      | Keeper_toml_loader.Toml_int _
      | Keeper_toml_loader.Toml_float _
      | Keeper_toml_loader.Toml_bool _
      | Keeper_toml_loader.Toml_string_array _
      | Keeper_toml_loader.Toml_array _
      | Keeper_toml_loader.Toml_table _
      | Keeper_toml_loader.Toml_inline_table _
      | Keeper_toml_loader.Toml_table_array _
      | Keeper_toml_loader.Toml_offset_datetime _
      | Keeper_toml_loader.Toml_local_datetime _
      | Keeper_toml_loader.Toml_local_date _
      | Keeper_toml_loader.Toml_local_time _ )
    , _ ) -> false
;;

let index_toml_doc (doc : Keeper_toml_loader.toml_doc) =
  let index = Hashtbl.create (List.length doc) in
  List.iter (fun (key, value) -> Hashtbl.replace index key value) doc;
  index
;;

let registry_row_kind (row : Registry.setting) : Config_field_kind.t =
  match row.value_kind, row.value_range with
  | Registry.Boolean, (Registry.Unbounded | Registry.Integer_range _ | Registry.Float_range _)
    -> Config_field_kind.Boolean
  | Registry.Integer unit, Registry.Integer_range { min_inclusive; max_inclusive } ->
    Config_field_kind.Integer { min_inclusive; max_inclusive; unit = Some unit }
  | Registry.Integer unit, (Registry.Unbounded | Registry.Float_range _) ->
    Config_field_kind.Integer { min_inclusive = None; max_inclusive = None; unit = Some unit }
  | Registry.Float unit, Registry.Float_range { lower; upper } ->
    Config_field_kind.Float { lower; upper; unit = Some unit }
  | Registry.Float unit, (Registry.Unbounded | Registry.Integer_range _) ->
    Config_field_kind.Float { lower = None; upper = None; unit = Some unit }
  | Registry.String, (Registry.Unbounded | Registry.Integer_range _ | Registry.Float_range _)
    -> Config_field_kind.Line
;;

let kind_is_writable : Config_field_kind.t -> bool = function
  | Config_field_kind.Structured -> false
  | Config_field_kind.Boolean
  | Config_field_kind.Integer _
  | Config_field_kind.Float _
  | Config_field_kind.Line
  | Config_field_kind.Text
  | Config_field_kind.Enum _
  | Config_field_kind.Runtime_target _
  | Config_field_kind.String_list
  | Config_field_kind.Secret -> true
;;

let strip_toml_quotes (s : string) : string =
  let t = String.trim s in
  let len = String.length t in
  if len >= 2
     && ((t.[0] = '"' && t.[len - 1] = '"') || (t.[0] = '\'' && t.[len - 1] = '\''))
  then String.sub t 1 (len - 2)
  else t
;;

let split_dotted_key_segments (raw : string) : string list =
  let len = String.length raw in
  let buf = Buffer.create len in
  let acc = ref [] in
  let in_dq = ref false in
  let in_sq = ref false in
  let escaped = ref false in
  for i = 0 to len - 1 do
    let c = raw.[i] in
    if !escaped
    then (
      Buffer.add_char buf c;
      escaped := false)
    else if !in_dq
    then (
      Buffer.add_char buf c;
      if c = '\\' then escaped := true else if c = '"' then in_dq := false)
    else if !in_sq
    then (
      Buffer.add_char buf c;
      if c = '\'' then in_sq := false)
    else (
      match c with
      | '"' ->
        in_dq := true;
        Buffer.add_char buf c
      | '\'' ->
        in_sq := true;
        Buffer.add_char buf c
      | '.' ->
        acc := Buffer.contents buf :: !acc;
        Buffer.clear buf
      | _ -> Buffer.add_char buf c)
  done;
  acc := Buffer.contents buf :: !acc;
  List.rev !acc
;;

let split_table_key full_key =
  match List.rev (split_dotted_key_segments full_key) with
  | [] -> "", ""
  | [ leaf ] -> "", leaf
  | leaf :: rev_prefix -> String.concat "." (List.rev rev_prefix), leaf
;;

let is_secret_key ~table raw_key =
  let path = table @ List.map strip_toml_quotes (split_dotted_key_segments raw_key) in
  (* An account's key written in the file, and what it sends in its headers.
     The names say nothing of a secret; the tables they are in do. An export
     seals the same two ({!Server_settings_capture}). *)
  match path, List.rev path with
  | "providers" :: _ :: "headers" :: _ :: _, _ | _, "value" :: "credentials" :: _ -> true
  | _, name :: _ -> Secret_patterns.is_sensitive_config_key name
  | _, [] -> false
;;

let redact_value_secrets (text : string) : string =
  text |> Secret_patterns.redact_text |> Secret_patterns.redact_url_query_secrets
;;

let parse_target ~target ~keeper =
  match String_util.option_trim target, String_util.option_trim keeper with
  | None, _ ->
    Error
      ( "target"
      , "target query parameter is required (runtime | keeper:<name> | keeper_create | group:<id>)" )
  | Some "runtime", None -> Ok Target_runtime
  | Some "runtime", Some _ -> Error ("keeper", "keeper parameter is not valid for target=runtime")
  | Some "keeper_create", None -> Ok Target_keeper_create
  | Some "keeper_create", Some _ ->
    Error ("keeper", "keeper parameter is not valid for target=keeper_create")
  | Some "keeper", Some k ->
    if Keeper_config.validate_name k
    then Ok (Target_keeper k)
    else Error ("keeper", Keeper_config.invalid_name_error k)
  | Some "keeper", None -> Error ("keeper", "keeper parameter is required when target=keeper")
  | Some raw, None when String.starts_with ~prefix:"keeper:" raw ->
    let name = String.sub raw 7 (String.length raw - 7) |> String.trim in
    if Keeper_config.validate_name name
    then Ok (Target_keeper name)
    else Error ("target", Keeper_config.invalid_name_error name)
  | Some raw, None when String.starts_with ~prefix:"group:" raw ->
    let id = String.sub raw 6 (String.length raw - 6) |> String.trim in
    (match Patchbay_first_class.validate_slug id with
     | Ok _ -> Ok (Target_group id)
     | Error reason ->
       Error ("target", Printf.sprintf "invalid group id %S: %s" id reason))
  | Some raw, Some _ when String.starts_with ~prefix:"group:" raw ->
    Error ("keeper", "keeper parameter is not valid for target=group")
  | Some raw, _ ->
    Error
      ( "target"
      , Printf.sprintf
          "unknown target %S; expected runtime, keeper:<name>, keeper_create, or group:<id>"
          raw )
;;

type field_value =
  | Val_null
  | Val_bool of bool
  | Val_int of int
  | Val_float of float
  | Val_string of string
  | Val_string_list of string list
  | Val_structured of Yojson.Safe.t
  | Val_secret of
      { configured : bool
      ; masked : string
      ; source : string
      }

(* What a runtime field belongs to, read from its TOML table. A section is any
    table with no kind of its own, named by its id. *)
type entity =
  | Provider of string
  | Exact_lane of string
  | Addon_lane of string
  | Ssh_pool of string
  | Section of string

(* A runtime field's place on screen: its label, the entity it belongs to,
    the entity's title and the group inside that entity. Fields read from
    elsewhere (Keeper files, explicit connector fields) have none. *)
type entity_meta =
  { label : string
  ; entity : entity
  ; entity_title : string
  ; sub_group : string option
  }

type field_spec =
  { table : string
  ; key : string
  ; full_key : string
  ; env : env_binding option
  ; kind : Config_field_kind.t
  ; workspace_pools : string list
  ; current_value : field_value
  ; default_value : field_value
  ; provenance : provenance
  ; value_state : value_state
  ; shipped_value : field_value option
  ; reload_scope : reload_scope
  ; secret : bool
  ; writable : bool
  ; description : string
  ; problem : string option
  ; meta : entity_meta option
  }

type category_spec =
  { category : config_category
  ; id : string
  ; title : string
  ; fields : field_spec list
  }

type schema_data =
  { target : string
  ; keeper : string option
  ; has_keeper_field : bool
  ; file_exists : bool
  ; file_sha256 : string
  ; categories : category_spec list
  }

type error =
  | Refused of string
  | Not_found of string
  | Validation_failed of string
  | Store_unavailable of string

let secret_state_value ~configured ~source =
  Val_secret
    { configured
    ; masked = if configured then "[REDACTED]" else ""
    ; source
    }
;;

let toml_value_to_field_value ~secret = function
  | _ when secret -> secret_state_value ~configured:true ~source:"inline_redacted"
  | Keeper_toml_loader.Toml_string s -> Val_string (redact_value_secrets s)
  | Keeper_toml_loader.Toml_int i -> Val_int i
  | Keeper_toml_loader.Toml_float f -> Val_float f
  | Keeper_toml_loader.Toml_bool b -> Val_bool b
  | Keeper_toml_loader.Toml_string_array xs ->
    Val_string_list (List.map redact_value_secrets xs)
  | Keeper_toml_loader.Toml_array _
  | Keeper_toml_loader.Toml_table _
  | Keeper_toml_loader.Toml_inline_table _
  | Keeper_toml_loader.Toml_table_array _
  | Keeper_toml_loader.Toml_offset_datetime _
  | Keeper_toml_loader.Toml_local_datetime _
  | Keeper_toml_loader.Toml_local_date _
  | Keeper_toml_loader.Toml_local_time _ -> Val_string "<structured>"
;;

(* What a registry row shows, as a field's value. A setting left unset, blank
   text and a number JSON cannot hold read as none. *)
let field_value_of_display : Setting_display.t -> field_value = function
  | Setting_display.Bool value -> Val_bool value
  | Setting_display.Int value -> Val_int value
  | Setting_display.Float value -> if Float.is_finite value then Val_float value else Val_null
  | Setting_display.Text text ->
    let text = redact_value_secrets text in
    if String.equal (String.trim text) "" then Val_null else Val_string text
  | Setting_display.Withheld as shown -> Val_string (Setting_display.to_string shown)
  | Setting_display.Unset | Setting_display.Derived | Setting_display.Provider_default ->
    Val_null
;;

let registry_default_value (row : Registry.setting) =
  field_value_of_display (Registry.shown_default row)
;;

type system_one_switch =
  | Lane_switch
  | Question_switch of Runtime_schema.system_one_job

let system_one_switch_of_key = function
  | "system_one.enabled" -> Some Lane_switch
  | "system_one.board_attention" -> Some (Question_switch Board_attention)
  | "system_one.context_review" -> Some (Question_switch Context_review)
  | "system_one.skill_applicability" -> Some (Question_switch Skill_applicability)
  | _ -> None
;;

(* A key for one job cannot make another job available. Only flag the
   master switch when none of the enabled jobs has a key. *)
let system_one_problem switch =
  let module Config = System_one_config in
  let policy = Config.current () in
  let jobs =
    match switch with
    | Lane_switch -> Config.enabled_jobs policy
    | Question_switch job -> [ job ]
  in
  let route = Config.lane_destinations ~account_request:Runtime_account_access.Operator_call policy in
  let reasons =
    List.map (fun job -> match route job with Ok _ -> None | Error reason -> Some reason) jobs
  in
  if jobs <> [] && List.for_all (( = ) (Some Config.No_armed_destination)) reasons then (
    let variables =
      List.concat_map (fun job ->
        match Config.configured_route policy job with
        | None | Some (Model_order _) -> []
        | Some (Decision_servers (first, rest)) ->
          List.map (fun (d : Runtime_schema.system_one_destination) -> d.api_key_env)
            (first :: rest)) jobs
      |> List.sort_uniq String.compare
    in
    Some (Printf.sprintf "no destination holds a key, start the server with %s"
            (String.concat " or " variables)))
  else
    match switch with
    | Question_switch _ when List.mem (Some Config.Lane_disabled) reasons ->
      Some "system_one.enabled is off, so nothing is asked"
    | Question_switch job ->
      List.find_map
        (function
          | Some (Config.Order_unavailable detail) -> Some detail
          | Some Config.Policy_changed -> Some "the decision settings changed, refresh to see the current route"
          | Some Config.Route_unconfigured ->
            (match job with
             | Board_attention -> None
             | Context_review | Skill_applicability ->
               Some "choose a model order or decision servers for this job in [system_one.routes]")
          | None
          | Some (Config.Lane_disabled | Config.No_armed_destination
                 | Config.Board_attention_disabled | Config.Context_review_disabled
                 | Config.Skill_applicability_disabled
                 | Config.Keeper_excluded | Config.Access_unpublished
                 | Config.Host_account_not_shared) -> None)
        reasons
    | Lane_switch -> None
;;

(* Exhaustive mapping over every top-level table of [runtime.toml]. *)
let category_of_runtime_namespace : Runtime_toml_namespace.t -> config_category = function
  | Runtime_toml_namespace.Runtime -> Cat_routing_failover
  | Runtime_toml_namespace.Providers
  | Runtime_toml_namespace.Media_readers
  | Runtime_toml_namespace.Official_clients -> Cat_runtime_providers
  | Runtime_toml_namespace.Exec
  | Runtime_toml_namespace.Egress
  | Runtime_toml_namespace.Lsp
  | Runtime_toml_namespace.Machines
  | Runtime_toml_namespace.Transport
  | Runtime_toml_namespace.Sandbox
  | Runtime_toml_namespace.Workspace_cleanup
  | Runtime_toml_namespace.Lane_addons
  | Runtime_toml_namespace.Session
  | Runtime_toml_namespace.Keeper_oauth
  | Runtime_toml_namespace.Mcp_client
  | Runtime_toml_namespace.One_password
  | Runtime_toml_namespace.Host_pressure -> Cat_sandbox_infra
  | Runtime_toml_namespace.Voice
  | Runtime_toml_namespace.Voice_bridge
  | Runtime_toml_namespace.Slack
  | Runtime_toml_namespace.Slack_socket
  | Runtime_toml_namespace.Slack_files
  | Runtime_toml_namespace.Slack_events
  | Runtime_toml_namespace.Slack_caches
  | Runtime_toml_namespace.Discord
  | Runtime_toml_namespace.Discord_files
  | Runtime_toml_namespace.Telegram
  | Runtime_toml_namespace.Imessage
  | Runtime_toml_namespace.Browser
  | Runtime_toml_namespace.Vision
  | Runtime_toml_namespace.Generated_media
  | Runtime_toml_namespace.Peer_artifact
  | Runtime_toml_namespace.Result_filter
  | Runtime_toml_namespace.Attachments -> Cat_economy_connectors
  | Runtime_toml_namespace.System_one
  | Runtime_toml_namespace.Skills
  | Runtime_toml_namespace.Repositories
  | Runtime_toml_namespace.Memory_os
  | Runtime_toml_namespace.Wiki_contents
  | Runtime_toml_namespace.Web_search
  | Runtime_toml_namespace.Board -> Cat_memory_knowledge
  | Runtime_toml_namespace.Keeper_readers
  | Runtime_toml_namespace.Keeper_settings
  | Runtime_toml_namespace.Bootstrap
  | Runtime_toml_namespace.Reactive
  | Runtime_toml_namespace.Autonomous
  | Runtime_toml_namespace.Heartbeat
  | Runtime_toml_namespace.Turn
  | Runtime_toml_namespace.Approval
  | Runtime_toml_namespace.Patch_walks -> Cat_keepers_autonomy
  | Runtime_toml_namespace.Tui
  | Runtime_toml_namespace.Wire_capture
  | Runtime_toml_namespace.Debug
  | Runtime_toml_namespace.Supervisor
  | Runtime_toml_namespace.Metrics
  | Runtime_toml_namespace.Maintenance
  | Runtime_toml_namespace.Operator
  | Runtime_toml_namespace.Otel
  | Runtime_toml_namespace.Dashboard
  | Runtime_toml_namespace.Shutdown
  | Runtime_toml_namespace.Process_memory_log
  | Runtime_toml_namespace.Graphql_hive -> Cat_observability_ops
;;

(* Only a table read by this build can offer settings. An unknown name
   leaves the runtime in setup, where the operator can edit the raw file. *)
let category_of_runtime_key full_key =
  match split_dotted_key_segments full_key with
  | first :: _ ->
    Option.map category_of_runtime_namespace
      (Runtime_toml_namespace.of_key (strip_toml_quotes first))
  | [] -> None
;;

let registry_reload_scope (row : Registry.setting) : reload_scope =
  match row.applies with
  | Registry.On_save -> Hot_reload
  | Registry.After_restart -> Restart_required
;;

let saved_value_holds_at_once full_key =
  match Registry.find_by_toml_key full_key with
  | Some { Registry.applies = Registry.On_save; _ } -> true
  | Some { Registry.applies = Registry.After_restart; _ } | None -> false
;;

(* By the table, never by a name inside it: a service, an order, an
   SSH server and a Keeper carry the operator's own word, and one called
   [server] names no listener. A table that is not here waits for a restart. *)
let classify_runtime_key_reload_scope (full_key : string) : reload_scope =
  match split_dotted_key_segments full_key |> List.map strip_toml_quotes with
  (* A save publishes these. *)
  | ("providers" | "runtime" | "media_readers" | "keeper_readers" | "browser"
    | "machines" | "system_one" | "skills") :: _
  | "lsp" :: "servers" :: _
  (* The file is read again at each use. *)
  | ("voice" | "egress") :: _
  | "exec" :: "ssh" :: "endpoints" :: _
  (* The TUI applies its own settings as they are saved. *)
  | "tui" :: _
  (* The connectors follow the save. *)
  | [ ("slack" | "discord"); ("enabled" | "trigger_policy") ]
  | [ "telegram"; "enabled" ]
  | [ "imessage"
    ; ( "enabled" | "reply_mode" | "poll_interval_sec" | "chat_db_path"
      | "self_chat_guid" | "cursor_path" )
    ] -> Hot_reload
  | _ -> if saved_value_holds_at_once full_key then Hot_reload else Restart_required
;;

let title_case_leaf (raw : string) : string =
  let clean = strip_toml_quotes raw in
  let parts =
    String.split_on_char '_' clean
    |> List.concat_map (String.split_on_char '-')
    |> List.filter (fun s -> not (String.equal s ""))
  in
  match parts with
  | [] -> clean
  | _ ->
    List.map
      (fun w ->
         let lw = String.lowercase_ascii w in
         match lw with
         | "api" | "url" | "ssh" | "tts" | "stt" | "ui" | "cli" | "id" | "tls" | "http"
         | "mcp" | "vm" | "gc" | "ms" | "s" | "sec" -> String.uppercase_ascii lw
         | _ -> String.capitalize_ascii lw)
      parts
    |> String.concat " "
;;

let human_leaf_label_en ~table ~key : string =
  let leaf = String.lowercase_ascii (strip_toml_quotes key) in
  let sub =
    match List.rev (split_dotted_key_segments table) with
    | last :: _ -> String.lowercase_ascii (strip_toml_quotes last)
    | [] -> ""
  in
  match sub, leaf with
  | "credentials", "type" -> "Auth Type"
  | "credentials", ("key" | "api-key" | "api_key" | "env") -> "API Key / Env"
  | "credentials", ("token-path" | "token_path") -> "Token Path"
  | "headers", _ -> "Header (" ^ strip_toml_quotes key ^ ")"
  | "usage-read", "url" -> "Usage Poll URL"
  | "usage-read", ("kind" | "type") -> "Usage Format"
  | "capabilities", "tools" -> "Tool Calling"
  | "capabilities", "streaming" -> "Streaming"
  | "capabilities", "vision" -> "Vision"
  | "capabilities", ("prompt-caching" | "prompt_caching") -> "Prompt Caching"
  | _, ("tools-support" | "tools_support") -> "Tool Calling"
  | _, ("supports-image-input" | "supports_image_input") -> "Vision"
  | _, ("supports-prompt-caching" | "supports_prompt_caching") -> "Prompt Caching"
  | _, "streaming" -> "Streaming"
  | _, ("explicit-context-cache-ttl-s" | "explicit_context_cache_ttl_s") ->
    "Explicit Cache TTL (s)"
  | _, "store" -> "Server Response Store"
  | _, ("display-name" | "display_name") -> "Display Name"
  | _, "protocol" -> "Protocol"
  | _, "endpoint" -> "Endpoint URL"
  | _, "command" -> "CLI Command"
  | _, "args" -> "CLI Args"
  | _, ("connect-timeout-s" | "connect_timeout_s") -> "Connect Timeout (s)"
  | _, ("exact-body-timeout-s" | "exact_body_timeout_s") -> "Body Timeout (s)"
  | _, ("timeout-s" | "timeout_s" | "request-timeout-s" | "request_timeout_s") ->
    "Request Timeout (s)"
  | _, ("max-retries" | "max_retries") -> "Max Retries"
  | "slack", "enabled" -> "Slack Enabled"
  | "discord", "enabled" -> "Discord Enabled"
  | "telegram", "enabled" -> "Telegram Enabled"
  | "imessage", "enabled" -> "iMessage Enabled"
  | "imessage", "reply_mode" -> "Reply Mode"
  | "imessage", "poll_interval_sec" -> "Poll Interval (s)"
  | "imessage", "chat_db_path" -> "Chat DB Path"
  | "imessage", "self_chat_guid" -> "Self-Chat GUID"
  | "imessage", "cursor_path" -> "Cursor Path"
  | _, "enabled" -> "Enabled"
  | _, "model" -> "API Model ID"
  | _, ("max-context" | "max_context" | "context-window" | "context_window") ->
    "Max Context"
  | _, ("max-output-tokens" | "max_output_tokens") -> "Max Output Tokens"
  | _, "temperature" -> "Temperature"
  | "runtime", "default" -> "Default Order"
  | _, ("candidates" | "order" | "members") -> "Failover Order"
  | _, "host" -> "Host"
  | _, "port" -> "Port"
  | _, ("user" | "unix_user") -> "User"
  | _, ("max_sessions" | "max_concurrent") -> "Max Sessions"
  | _, "tts_provider" -> "TTS Provider"
  | _, "voice_id" -> "Voice ID"
  | _, "model_id" -> "Model ID"
  | _, "theme" -> "Theme"
  | _, "locale" -> "Locale"
  | _, "refresh_ms" -> "Refresh (ms)"
  | _ -> title_case_leaf key
;;

(* The names the file gives its accounts, by account. *)
let provider_display_names_of (doc : (string * Keeper_toml_loader.toml_value) list) =
  let names : (string, string) Hashtbl.t = Hashtbl.create 32 in
  List.iter
    (fun (full_key, v) ->
       match split_dotted_key_segments full_key with
       | top :: pid :: rest
         when String.equal (String.lowercase_ascii (strip_toml_quotes top)) "providers" ->
         let pid = strip_toml_quotes pid in
         let pid_lc = String.lowercase_ascii pid in
         if not (String.equal pid_lc "")
         then (
           match rest, v with
           | [ leaf ], Keeper_toml_loader.Toml_string s ->
             let l = String.lowercase_ascii (strip_toml_quotes leaf) in
             let trimmed = String.trim s in
             if (String.equal l "display-name" || String.equal l "display_name")
                && not (String.equal trimmed "")
             then Hashtbl.replace names pid_lc trimmed
           | ( _
             , ( Keeper_toml_loader.Toml_string _
               | Keeper_toml_loader.Toml_int _
               | Keeper_toml_loader.Toml_float _
               | Keeper_toml_loader.Toml_bool _
               | Keeper_toml_loader.Toml_string_array _
               | Keeper_toml_loader.Toml_array _
               | Keeper_toml_loader.Toml_table _
               | Keeper_toml_loader.Toml_inline_table _
               | Keeper_toml_loader.Toml_table_array _
               | Keeper_toml_loader.Toml_offset_datetime _
               | Keeper_toml_loader.Toml_local_datetime _
               | Keeper_toml_loader.Toml_local_date _
               | Keeper_toml_loader.Toml_local_time _ ) ) -> ())
       | _ -> ())
    doc;
  names
;;

let classify_entity_metadata ~provider_display_names ~table ~key =
  let segs = split_dotted_key_segments table |> List.map strip_toml_quotes in
  let provider_title pid =
    match Hashtbl.find_opt provider_display_names (String.lowercase_ascii pid) with
    | Some title -> title
    | None -> title_case_leaf pid
  in
  let entity, entity_title, sub_group =
    match segs with
    | "providers" :: pid :: rest when not (String.equal pid "") ->
      let sub =
        match rest with
        | [] -> None
        | sub_name :: _ -> Some (String.lowercase_ascii sub_name)
      in
      Provider pid, provider_title pid, sub
    | "runtime" :: "exact_output_lanes" :: lid :: _ when not (String.equal lid "") ->
      Exact_lane lid, "Exact: " ^ lid, None
    | "runtime" :: "addon_exact_lanes" :: lid :: _ when not (String.equal lid "") ->
      Addon_lane lid, "Add-on: " ^ lid, None
    | "runtime" :: "assignments" :: _ ->
      Section "runtime:assignments", "Keeper Assignments", None
    | "runtime" :: _ -> Section "runtime:default", "Default Routing", None
    | "exec" :: "ssh" :: "endpoints" :: endpoint :: _
      when not (String.equal endpoint "") ->
      Ssh_pool endpoint, "SSH: " ^ endpoint, None
    | "exec" :: "ssh" :: _ -> Section "ssh:global", "SSH Global", None
    | "sandbox" :: _ -> Section "sandbox", "Sandbox", None
    | "voice" :: _ -> Section "voice", "Voice TTS/STT", None
    | "slack" :: _ -> Section "slack", "Slack", None
    | "discord" :: _ -> Section "discord", "Discord", None
    | "telegram" :: _ -> Section "telegram", "Telegram", None
    | "imessage" :: _ -> Section "imessage", "iMessage", None
    | "browser" :: _ -> Section "browser", "Browser", None
    | "candle" :: _ -> Section "candle", "Candle Economy", None
    | "system_one" :: _ -> Section "system_one", "System One", None
    | "web_search" :: _ -> Section "web_search", "Web Search", None
    | "skills" :: _ -> Section "skills", "Skills", None
    | "repositories" :: _ -> Section "repositories", "Repositories", None
    | "tui" :: _ -> Section "tui", "TUI & Display", None
    | "turn" :: _ -> Section "turn", "Keeper Turns", None
    | "wire_capture" :: _ -> Section "wire_capture", "Wire Capture", None
    | "otel" :: _ -> Section "otel", "OpenTelemetry", None
    | "metrics" :: _ -> Section "metrics", "Metrics", None
    | top :: _ ->
      if not (String.equal top "")
      then Section top, title_case_leaf top, None
      else Section "general", "General", None
    | [] ->
      let prefix =
        match String.index_opt key '_' with
        | Some i when i > 0 -> String.sub key 0 i
        | Some _ | None -> "general"
      in
      Section (String.lowercase_ascii prefix), "General", None
  in
  { label = human_leaf_label_en ~table ~key; entity; entity_title; sub_group }
;;

(* Where a connector field's default comes from. [Code_default] is a value
   the connector derives in code when the key is blank or left out; the field
   then has no shipped value to compare a written one with. *)
type connector_default =
  | Shipped_default
  | Code_default of field_value

(* This build's config/runtime.toml, parsed by the same parser as the
   workspace file (which normalizes line ends and string escapes first), so a
   value written as shipped compares equal. Parsed on first use and kept: the
   table is never written after it is built. Two fibers that race here both
   parse the same embedded text and keep equal tables. *)
let shipped_runtime_index = Atomic.make None

let shipped_runtime_values () =
  match Atomic.get shipped_runtime_index with
  | Some parsed -> parsed
  | None ->
    let parsed =
      match Embedded_config.read Config_dir_resolver.runtime_toml_filename with
      | None -> Error "the file is not embedded"
      | Some text -> Result.map index_toml_doc (Keeper_toml_loader.parse_toml text)
    in
    Atomic.set shipped_runtime_index (Some parsed);
    parsed
;;

let runtime_schema_with_shipped ~base_path ~shipped_values =
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  let file_exists = Sys.file_exists runtime_path in
  let raw_res =
    if not file_exists
    then Ok ""
    else (
      match Fs_compat.load_file runtime_path with
      | content -> Ok content
      | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
      | exception Sys_error msg -> Error msg)
  in
  match raw_res with
  | Error msg -> Error (Store_unavailable ("runtime.toml read failed: " ^ msg))
  | Ok raw_text ->
    let file_sha256 = Agent_core_sha256.hex raw_text in
    let doc_res =
      if String.equal (String.trim raw_text) ""
      then Ok []
      else Keeper_toml_loader.parse_toml raw_text
    in
    (match doc_res with
     | Error detail -> Error (Validation_failed ("runtime.toml parse failed: " ^ detail))
     | Ok doc ->
       let provider_display_names = provider_display_names_of doc in
       let written_values = index_toml_doc doc in
       let file_value_state full_key shipped =
         match Hashtbl.find_opt written_values full_key, shipped with
         | None, (Some _ | None) -> Inherited
         | Some written, Some shipped when equal_toml_value written shipped ->
           Written_as_shipped
         | Some _, Some _ -> Written_unlike_shipped
         | Some _, None -> Written_unshipped
       in
       let by_cat : (config_category, field_spec list) Hashtbl.t = Hashtbl.create 8 in
       List.iter (fun c -> Hashtbl.replace by_cat c []) all_config_categories;
       let push cat spec =
         let prev =
           match Hashtbl.find_opt by_cat cat with
           | Some lst -> lst
           | None -> []
         in
         Hashtbl.replace by_cat cat (spec :: prev)
       in
       let make_runtime_field ?env ?problem ~table ~key ~full_key ~kind ~current_value
           ~default_value ~provenance ~reload_scope ~secret ~writable ~description () =
         let meta = classify_entity_metadata ~provider_display_names ~table ~key in
         let shipped = Hashtbl.find_opt shipped_values full_key in
         { table
         ; key
         ; full_key
         ; env
         ; kind
         ; current_value
         ; default_value
         ; provenance
         ; value_state = file_value_state full_key shipped
         ; shipped_value = Option.map (toml_value_to_field_value ~secret) shipped
         ; workspace_pools = []
         ; reload_scope
         ; secret
         ; writable
         ; description
         ; problem
         ; meta = Some meta
         }
       in
       (* 1. Project runtime routing & failover fields in Cat_routing_failover *)
       let runtime_default_val = List.assoc_opt "runtime.default" doc in
       push
         Cat_routing_failover
         (make_runtime_field ~table:"runtime" ~key:"default" ~full_key:"runtime.default"
            ~kind:Config_field_kind.Line
            ~current_value:
              (match runtime_default_val with
               | Some v -> toml_value_to_field_value ~secret:false v
               | None -> Val_null)
            ~default_value:Val_null
            ~provenance:
              (if Option.is_some runtime_default_val then Prov_project else Prov_default)
            ~reload_scope:Hot_reload ~secret:false ~writable:true
            ~description:"The order of the Keepers with no order of their own" ());
       (* 1b. Explicit connector runtime fields in Cat_economy_connectors.
          [Shipped_default] reads the default from this build's
          config/runtime.toml, the file [value_state] compares a written value
          with. A connector reads a key the workspace leaves out from that
          same file, so the default lives in one place. *)
       let push_explicit_runtime_field
             ?env_knob
             ?parse_env
             ?redact_value
             ~cat ~table ~key ~kind ~default ~reload ~description ()
         =
         let full_key = table ^ "." ^ key in
         let default_value =
           match default with
           | Code_default value -> value
           | Shipped_default ->
             (match Hashtbl.find_opt shipped_values full_key with
              | Some v -> toml_value_to_field_value ~secret:false v
              | None ->
                raise
                  (Env_config_core.Config_error
                     ("this build's config/runtime.toml has no " ^ full_key)))
         in
         let current_opt = List.assoc_opt full_key doc in
         let apply_redact v =
           match redact_value with
           | Some f -> f v
           | None -> v
         in
         let env_name_opt = Option.map Env_setting.String_opt_knob.env_name env_knob in
         let env_value_opt =
           match env_knob with
           | None -> None
           | Some knob ->
             let raw_opt =
               match Env_setting.String_opt_knob.get knob with
               | Some _ as v -> v
               | None ->
                 Config_boot_overrides.get_opt (Env_setting.String_opt_knob.env_name knob)
                 |> String_util.option_trim
             in
             Option.map
               (fun raw ->
                  match parse_env with
                  | Some f -> f raw
                  | None -> Val_string raw)
               raw_opt
         in
         let current_value, provenance =
           match current_opt with
           | Some v -> apply_redact (toml_value_to_field_value ~secret:false v), Prov_project
           | None ->
             (match env_value_opt with
              | Some ev -> apply_redact ev, Prov_env_override
              | None -> default_value, Prov_default)
         in
         let field =
           make_runtime_field
             ?env:
               (Option.map
                  (fun name -> { name; precedence = File_over_env })
                  env_name_opt)
             ~table ~key ~full_key ~kind ~current_value
             ~default_value ~provenance ~reload_scope:reload ~secret:false ~writable:true
             ~description ()
         in
         (* The shipped value is masked the way the written one is. *)
         push cat { field with shipped_value = Option.map apply_redact field.shipped_value }
       in
       push_explicit_runtime_field ~cat:Cat_economy_connectors ~table:"slack" ~key:"enabled"
         ~kind:Config_field_kind.Boolean ~default:Shipped_default ~reload:Hot_reload
         ~description:
           "Enable or disable the Slack connector (Socket Mode & per-Keeper dedicated apps). Applies immediately without restarting the server."
         ();
       push_explicit_runtime_field ~cat:Cat_economy_connectors ~table:"slack"
         ~key:"trigger_policy" ~kind:Config_field_kind.Line
         ~default:Shipped_default ~reload:Hot_reload
         ~description:
           "When Slack bots reply: mention_or_thread, mention_only, or all."
         ();
       push_explicit_runtime_field ~cat:Cat_economy_connectors ~table:"discord" ~key:"enabled"
         ~kind:Config_field_kind.Boolean ~default:Shipped_default ~reload:Hot_reload
         ~description:
           "Enable or disable the Discord connector. Applies immediately without restarting the server."
         ();
       push_explicit_runtime_field ~cat:Cat_economy_connectors ~table:"discord"
         ~key:"trigger_policy" ~kind:Config_field_kind.Line
         ~default:Shipped_default ~reload:Hot_reload
         ~description:
           "When Discord bot replies: mention_or_thread, mention_only, all, or user_only:<USER_ID>."
         ();
       push_explicit_runtime_field ~cat:Cat_economy_connectors ~table:"telegram"
         ~key:"enabled" ~kind:Config_field_kind.Boolean ~default:Shipped_default
         ~reload:Hot_reload
         ~description:
           "Enable or disable the Telegram connector. Applies immediately without restarting the server."
         ();
       push_explicit_runtime_field ~cat:Cat_economy_connectors ~table:"imessage"
         ~key:"enabled" ~kind:Config_field_kind.Boolean ~default:Shipped_default
         ~reload:Hot_reload
         ~description:
           "Enable or disable the iMessage connector. Applies immediately without restarting the server."
         ();
       push_explicit_runtime_field ~env_knob:Env_setting.String_opt_knob.Imessage_reply_mode
         ~cat:Cat_economy_connectors ~table:"imessage" ~key:"reply_mode"
         ~kind:Config_field_kind.Line ~default:(Code_default (Val_string "")) ~reload:Hot_reload
         ~description:
           "iMessage reply routing mode: self-chat (default when blank) or source-chat." ();
       push_explicit_runtime_field
         ~env_knob:Env_setting.String_opt_knob.Imessage_poll_interval_sec
         ~parse_env:(fun raw ->
           match float_of_string_opt (String.trim raw) with
           | Some seconds when Float.is_finite seconds -> Val_float seconds
           | Some _ | None -> Val_string raw)
         ~cat:Cat_economy_connectors ~table:"imessage" ~key:"poll_interval_sec"
         ~kind:
           (Config_field_kind.Float
              { lower = Some (Config_field_kind.Inclusive Env_config_imessage.Poll_interval.min)
              ; upper = Some (Config_field_kind.Inclusive Env_config_imessage.Poll_interval.max)
              ; unit = Some Shared_types.Number_unit.Seconds_between
              })
         ~default:(Code_default (Val_float (Env_config_imessage.Poll_interval.default :> float))) ~reload:Hot_reload
         ~description:"How often the iMessage connector reads chat.db, in seconds." ();
       push_explicit_runtime_field ~env_knob:Env_setting.String_opt_knob.Imessage_chat_db_path
         ~cat:Cat_economy_connectors ~table:"imessage" ~key:"chat_db_path"
         ~kind:Config_field_kind.Line ~default:(Code_default (Val_string "")) ~reload:Hot_reload
         ~description:
           "Optional override path to Messages.app chat.db (blank uses $HOME/Library/Messages/chat.db)."
         ();
       push_explicit_runtime_field
         ~env_knob:Env_setting.String_opt_knob.Imessage_self_chat_guid
         ~redact_value:(function
           | Val_string s when not (String.equal (String.trim s) "") ->
             Val_string (Imessage_chat_db.redact_chat_guid s)
           | ( Val_string _ | Val_null | Val_bool _ | Val_int _ | Val_float _
             | Val_string_list _ | Val_structured _ | Val_secret _ ) as other ->
             other)
         ~cat:Cat_economy_connectors ~table:"imessage" ~key:"self_chat_guid"
         ~kind:Config_field_kind.Line ~default:(Code_default (Val_string "")) ~reload:Hot_reload
         ~description:
           "Optional explicit note-to-self chat GUID for self-chat mode (blank auto-resolves from chat.db). Displayed masked."
         ();
       push_explicit_runtime_field ~env_knob:Env_setting.String_opt_knob.Imessage_cursor_path
         ~cat:Cat_economy_connectors ~table:"imessage" ~key:"cursor_path"
         ~kind:Config_field_kind.Line ~default:(Code_default (Val_string "")) ~reload:Hot_reload
         ~description:"Optional override path for the durable iMessage ROWID cursor JSON file."
         ();
       (* 2. Project every Keeper_runtime_setting_registry row *)
       List.iter
         (fun (row : Registry.setting) ->
            let toml_key_opt = Registry.toml_key_opt row in
            let full_key = Option.value toml_key_opt ~default:row.env_name in
            let table, key = split_table_key full_key in
            (* Keep the transport filter for the settings registry. On
               screen put file deadlines beside their connectors, just
               like other fields of those same tables. *)
            let cat =
              match Runtime_toml_namespace.of_key table with
              | Some ns when ns = Slack_files || ns = Discord_files ->
                category_of_runtime_namespace ns
              | Some _ | None -> category_of_registry_category row.category
            in
            (* The registry says which rows hold a credential. A name says less:
               [vision.max_output_tokens] counts tokens and [one_password.op]
               is the path of a program. *)
            let is_cred =
              match row.effective with
              | Registry.Credential_presence -> true
              | Registry.Reader _ -> false
            in
            let configured_opt = Option.bind toml_key_opt (fun k -> List.assoc_opt k doc) in
            let env_set =
              Registry.reads_process_env row
              && Config_boot_overrides.source row.env_name = Config_boot_overrides.Env
              && ((not is_cred)
                  || Option.is_some (String_util.option_trim (Sys.getenv_opt row.env_name)))
            in
            let provenance =
              if env_set
              then Prov_env_override
              else if Option.is_some configured_opt
              then Prov_project
              else Prov_default
            in
            let current_value =
              if is_cred
              then (
                let configured = env_set || Option.is_some configured_opt in
                let source =
                  if env_set
                  then "env:" ^ row.env_name
                  else if Option.is_some configured_opt
                  then "inline_redacted"
                  else "unset"
                in
                secret_state_value ~configured ~source)
              else if env_set
              then (
                match Registry.shown_value row with
                | shown -> field_value_of_display shown
                | exception Env_config_core.Config_error _ -> Val_null)
              else (
                match configured_opt with
                | Some v -> toml_value_to_field_value ~secret:false v
                | None
                  when Option.is_some toml_key_opt
                       && Option.is_some (Config_boot_overrides.get_typed_opt row.env_name) ->
                  registry_default_value row
                | None ->
                  (match Registry.shown_value row with
                   | shown -> field_value_of_display shown
                   | exception Env_config_core.Config_error _ -> Val_null))
            in
            let kind = if is_cred then Config_field_kind.Secret else registry_row_kind row in
            let writable = Option.is_some toml_key_opt in
            push
              cat
              (make_runtime_field
                 ?env:
                   (* A Toml_only row never reads the variable of its name. *)
                   (if Registry.reads_process_env row
                    then Some { name = row.env_name; precedence = Env_over_file }
                    else None)
                 ?problem:
                   (* A value the file holds is judged when the server reads
                      it, and blank text there reads as none. *)
                   (match current_value with
                    | Val_string text when not (String.equal (String.trim text) "") -> None
                    | Val_string _ | Val_null -> row.unset_problem ()
                    | Val_bool _ | Val_int _ | Val_float _ | Val_string_list _
                    | Val_structured _ | Val_secret _ -> None)
                 ~table ~key ~full_key ~kind ~current_value
                 ~default_value:
                   (* Typed like the current value, so a screen can mark a
                      number's default without parsing display text. *)
                   (if is_cred then Val_null else registry_default_value row)
                 ~provenance ~reload_scope:(registry_reload_scope row) ~secret:is_cred ~writable
                 ~description:row.description ()))
         Registry.all;
       (* 3. Project additional declared runtime.toml keys with redaction *)
       let known_keys = Hashtbl.create 128 in
       List.iter
         (fun k -> Hashtbl.replace known_keys k ())
         ("runtime.default" :: Keeper_runtime_config.connector_keys);
       List.iter
         (fun row ->
            Option.iter (fun k -> Hashtbl.replace known_keys k ()) (Registry.toml_key_opt row))
         Registry.all;
       (* Which of the tables with numbers a table of the file is. *)
       let number_table table : Runtime_number_key.table option =
         match List.map strip_toml_quotes (split_dotted_key_segments table) with
         | [ "providers"; _ ] -> Some Provider
         | [ "providers"; _; sub ] when String.equal sub Runtime_number_key.usage_read_table ->
           Some Provider_usage_read
         | [ "providers"; _; sub ] when String.equal sub Runtime_number_key.shared_dispatch_table
           -> Some Provider_shared_dispatch
         | [ "runtime"; "services"; _; "models"; _ ] -> Some Service_model
         | [ "runtime"; "services"; _; "models"; _; sub ]
           when String.equal sub Runtime_number_key.capabilities_table ->
           Some Service_model_capabilities
         | _ -> None
       in
       (* A number the runtime parser reads in one of them, as
          Runtime_number_key declares it. *)
       let declared_number ~table ~key =
         Option.bind (number_table table) (fun number_table ->
           Runtime_number_key.in_table number_table (strip_toml_quotes key))
       in
       (* Text the parser takes only from a fixed list, by full key. *)
       let choices_by_key =
         [ ( Runtime_keeper_readers.operator_keepers_path
           , List.map
               Runtime_keeper_readers.spelling
               Runtime_keeper_readers.all_of_operator_keepers )
         ; ( Skill_source_config.available_list_key
           , List.map
               Skill_source_config.available_list_to_string
               Skill_source_config.all_of_available_list )
         ]
       in
       let ttl_kind = Runtime_number_key.(kind Explicit_context_cache_ttl_s) in
       List.iter
         (fun (full_key, toml_v) ->
            match category_of_runtime_key full_key with
            | None -> ()
            | Some _ when Hashtbl.mem known_keys full_key -> ()
            | Some cat ->
              Hashtbl.replace known_keys full_key ();
              let table, key = split_table_key full_key in
              let written_whole, written_fractional =
                match toml_v with
                | Keeper_toml_loader.Toml_int _ -> true, false
                | Keeper_toml_loader.Toml_float _ -> false, true
                | Keeper_toml_loader.Toml_bool _
                | Keeper_toml_loader.Toml_string _
                | Keeper_toml_loader.Toml_string_array _
                | Keeper_toml_loader.Toml_array _
                | Keeper_toml_loader.Toml_table _
                | Keeper_toml_loader.Toml_inline_table _
                | Keeper_toml_loader.Toml_table_array _
                | Keeper_toml_loader.Toml_offset_datetime _
                | Keeper_toml_loader.Toml_local_datetime _
                | Keeper_toml_loader.Toml_local_date _
                | Keeper_toml_loader.Toml_local_time _ -> false, false
              in
              let declared_number = declared_number ~table ~key in
              (* A declared number written as a number is not a secret: the
                 declaration wins over the word match, which would take
                 max-tokens for a token. Any other value keeps the match. *)
              let sec =
                not (Option.is_some declared_number && (written_whole || written_fractional))
                && is_secret_key ~table:[] full_key
              in
              (* The declared kind applies when the value is the literal the
                 parser takes. Another one (max-tokens = 4096.0,
                 connect-timeout-s = 30) is refused when the runtime loads;
                 the screen shows it as written so it can be fixed there. *)
              let declared_kind =
                Option.bind declared_number (fun number ->
                  let fits =
                    match Runtime_number_key.literal number with
                    | Runtime_number_key.Whole_literal -> written_whole
                    | Runtime_number_key.Fractional_literal -> written_fractional
                    | Runtime_number_key.Either_literal -> written_whole || written_fractional
                  in
                  if fits then Some (Runtime_number_key.kind number) else None)
              in
              let kind =
                if sec
                then Config_field_kind.Secret
                else (
                  match declared_kind with
                  | Some kind -> kind
                  | None -> (
                  match toml_v with
                  | Keeper_toml_loader.Toml_bool _ -> Config_field_kind.Boolean
                  (* No schema row declares this key, so nothing says what
                     its number measures. *)
                  | Keeper_toml_loader.Toml_int _ ->
                    Config_field_kind.Integer
                      { min_inclusive = None; max_inclusive = None; unit = None }
                  | Keeper_toml_loader.Toml_float _ ->
                    Config_field_kind.Float { lower = None; upper = None; unit = None }
                  (* Text outside the list is refused when the runtime loads;
                     a choice would show another option in its place. *)
                  | Keeper_toml_loader.Toml_string written ->
                    (match List.assoc_opt full_key choices_by_key with
                     | Some choices when List.mem written choices ->
                       Config_field_kind.enum_of_choices_or_invalid full_key choices
                     | Some _ | None -> Config_field_kind.Line)
                  | Keeper_toml_loader.Toml_string_array _ -> Config_field_kind.String_list
                  | Keeper_toml_loader.Toml_array _
                  | Keeper_toml_loader.Toml_table _
                  | Keeper_toml_loader.Toml_inline_table _
                  | Keeper_toml_loader.Toml_table_array _
                  | Keeper_toml_loader.Toml_offset_datetime _
                  | Keeper_toml_loader.Toml_local_datetime _
                  | Keeper_toml_loader.Toml_local_date _
                  | Keeper_toml_loader.Toml_local_time _ -> Config_field_kind.Structured))
              in
              let reload_scope = classify_runtime_key_reload_scope full_key in
              push
                cat
                (make_runtime_field
                   ?problem:
                     (if equal_toml_value toml_v (Keeper_toml_loader.Toml_bool true)
                      then Option.bind (system_one_switch_of_key full_key) system_one_problem
                      else None)
                   ~table ~key ~full_key ~kind
                   ~current_value:(toml_value_to_field_value ~secret:sec toml_v)
                   ~default_value:Val_null ~provenance:Prov_project ~reload_scope ~secret:sec
                   (* A change names the table it goes into, so a value above
                      every table is changed in the file. *)
                   ~writable:(kind_is_writable kind && not (String.equal table ""))
                   ~description:("Declared runtime.toml key " ^ full_key) ()))
         doc;
       (* 4. Optional fields that have no value in the embedded file. *)
       let seen_providers : (string, unit) Hashtbl.t = Hashtbl.create 16 in
       let provider_order = ref [] in
       let add_provider pid =
         if (not (String.equal pid "")) && not (Hashtbl.mem seen_providers pid)
         then (
           Hashtbl.replace seen_providers pid ();
           provider_order := pid :: !provider_order)
       in
       List.iter
         (fun (full_key, _) ->
            let table, _ = split_table_key full_key in
            let segs = split_dotted_key_segments table |> List.map strip_toml_quotes in
            match segs with
            | "providers" :: pid :: _ -> add_provider pid
            | _ -> ())
         doc;
       let push_optional_descriptor ~category ~table ~key ~kind ~description () =
         let full_key = table ^ "." ^ key in
         if not (Hashtbl.mem known_keys full_key)
         then (
           Hashtbl.replace known_keys full_key ();
           let descriptor =
             make_runtime_field ~table ~key ~full_key ~kind ~current_value:Val_null
               ~default_value:Val_null ~provenance:Prov_default ~reload_scope:Hot_reload
               ~secret:false ~writable:true ~description ()
           in
           push category { descriptor with value_state = Optional_unset })
       in
       (* Keep an absent order editable. Do not offer it in place of an
          explicit list of servers, even when none of their keys is set. *)
       let decision_order ~table ~key =
         push_optional_descriptor ~category:(category_of_runtime_namespace System_one)
           ~table ~key ~kind:Config_field_kind.Line
           ~description:"Select an existing runtime order for these decisions" ()
       in
       if not (Hashtbl.mem written_values "system_one.destinations")
       then decision_order ~table:"system_one" ~key:"order";
       List.iter (fun job ->
         decision_order ~table:"system_one.routes" ~key:(Runtime_schema.system_one_job_key job))
         Runtime_schema.all_of_system_one_job;
       List.iter
         (fun pid ->
            let table = "providers." ^ Toml_line_editor.render_key pid in
            push_optional_descriptor ~category:Cat_runtime_providers ~table ~key:Runtime_schema.store_key
              ~kind:Config_field_kind.Boolean
              ~description:"Enable server-side response storage (OpenAI Responses API)" ();
            push_optional_descriptor ~category:Cat_runtime_providers ~table
              ~key:Runtime_schema.explicit_context_cache_ttl_s_key ~kind:ttl_kind
              ~description:"Provider-level explicit context cache TTL in seconds" ())
         (List.rev !provider_order);
       let categories =
         List.map
           (fun category ->
              let fields =
                match Hashtbl.find_opt by_cat category with
                | Some lst -> List.rev lst
                | None -> []
              in
              { category
              ; id = config_category_to_string category
              ; title = config_category_title category
              ; fields
              })
           all_config_categories
       in
       Ok
         { target = "runtime"
         ; keeper = None
         ; has_keeper_field = false
         ; file_exists
         ; file_sha256
         ; categories
         })
;;

(* A build that cannot supply its own config/runtime.toml is broken: the
   registry's shipped defaults read the same file and raise then too. *)
let runtime_schema ~base_path =
  match shipped_runtime_values () with
  | Error detail ->
    Error (Store_unavailable ("this build's config/runtime.toml cannot be read: " ^ detail))
  | Ok shipped_values -> runtime_schema_with_shipped ~base_path ~shipped_values
;;

(* Workspace catalogs can be empty or unavailable. Keep the declaration
   editable then, without inventing a choice or changing the stored value. *)
let choices_or_line names =
  match Config_field_kind.enum_of_choices names with
  | Some kind -> kind
  | None -> Config_field_kind.Line
;;

let keeper_group_kind ~base_path =
  (* Membership would miss groups that have no Keepers and could include
     references to groups that no longer exist. *)
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let scan = Keeper_group_config.scan_dir ~config_root in
  List.filter_map
    (function
      | id, Ok _ -> Some (Patchbay_first_class.slug_to_string id)
      | _, Error _ -> None)
    scan.groups
  |> choices_or_line
;;

(* What runtime.toml says to the settings of a Keeper: nothing without the file,
   and the reason when nobody can read it. The text of the TOML parser stays out
   of the reason: it can quote a line that holds a key. *)
let read_keeper_runtime_config ~base_path =
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  if not (Sys.file_exists runtime_path)
  then Ok None
  else (
    match Fs_compat.load_file runtime_path with
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception Sys_error detail -> Error detail
    | raw ->
      (match Runtime_toml.read_text raw with
       | Ok (config : Runtime_schema.config) -> Ok (Some config)
       | Error (Runtime_toml.Not_toml (_ : Runtime_toml.parse_error)) ->
         Error "it is not TOML"
       | Error (Runtime_toml.Refused errors) ->
         errors
         |> List.map (fun ({ path; message } : Runtime_toml.parse_error) ->
           path ^ ": " ^ message)
         |> String.concat "; "
         |> Result.error))
;;

let keeper_schema_fields ~doc ~is_create ~keeper_name_opt ~runtime ~group_kind ~sandbox_image_kind =
  (* A file that cannot be read is not a Keeper without an order, so the order
     says why nobody knows it. The SSH connection is in the Keeper's own file and
     stays open: only its choices are missing. *)
  let assigned_runtime_opt, orders, order_problem, endpoint_kind =
    match runtime with
    | Ok None -> None, [], None, Config_field_kind.Line
    | Ok (Some (cfg : Runtime_schema.config)) ->
      let assigned =
        Option.bind keeper_name_opt (fun name -> List.assoc_opt name cfg.keeper_assignments)
      in
      let names = List.map (fun (ep : Exec_ssh_endpoint.t) -> ep.name) cfg.exec_ssh_endpoints in
      assigned, Runtime_schema.order_names cfg.orders, None, choices_or_line names
    | Error reason ->
      ( None
      , []
      , Some ("runtime.toml cannot be read, so the order is not known: " ^ reason)
      , Config_field_kind.Line )
  in
  let creation_pool =
    match is_create, runtime with
    | true, Ok (Some cfg) ->
      (* Runtime decoding already rejects multiple defaults. *)
      (match Exec_ssh_endpoint.creation_default cfg.Runtime_schema.exec_ssh_endpoints with
       | Ok selected -> selected
       | Error _ -> None)
    | false, _ | true, (Ok None | Error _) -> None
  in
  let lookup full_key = List.assoc_opt full_key doc in
  let prov_of full_key =
    if is_create
    then Prov_default
    else if Option.is_some (lookup full_key)
    then Prov_keeper
    else Prov_default
  in
  let field ~cat ~kind ?(workspace_pools = []) ?(writable = true) ?(default_value = Val_null) ~description toml_key =
    let table, key = Keeper_toml_key.table_and_key toml_key in
    let full_key = Keeper_toml_key.full_name toml_key in
    let written = lookup full_key in
    Some
      ( cat
      , { table
        ; key
        ; full_key
        ; env = None
        ; kind
        ; current_value =
            (match written with
             | Some value -> toml_value_to_field_value ~secret:false value
             | None when toml_key = Keeper_toml_key.Microvm_backend ->
               (* A host default is available to the network picker even
                  when this Keeper has not declared a guest runtime. *)
               Val_null
             | None -> default_value)
        ; default_value
        ; provenance = prov_of full_key
        ; value_state = (if Option.is_some written then Written_unshipped else Inherited)
        ; shipped_value = None
        ; workspace_pools
        ; reload_scope = Keeper_toml_key.reload_scope toml_key
        ; secret = false
        ; writable
        ; description
        ; problem = None
        ; meta = None
        } )
  in
  let runtime_assignment_field =
    let written = (not is_create) && Option.is_some assigned_runtime_opt in
    let prov = if written then Prov_project else Prov_default in
    let kind =
      match Config_field_kind.runtime_target_of_choices orders with
      | Some k -> k
      | None -> Config_field_kind.Line
    in
    ( Cat_runtime_providers
    , { table = "runtime.assignments"
      ; key = "runtime"
      ; full_key = "runtime.assignments.runtime"
      ; env = None
      ; kind
      ; current_value =
          (match assigned_runtime_opt with
           | Some s -> Val_string s
           | None -> Val_null)
      ; default_value = Val_null
      ; provenance = prov
      ; value_state = (if written then Written_unshipped else Inherited)
      ; shipped_value = None
      ; workspace_pools = []
      ; reload_scope = Next_turn
      ; secret = false
      ; writable = Option.is_none order_problem
      ; description =
          "The order this Keeper's turns follow, stored in runtime.toml [runtime.assignments]"
      ; problem = order_problem
      ; meta = None
      } )
  in
  let row (key : Keeper_toml_key.t) =
    let enum choices =
      Config_field_kind.enum_of_choices_or_invalid (Keeper_toml_key.full_name key) choices
    in
    let whole_number ?min_inclusive unit =
      Config_field_kind.Integer { min_inclusive; max_inclusive = None; unit = Some unit }
    in
    match key with
    | Name ->
      field key ~cat:Cat_keepers_autonomy ~kind:Config_field_kind.Line ~writable:is_create
        ~description:"Canonical Keeper identifier matching filename <name>.toml"
    | Group ->
      field key ~cat:Cat_keepers_autonomy ~kind:group_kind
        ~description:
          "The Keeper's group ID. Clear it to leave the group."
    | Activation_mode ->
      field key ~cat:Cat_keepers_autonomy
        ~kind:(enum (List.map Keeper_activation_mode.to_string Keeper_activation_mode.all))
        ~default_value:
          (Val_string (Keeper_activation_mode.to_string Keeper_activation_mode.default))
        ~description:"Owner activation and initiative policy"
    | Instructions ->
      field key ~cat:Cat_keepers_autonomy ~kind:Config_field_kind.Text
        ~default_value:(Val_string "")
        ~description:"Per-Keeper system instructions appended to the shared Keeper prompt"
    | Mention_targets ->
      field key ~cat:Cat_keepers_autonomy ~kind:Config_field_kind.String_list
        ~default_value:(Val_string_list [])
        ~description:"Aliases and @mention targets this Keeper responds to"
    | Board_interests ->
      field key ~cat:Cat_keepers_autonomy ~kind:Config_field_kind.String_list
        ~default_value:(Val_string_list [])
        ~description:"Board topics/hearths this Keeper subscribes to"
    | Max_context_override ->
      field key ~cat:Cat_runtime_providers
        ~kind:(whole_number Shared_types.Number_unit.Tokens)
        ~description:"Optional context window token override for this Keeper"
    | Sandbox_profile ->
      field key ~cat:Cat_sandbox_infra ~kind:(enum Sandbox_profile.valid_sandbox_profile_strings)
        ~default_value:
          (match creation_pool with
           | Some _ -> Val_string (Sandbox_profile.sandbox_profile_to_string Sandbox_profile.Remote_ssh)
           | None when is_create -> Val_null
           | None -> Val_string (Sandbox_profile.sandbox_profile_to_string Sandbox_profile.Docker))
        ~description:"Execution isolation backend (docker | microvm | remote_ssh)"
    | Network_mode ->
      field key ~cat:Cat_sandbox_infra ~kind:(enum Sandbox_profile.valid_network_mode_strings)
        ~default_value:
          (Val_string (Sandbox_profile.network_mode_to_string Sandbox_profile.Network_none))
        ~description:"Internet access of commands in the sandbox: none blocks it, inherit sets no limit, policy opens the allowed hosts only"
    | Sandbox_image ->
      field key ~cat:Cat_sandbox_infra ~kind:sandbox_image_kind
        ~description:"Container or microVM image reference"
    | Docker_memory ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.Line
        ~description:"Docker memory limit in m or g, at least 6m. Unset uses the workspace limit."
    | Docker_pids_limit ->
      field key ~cat:Cat_sandbox_infra
        ~kind:(whole_number ~min_inclusive:Env_config_sandbox.Hardening.min_pids_limit
                 Shared_types.Number_unit.Count)
        ~description:"Docker PID limit. Unset uses the workspace limit."
    | Docker_nofile_limit ->
      field key ~cat:Cat_sandbox_infra
        ~kind:(whole_number ~min_inclusive:Env_config_sandbox.Hardening.min_nofile_limit
                 Shared_types.Number_unit.Count)
        ~description:"Docker open file limit per process. Unset uses the workspace limit."
    | Docker_tmpfs_size ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.Line
        ~description:"Docker /tmp size in m or g. Unset uses the workspace limit."
    | Microvm_backend ->
      let default_value =
        match Keeper_microvm_backend.default_for_host () with
        | None -> Val_null
        | Some backend -> Val_string (Keeper_microvm_backend.to_string backend)
      in
      field key ~cat:Cat_sandbox_infra ~kind:(enum Keeper_microvm_backend.valid_strings) ~default_value
        ~description:"Choose a microVM runtime. Firecracker requires a Linux server with KVM."
    | Microvm_memory ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.Line
        ~description:
          "MicroVM guest memory: a whole number followed by m or g. Unset uses the workspace default"
    | Microvm_cpus ->
      field key ~cat:Cat_sandbox_infra
        ~kind:(whole_number ~min_inclusive:1 Shared_types.Number_unit.Count)
        ~description:"MicroVM guest CPU count. Unset uses the workspace default"
    | Remote_endpoint ->
      let workspace_pools =
        match runtime with
        | Ok (Some cfg) ->
          List.filter_map (fun (ep : Exec_ssh_endpoint.t) ->
            match ep.channel with
            | Shell -> None
            | Firecracker_pool _ -> Some ep.name) cfg.exec_ssh_endpoints
        | Ok None | Error _ -> []
      in
      field key ~cat:Cat_sandbox_infra ~kind:endpoint_kind ~workspace_pools
        ~default_value:(match creation_pool with Some endpoint -> Val_string endpoint.name | None -> Val_null)
        ~description:"Named SSH endpoint from runtime.toml [exec.ssh.endpoints.<name>]"
    | Observation_run ->
      field key ~cat:Cat_sandbox_infra ~kind:(enum Sandbox_profile.valid_observation_run_strings)
        ~description:
          "Sandbox mode for command observation before judging (observe | guest_local). Not for the docker profile"
    | Always_allow ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.Boolean
        ~default_value:(Val_bool false)
        ~description:"Run this Keeper's tool calls without the approval queue"
    | Tools_native ->
      field key ~cat:Cat_sandbox_infra ~kind:(enum Runtime_native_tools.valid_posture_strings)
        ~description:"Built-in official CLI native-tool posture (none | read | full)"
    | Tools_masc_enabled ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.Boolean
        ~default_value:(Val_bool true) ~description:"Expose MASC workspace tools to this Keeper"
    | Tools_allow ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.String_list
        ~default_value:(Val_string_list [])
        ~description:
          "Model-visible built-in tool names allowed for this Keeper. Without this setting \
           all built-in tools are included. An empty list includes none."
    | Tools_deny ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.String_list
        ~default_value:(Val_string_list [])
        ~description:"Model-visible built-in tool names denied for this Keeper"
    | Tools_attached_allow ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.String_list
        ~default_value:(Val_string_list [])
        ~description:
          "Attached service tools this Keeper may use. Without this setting all available \
           service tools are included. An empty list includes none."
    | Tools_attached_loading ->
      field key ~cat:Cat_sandbox_infra
        ~kind:(enum Keeper_types_profile.valid_attached_tool_loading_strings)
        ~default_value:
          (Val_string
             (Keeper_types_profile.attached_tool_loading_to_string
                Keeper_types_profile.Attached_deferred))
        ~description:"How attached-service tool schemas load on a turn (deferred | eager)"
    | Tools_mac_apps ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.Boolean
        ~default_value:(Val_bool false)
        ~description:"See and use the apps of the Mac that masc runs on"
    | Skills_names ->
      field key ~cat:Cat_keepers_autonomy ~kind:Config_field_kind.String_list
        ~default_value:(Val_string_list [])
        ~description:
          "Names of the Skills listed for this Keeper. Without this setting every Skill is \
           listed. If at least one Skill is listed, an unlisted Skill can be opened by exact \
           name. If none is listed, the skill lookup tool is unavailable."
    | Voice_always_allow ->
      field key ~cat:Cat_economy_connectors ~kind:Config_field_kind.Boolean
        ~default_value:(Val_bool false)
        ~description:"Allow voice bridge calls without per-turn confirmation"
    | Telemetry_feedback_enabled ->
      field key ~cat:Cat_observability_ops ~kind:Config_field_kind.Boolean
        ~default_value:(Val_bool false)
        ~description:"Include recent tool/turn telemetry summary in Keeper context"
    | Telemetry_feedback_window_hours ->
      field key ~cat:Cat_observability_ops 
        ~kind:
          (Config_field_kind.Integer
             { min_inclusive = Some 1
             ; max_inclusive = Some Keeper_types_profile.max_telemetry_feedback_window_hours
             ; unit = Some Shared_types.Number_unit.Count
             })
        ~description:
          (Printf.sprintf "Hours of telemetry the summary covers. Unset covers %d"
             Keeper_types_profile.default_telemetry_feedback_window_hours)
    | Meter ->
      field key ~cat:Cat_observability_ops ~kind:Config_field_kind.Boolean
        ~default_value:(Val_bool false)
        ~description:"Show the Keeper its own round, token and cost meter on every request of a turn"
    | Owned_by_person ->
      (* The server writes it into a person's definition, which this editor
         does not open ([open_target]). *)
      None
  in
  runtime_assignment_field :: List.filter_map row Keeper_toml_key.all
;;

let keeper_schema ~base_path ~is_create ~keeper_name_opt =
  let path_opt =
    Option.map (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path) keeper_name_opt
  in
  let loaded_res =
    match path_opt with
    | None -> Ok (false, "", [])
    | Some path ->
      if not (Sys.file_exists path)
      then
        Error
          (Not_found
             (Printf.sprintf
                "keeper config %S not found"
                (Option.value ~default:"" keeper_name_opt)))
      else (
        match Fs_compat.load_file path with
        | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
        | exception Sys_error msg ->
          Error (Store_unavailable ("keeper config read failed: " ^ msg))
        | raw ->
          (match
             if String.equal (String.trim raw) ""
             then Ok []
             else Keeper_toml_loader.parse_toml raw
           with
           | Error detail ->
             Error
               (Validation_failed
                  (Printf.sprintf
                     "keeper config %s parse failed: %s"
                     (Filename.basename path)
                     detail))
           | Ok doc -> Ok (true, raw, doc)))
  in
  match loaded_res with
  | Error _ as err -> err
  | Ok (file_exists, raw_text, doc) ->
    let file_sha256 = Agent_core_sha256.hex raw_text in
    let by_cat : (config_category, field_spec list) Hashtbl.t = Hashtbl.create 8 in
    List.iter (fun c -> Hashtbl.replace by_cat c []) all_config_categories;
    let runtime = read_keeper_runtime_config ~base_path in
    (* A new Keeper picks its image from the names this binary ships, the
       names boot resolves against the host's builds. An existing Keeper keeps
       a free line: its file may name an image this binary no longer ships,
       and the Config tab has to show that name as it is. An unreadable
       shipped catalog leaves the line too, like an empty runtime list; boot
       names the catalog fault when the Keeper starts. *)
    let sandbox_image_kind =
      if not is_create
      then Config_field_kind.Line
      else
        match Keeper_sandbox_image_resolver.shipped_layouts () with
        | Error _ -> Config_field_kind.Line
        | Ok layouts -> choices_or_line (List.map fst layouts)
    in
    List.iter
      (fun (cat, spec) ->
         let prev =
           match Hashtbl.find_opt by_cat cat with
           | Some lst -> lst
           | None -> []
         in
         Hashtbl.replace by_cat cat (spec :: prev))
      (keeper_schema_fields ~doc ~is_create ~keeper_name_opt ~runtime
         ~group_kind:(keeper_group_kind ~base_path) ~sandbox_image_kind);
    let categories =
      List.map
        (fun category ->
           let fields =
             match Hashtbl.find_opt by_cat category with
             | Some lst -> List.rev lst
             | None -> []
           in
           { category
           ; id = config_category_to_string category
           ; title = config_category_title category
           ; fields
           })
        all_config_categories
    in
    let target =
      match keeper_name_opt with
      | None -> "keeper_create"
      | Some name -> "keeper:" ^ name
    in
    Ok
      { target
      ; keeper = keeper_name_opt
      ; has_keeper_field = true
      ; file_exists
      ; file_sha256
      ; categories
      }
;;

let group_file_has_header text =
  String.split_on_char '\n' text |> List.exists (Toml_line_editor.is_table ~path:"group")
;;

let read_group ~base_path ~id =
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let not_found () = Error (Not_found (Printf.sprintf "group config %s not found" id)) in
  match Patchbay_first_class.validate_slug id with
  | Error _ -> not_found ()
  | Ok gid ->
    (match Keeper_group_config.read_one ~config_root ~id:gid with
     | Ok None -> not_found ()
     | Error err ->
       Error
         (Store_unavailable
            (Printf.sprintf
               "group config %s read failed: %s"
               id
               (Keeper_group_config.read_error_to_string err)))
     | Ok (Some raw) ->
       (match Keeper_group_config.parse_toml ~id:gid raw with
        | Error err ->
          Error
            (Validation_failed
               (Printf.sprintf
                  "group config %s parse failed: %s"
                  id
                  (Keeper_group_config.read_error_to_string err)))
        | Ok group -> Ok (group, raw)))
;;

let group_schema ~base_path ~id =
  match read_group ~base_path ~id with
  | Error error -> Error error
  | Ok (group, raw) ->
    let parsed_doc =
      match Keeper_toml_loader.parse_toml raw with
      | Error _ -> []
      | Ok doc -> doc
    in
    let present full_key = Option.is_some (List.assoc_opt full_key parsed_doc) in
    let writable = group_file_has_header raw in
    let field ?(table = "group") ~key ~kind ~description ~current_value () : field_spec =
      let full_key = table ^ "." ^ key in
      { table
      ; key
      ; full_key
      ; env = None
      ; kind
      ; current_value
      ; default_value = Val_null
      ; provenance = if present full_key then Prov_project else Prov_default
      ; value_state = (if present full_key then Written_unshipped else Inherited)
      ; shipped_value = None
      ; workspace_pools = []
      ; reload_scope = Next_turn
      ; secret = false
      ; writable
      ; description
      ; problem = None
      ; meta = None
      }
    in
    let fields =
      [ field ~key:"name" ~kind:Config_field_kind.Line
          ~description:"Group name, shown wherever the group is listed"
          ~current_value:(Val_string group.Keeper_group_config.name) ()
      ; field ~key:"description" ~kind:Config_field_kind.Text
          ~description:"What the group is for, in one line"
          ~current_value:(Val_string group.Keeper_group_config.description) ()
      ; field ~key:"instructions" ~kind:Config_field_kind.Text
          ~description:
            "Instructions shared by every Keeper of the group. They follow each Keeper's own instructions in the system prompt"
          ~current_value:(Val_string group.Keeper_group_config.instructions) ()
      ; field ~key:"goals" ~kind:Config_field_kind.String_list
          ~description:"Goal IDs the group works on"
          ~current_value:(Val_string_list group.Keeper_group_config.goals) ()
      ; field ~table:"requires" ~key:"identity" ~kind:Config_field_kind.String_list
          ~description:
            "Identity services a member should be connected to (config/identity/<id>.toml ids). The group shows members that are not; nothing refuses them"
          ~current_value:
            (Val_string_list group.Keeper_group_config.required_identities) ()
      ]
    in
    Ok
      { target = "group:" ^ id
      ; keeper = None
      ; has_keeper_field = false
      ; file_exists = true
      ; file_sha256 = Agent_core_sha256.hex raw
      ; categories =
          [ { category = Cat_keepers_autonomy
            ; id = config_category_to_string Cat_keepers_autonomy
            ; title = config_category_title Cat_keepers_autonomy
            ; fields
            }
          ]
      }
;;

let open_target = function
  | Target_runtime | Target_group _ | Target_keeper_create -> Ok ()
  | Target_keeper keeper ->
    Keeper_access.operator_edits_definition ~keeper
    |> Result.map_error (fun refusal ->
      let detail = Keeper_access.definition_refusal_to_string ~keeper refusal in
      match refusal with
      | Keeper_access.Persons_keeper -> Refused detail
      | Keeper_access.Authorization_unread -> Store_unavailable detail)
;;

let read ~base_path ~target () =
  Result.bind (open_target target)
  @@ fun () ->
  match target with
  | Target_runtime -> runtime_schema ~base_path
  | Target_group id -> group_schema ~base_path ~id
  | Target_keeper name ->
    keeper_schema ~base_path ~is_create:false ~keeper_name_opt:(Some name)
  | Target_keeper_create ->
    keeper_schema ~base_path ~is_create:true ~keeper_name_opt:None
;;

let field_value_to_json = function
  | Val_null -> `Null
  | Val_bool b -> `Bool b
  | Val_int i -> `Int i
  | Val_float f -> `Float f
  | Val_string s -> `String s
  | Val_string_list xs -> `List (List.map (fun s -> `String s) xs)
  | Val_structured j -> j
  | Val_secret { configured; masked; source } ->
    `Assoc
      [ "kind", `String "secret_state"
      ; "configured", `Bool configured
      ; "masked", `String masked
      ; "source", `String source
      ]
;;

let entity_to_json = function
  | Provider id -> `Assoc [ "kind", `String "provider"; "id", `String id ]
  | Exact_lane id -> `Assoc [ "kind", `String "exact_lane"; "id", `String id ]
  | Addon_lane id -> `Assoc [ "kind", `String "addon_lane"; "id", `String id ]
  | Ssh_pool id -> `Assoc [ "kind", `String "ssh_pool"; "id", `String id ]
  | Section id -> `Assoc [ "kind", `String "section"; "id", `String id ]
;;

let field_spec_to_json (f : field_spec) =
  (* Both Keeper editors offer the same policy routes as the host catalog.
     This uses the supported transports without starting a runtime. *)
  let network_members =
    if String.equal f.full_key (Keeper_toml_key.full_name Keeper_toml_key.Network_mode)
    then
      let module Backend = Keeper_microvm_backend in
      let supported =
        Backend.all |> List.filter_map (fun backend ->
          Option.map (fun _ -> `String (Backend.to_string backend))
            (Backend.policy_transport backend))
      in
      [ "policy_backends", `List supported ]
    else []
  in
  let env_members =
    match f.env with
    | Some { name; precedence } ->
      [ "env", `String name; "env_precedence", `String (env_precedence_to_string precedence) ]
    | None -> []
  in
  let entity_members =
    match f.meta with
    | None -> []
    | Some { label; entity; entity_title; sub_group } ->
      [ "label", `String label
      ; "entity", entity_to_json entity
      ; "entity_title", `String entity_title
      ; "sub_group", Json_encode.string_opt sub_group
      ]
  in
  `Assoc
    ([ "table", `String f.table
     ; "key", `String f.key
     ; "full_key", `String f.full_key
     ]
     @ env_members
     @ [ "current_value", field_value_to_json f.current_value
       ; "default_value", field_value_to_json f.default_value
       ; "provenance", `String (Shared_types.Config_provenance.to_string f.provenance)
       ; "value_state", `String (Shared_types.Config_value_state.to_string f.value_state)
       ; ( "shipped_value"
         , match f.shipped_value with
           | Some value -> field_value_to_json value
           | None -> `Null )
       ; "reload_scope", `String (reload_scope_to_string f.reload_scope)
       ; "secret", `Bool f.secret
       ; "writable", `Bool f.writable
       ; "description", `String f.description
       ; "problem", Json_encode.string_opt f.problem
       ]
     @ Config_field_kind.wire_members f.kind
     @ (match f.workspace_pools with
        | [] -> []
        | names -> [ "workspace_pools", `List (List.map (fun name -> `String name) names) ])
     @ network_members
     @ entity_members)
;;

let schema_data_to_json (data : schema_data) =
  let keeper_members =
    if not data.has_keeper_field
    then []
    else [ "keeper", Json_encode.string_opt data.keeper ]
  in
  let categories_json =
    List.map
      (fun (cat : category_spec) ->
         `Assoc
           [ "id", `String cat.id
           ; "title", `String cat.title
           ; "field_count", `Int (List.length cat.fields)
           ; "fields", `List (List.map field_spec_to_json cat.fields)
           ])
      data.categories
  in
  `Assoc
    (([ "target", `String data.target ] @ keeper_members)
     @ [ "file_exists", `Bool data.file_exists
       ; "file_sha256", `String data.file_sha256
       ; "categories", `List categories_json
       ])
;;
