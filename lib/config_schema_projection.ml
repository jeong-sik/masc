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

type provenance =
  | Prov_default
  | Prov_global
  | Prov_project
  | Prov_keeper
  | Prov_env_override

let provenance_to_string = function
  | Prov_default -> "default"
  | Prov_global -> "global"
  | Prov_project -> "project"
  | Prov_keeper -> "keeper"
  | Prov_env_override -> "env_override"
;;

type reload_scope = Shared_types.Config_reload_scope.t =
  | Hot_reload
  | Next_turn
  | Restart_required

let reload_scope_to_string = Shared_types.Config_reload_scope.to_string

type value_state =
  | Optional_unset
  | Inherited
  | Written_as_shipped
  | Written_unlike_shipped
  | Written_unshipped
[@@deriving enumerate]

let value_state_to_string = function
  | Optional_unset -> "optional_unset"
  | Inherited -> "inherited"
  | Written_as_shipped -> "written_as_shipped"
  | Written_unlike_shipped -> "written_unlike_shipped"
  | Written_unshipped -> "written_unshipped"
;;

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

let normalize_key_separators (s : string) : string =
  String.map (function '-' -> '_' | c -> c) s
;;

let is_secret_key raw_key =
  let segments = split_dotted_key_segments raw_key in
  let leaf =
    match List.rev segments with
    | last :: _ -> strip_toml_quotes last
    | [] -> strip_toml_quotes raw_key
  in
  Secret_patterns.is_sensitive_config_key leaf
;;

let redact_value_secrets (text : string) : string =
  text |> Secret_patterns.redact_text |> Secret_patterns.redact_url_query_secrets
;;

let parse_target ~target ~keeper =
  let trim_opt = function
    | None -> None
    | Some s ->
      let t = String.trim s in
      if String.equal t "" then None else Some t
  in
  match trim_opt target, trim_opt keeper with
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
    else Error ("keeper", Printf.sprintf "invalid keeper name %S" k)
  | Some "keeper", None -> Error ("keeper", "keeper parameter is required when target=keeper")
  | Some raw, None when String.starts_with ~prefix:"keeper:" raw ->
    let name = String.sub raw 7 (String.length raw - 7) |> String.trim in
    if Keeper_config.validate_name name
    then Ok (Target_keeper name)
    else Error ("target", Printf.sprintf "invalid keeper name %S" name)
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

(* What a runtime field belongs to, read from its TOML table. A binding is
    the [[<provider>.<model>]] table that makes a provider serve a model. A
    section is any other table, named by its id. *)
type entity =
  | Provider of string
  | Model of string
  | Binding of
      { provider : string
      ; model : string
      ; model_table : string option
        (** The [[models.<table>]] the runtime builds [model] from: itself,
            or the table whose [efforts] expand into it ([base] for
            [base-low]). [None] when the file's runtime config does not
            parse or names no such model. *)
      }
  | Lane of string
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
  ; current_value : field_value
  ; default_value : field_value
  ; provenance : provenance
  ; value_state : value_state
  ; shipped_value : field_value option
  ; reload_scope : reload_scope
  ; secret : bool
  ; writable : bool
  ; description : string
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

(* A registry display read as its row's kind. Canonical unset markers
   declared by [Keeper_runtime_setting_registry] map to [Val_null]; text a
   boolean or numeric row cannot read is an [Error] carrying it. *)
let typed_display (row : Registry.setting) (raw : string) : (field_value, string) result =
  let eff = redact_value_secrets raw in
  let trimmed = String.trim eff in
  if Registry.is_unset_display trimmed
  then Ok Val_null
  else (
    match row.value_kind with
    | Registry.Boolean ->
      (match String.lowercase_ascii trimmed with
       | "true" -> Ok (Val_bool true)
       | "false" -> Ok (Val_bool false)
       | _ -> Error eff)
    | Registry.Integer _ ->
      (match int_of_string_opt trimmed with
       | Some i -> Ok (Val_int i)
       | None -> Error eff)
    | Registry.Float _ ->
      (match float_of_string_opt trimmed with
       | Some f when Float.is_finite f -> Ok (Val_float f)
       | Some _ | None -> Error eff)
    | Registry.String -> Ok (Val_string eff))
;;

let effective_value_to_field_value (row : Registry.setting) (raw_eff : string) : field_value =
  match typed_display row raw_eff with
  | Ok value -> value
  | Error (_ : string) -> Val_null
;;

let registry_default_value (row : Registry.setting) : (field_value, string) result =
  typed_display row (Registry.default_display row)
;;

(* Exhaustive mapping over every declared top-level table in [runtime.toml].
   Provider binding tables ([<provider_id>.<model_id>]) are not namespace
   entries and fall through to [Cat_runtime_providers]. *)
let category_of_runtime_namespace : Runtime_toml_namespace.t -> config_category = function
  | Runtime_toml_namespace.Runtime
  | Runtime_toml_namespace.Fusion -> Cat_routing_failover
  | Runtime_toml_namespace.Providers
  | Runtime_toml_namespace.Models
  | Runtime_toml_namespace.Media_readers
  | Runtime_toml_namespace.Model_sets
  | Runtime_toml_namespace.Official_clients -> Cat_runtime_providers
  | Runtime_toml_namespace.Exec
  | Runtime_toml_namespace.Egress
  | Runtime_toml_namespace.Lsp
  | Runtime_toml_namespace.Machines
  | Runtime_toml_namespace.Transport
  | Runtime_toml_namespace.Sandbox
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
  | Runtime_toml_namespace.Typesafeai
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

let category_of_runtime_key (full_key : string) : config_category =
  match split_dotted_key_segments full_key with
  | first :: _ ->
    (match Runtime_toml_namespace.of_key (strip_toml_quotes first) with
     | Some ns -> category_of_runtime_namespace ns
     | None -> Cat_runtime_providers)
  | [] -> Cat_runtime_providers
;;

let is_restart_only_section_segment seg_norm =
  match seg_norm with
  | "server" | "http" | "listener" | "listeners" | "storage"
  | "pool" | "pools" | "domain_pool" | "executor_pool" | "worker_pool"
  | "tls" | "ssl" | "socket" | "sockets" | "bind" -> true
  | _ -> false
;;

let is_restart_only_runtime_key ~segs_norm ~leaf_norm =
  let any_seg_is_restart = List.exists is_restart_only_section_segment segs_norm in
  let leaf_is_restart =
    match leaf_norm with
    | "bind" | "bind_host" | "bind_addr" | "bind_address"
    | "listen" | "listen_addr" | "listen_address" | "listen_host" | "listen_port"
    | "port" | "http_port"
    | "storage_root" | "storage_dir" | "storage_path" | "storage_backend"
    | "data_root" | "data_dir" | "base_path" | "masc_root"
    | "socket" | "socket_path" | "unix_socket"
    | "pool_size" | "domain_pool_size" | "executor_pool_size"
    | "worker_pool_size" | "max_domains" -> true
    | _ ->
      String.ends_with ~suffix:"_port" leaf_norm
      || String.ends_with ~suffix:"_bind" leaf_norm
      || String.ends_with ~suffix:"_socket" leaf_norm
      || String.ends_with ~suffix:"_socket_path" leaf_norm
      || String.ends_with ~suffix:"_pool_size" leaf_norm
      || String.starts_with ~prefix:"tls_" leaf_norm
      || String.starts_with ~prefix:"ssl_" leaf_norm
  in
  any_seg_is_restart || leaf_is_restart
;;

let known_provider_mem (ids : (string, unit) Hashtbl.t) (top_lc : string) : bool =
  Hashtbl.mem ids top_lc
  || Hashtbl.fold
       (fun k () acc -> acc || String.equal (String.lowercase_ascii k) top_lc)
       ids
       false
;;

let classify_runtime_key_reload_scope ?known_provider_ids (full_key : string) : reload_scope =
  let segs = split_dotted_key_segments full_key |> List.map strip_toml_quotes in
  let segs_norm =
    List.map (fun s -> normalize_key_separators (String.lowercase_ascii (String.trim s))) segs
  in
  let leaf_norm =
    match List.rev segs_norm with
    | leaf :: _ -> leaf
    | [] -> ""
  in
  match segs_norm with
  (* Read at each use. A Fusion preset carries the operator's own name, so a
     preset called [server] is not one of the restart-only names below. *)
  | ("keeper_readers" | "fusion") :: _ -> Hot_reload
  | _ when is_restart_only_runtime_key ~segs_norm ~leaf_norm -> Restart_required
  | _ ->
    let top_raw =
      match segs with
      | top :: _ -> top
      | [] -> ""
    in
    let top_lc = String.lowercase_ascii (String.trim top_raw) in
    let is_known_provider_binding =
      match known_provider_ids with
      | Some ids -> known_provider_mem ids top_lc
      | None -> false
    in
    let is_hot_reload_section =
      match segs_norm with
      | ("providers" | "models" | "runtime" | "media_readers"
        | "browser" | "machines" | "typesafeai") :: _ -> true
      | "lsp" :: "servers" :: _ -> true
      (* The TUI applies its own settings as they are saved. The screen it
         opens on is read once, when it starts. *)
      | "tui" :: leaf -> leaf <> [ "opening" ]
      | _ ->
        (match segs with
         | [ "slack"; ("enabled" | "trigger_policy") ] -> true
         | [ "discord"; ("enabled" | "trigger_policy") ] -> true
         | [ "telegram"; "enabled" ] -> true
         | [ "imessage"
           ; ( "enabled" | "reply_mode" | "poll_interval_sec"
             | "chat_db_path" | "self_chat_guid" | "cursor_path" )
           ] -> true
         | _ -> is_known_provider_binding)
    in
    if is_hot_reload_section then Hot_reload else Restart_required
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
  | "healthcheck", "path" -> "Healthcheck Path"
  | "healthcheck", "url" -> "Healthcheck URL"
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
  | _, ("cache-retention" | "cache_retention") -> "Cache Retention"
  | _, ("explicit-context-cache-ttl-s" | "explicit_context_cache_ttl_s") ->
    "Explicit Cache TTL (s)"
  | _, "store" -> "Server Response Store"
  | _, "efforts" -> "Effort Variants"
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
  | _, ("api-name" | "api_name" | "model") -> "API Model ID"
  | _, ("max-context" | "max_context" | "context-window" | "context_window") ->
    "Max Context"
  | _, ("max-output-tokens" | "max_output_tokens") -> "Max Output Tokens"
  | _, "temperature" -> "Temperature"
  | _, ("reasoning-effort" | "reasoning_effort") -> "Reasoning Effort"
  | "runtime", "default" -> "Default Runtime"
  | "runtime.media", "vision_reader" -> "Vision Reader Override"
  | "runtime.media", "image_generator" -> "Image Generator Override"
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

let collect_provider_catalog (doc : (string * Keeper_toml_loader.toml_value) list) =
  let ids : (string, unit) Hashtbl.t = Hashtbl.create 32 in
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
           Hashtbl.replace ids pid_lc ();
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
  ids, names
;;

let collect_provider_ids_union (texts : string list) : (string, unit) Hashtbl.t =
  let union : (string, unit) Hashtbl.t = Hashtbl.create 32 in
  List.iter
    (fun text ->
       if not (String.equal (String.trim text) "")
       then (
         match Keeper_toml_loader.parse_toml text with
         | Ok doc ->
           let ids, _ = collect_provider_catalog doc in
           Hashtbl.iter
             (fun pid () -> Hashtbl.replace union (String.lowercase_ascii pid) ())
             ids
         | Error _ -> ()))
    texts;
  union
;;

(* Each binding table ([[<provider>.<key>]]) the runtime reads from the
   file, mapped to the [[models.X]] table of the models its bindings serve.
   [efforts] in a binding table expand its key ([foo] into [foo-low]), and
   those models may come from another table than the key names, so the map
   follows the bindings the runtime built. A table whose bindings reach
   several model tables maps to the table of its first binding. A table
   whose bindings name no declared model maps nothing, and neither does a
   file whose runtime config does not parse. *)
let model_tables_of_text (raw_text : string) : (string * string, string) Hashtbl.t =
  let tables = Hashtbl.create 64 in
  (match Runtime_toml.parse_string raw_text with
   | Error (_ : Runtime_toml.parse_error list) -> ()
   | Ok (cfg : Runtime_schema.config) ->
     let model_table = Hashtbl.create 64 in
     List.iter
       (fun (spec : Runtime_schema.model_spec) -> Hashtbl.replace model_table spec.id spec.table_id)
       cfg.models;
     List.iter
       (fun (binding : Runtime_schema.binding) ->
          match binding.table_key, Hashtbl.find_opt model_table binding.model_id with
          | Some key, Some table ->
            let source = binding.provider_id, key in
            if not (Hashtbl.mem tables source) then Hashtbl.add tables source table
          (* A model set or an order's step made this binding; no table of the
             file names it. *)
          | None, (Some _ | None)
          (* A binding to an undeclared model serves no model table; loading
             refuses that file (validate_no_dangling_bindings). *)
          | Some _, None -> ())
       cfg.bindings);
  tables
;;

let classify_entity_metadata ~known_provider_ids ~provider_display_names ~model_tables ~table ~key =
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
    | pid :: mid :: _
      when known_provider_mem known_provider_ids (String.lowercase_ascii pid)
           && not (String.equal mid "") ->
      ( Binding { provider = pid; model = mid; model_table = Hashtbl.find_opt model_tables (pid, mid) }
      , provider_title pid
      , None )
    | pid :: _ when known_provider_mem known_provider_ids (String.lowercase_ascii pid) ->
      Provider pid, provider_title pid, None
    | "models" :: mid :: rest when not (String.equal mid "") ->
      let sub =
        match rest with
        | [] -> None
        | sub_name :: _ -> Some (String.lowercase_ascii sub_name)
      in
      Model mid, mid, sub
    | "runtime" :: "lanes" :: lid :: _ when not (String.equal lid "") ->
      Lane lid, lid, None
    | "runtime" :: "exact_output_lanes" :: lid :: _ when not (String.equal lid "") ->
      Exact_lane lid, "Exact: " ^ lid, None
    | "runtime" :: "addon_exact_lanes" :: lid :: _ when not (String.equal lid "") ->
      Addon_lane lid, "Addon: " ^ lid, None
    | "runtime" :: "assignments" :: _ ->
      Section "runtime:assignments", "Keeper Assignments", None
    | "runtime" :: _ -> Section "runtime:default", "Default Routing", None
    | "fusion" :: _ -> Section "fusion", "Fusion", None
    | "exec" :: "ssh" :: ("pools" | "endpoints") :: pool :: _
      when not (String.equal pool "") ->
      Ssh_pool pool, "SSH: " ^ pool, None
    | "exec" :: "ssh" :: _ -> Section "ssh:global", "SSH Global", None
    | "sandbox" :: _ -> Section "sandbox", "Sandbox", None
    | "voice" :: _ -> Section "voice", "Voice TTS/STT", None
    | "slack" :: _ -> Section "slack", "Slack", None
    | "discord" :: _ -> Section "discord", "Discord", None
    | "telegram" :: _ -> Section "telegram", "Telegram", None
    | "imessage" :: _ -> Section "imessage", "iMessage", None
    | "browser" :: _ -> Section "browser", "Browser", None
    | "candle" :: _ -> Section "candle", "Candle Economy", None
    | "typesafeai" :: _ -> Section "typesafeai", "TypeSafeAI", None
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
    let file_sha256 = Auth.sha256_hash raw_text in
    let doc_res =
      if String.equal (String.trim raw_text) ""
      then Ok []
      else Keeper_toml_loader.parse_toml raw_text
    in
    (match doc_res with
     | Error detail -> Error (Validation_failed ("runtime.toml parse failed: " ^ detail))
     | Ok doc ->
       let known_provider_ids, provider_display_names = collect_provider_catalog doc in
       let model_tables = model_tables_of_text raw_text in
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
       let make_runtime_field ?env ~table ~key ~full_key ~kind ~current_value
           ~default_value ~provenance ~reload_scope ~secret ~writable ~description () =
         let meta =
           classify_entity_metadata ~known_provider_ids ~provider_display_names ~model_tables
             ~table ~key
         in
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
         ; reload_scope
         ; secret
         ; writable
         ; description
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
            ~description:"Default runtime or failover lane for unassigned Keepers" ());
       let vision_reader_val = List.assoc_opt "runtime.media.vision_reader" doc in
       push
         Cat_routing_failover
         (make_runtime_field ~table:"runtime.media" ~key:"vision_reader"
            ~full_key:"runtime.media.vision_reader" ~kind:Config_field_kind.Line
            ~current_value:
              (match vision_reader_val with
               | Some v -> toml_value_to_field_value ~secret:false v
               | None -> Val_null)
            ~default_value:Val_null
            ~provenance:
              (if Option.is_some vision_reader_val then Prov_project else Prov_default)
            ~reload_scope:Hot_reload ~secret:false ~writable:true
            ~description:
              "Optional vision-reader runtime override when the active runtime cannot inspect images natively"
            ());
       let image_generator_val = List.assoc_opt "runtime.media.image_generator" doc in
       push
         Cat_routing_failover
         (make_runtime_field ~table:"runtime.media" ~key:"image_generator"
            ~full_key:"runtime.media.image_generator" ~kind:Config_field_kind.Line
            ~current_value:
              (match image_generator_val with
               | Some v -> toml_value_to_field_value ~secret:false v
               | None -> Val_null)
            ~default_value:Val_null
            ~provenance:
              (if Option.is_some image_generator_val then Prov_project else Prov_default)
            ~reload_scope:Hot_reload ~secret:false ~writable:true
            ~description:
              "Optional image-generator runtime override when the active runtime does not generate images natively"
            ());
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
                 |> Env_config_core.trim_opt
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
              { lower = Some (Config_field_kind.Inclusive 0.5)
              ; upper = Some (Config_field_kind.Inclusive 300.0)
              ; unit = Some Shared_types.Number_unit.Seconds_between
              })
         ~default:(Code_default (Val_float 2.0)) ~reload:Hot_reload
         ~description:
           "iMessage chat.db poll interval in seconds (0.5 to 300.0, default 2.0)." ();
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
                  || Option.is_some (Env_config_core.trim_opt (Sys.getenv_opt row.env_name)))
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
                match Registry.effective_value row with
                | eff -> effective_value_to_field_value row eff
                | exception Env_config_core.Config_error _ -> Val_null)
              else (
                match configured_opt with
                | Some v -> toml_value_to_field_value ~secret:false v
                | None
                  when Option.is_some toml_key_opt
                       && Option.is_some (Config_boot_overrides.get_typed_opt row.env_name) ->
                  effective_value_to_field_value row (Registry.default_display row)
                | None ->
                  (match Registry.effective_value row with
                   | eff -> effective_value_to_field_value row eff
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
                 ~table ~key ~full_key ~kind ~current_value
                 ~default_value:
                   (* Typed like the current value, so a screen can mark a
                      number's default without parsing display text. A
                      default its kind cannot read travels as the registry's
                      text; a test keeps every numeric row out of that. *)
                   (if is_cred
                    then Val_null
                    else (
                      match registry_default_value row with
                      | Ok value -> value
                      | Error text -> Val_string text))
                 ~provenance ~reload_scope:Restart_required ~secret:is_cred ~writable
                 ~description:row.description ()))
         Registry.all;
       (* 3. Project additional declared runtime.toml keys with redaction *)
       let known_keys = Hashtbl.create 128 in
       List.iter
         (fun k -> Hashtbl.replace known_keys k ())
         [ "runtime.default"
         ; "runtime.media.vision_reader"
         ; "runtime.media.image_generator"
         ; "slack.enabled"
         ; "slack.trigger_policy"
         ; "discord.enabled"
         ; "discord.trigger_policy"
         ; "telegram.enabled"
         ; "imessage.enabled"
         ; "imessage.reply_mode"
         ; "imessage.poll_interval_sec"
         ; "imessage.chat_db_path"
         ; "imessage.self_chat_guid"
         ; "imessage.cursor_path"
         ];
       List.iter
         (fun row ->
            Option.iter (fun k -> Hashtbl.replace known_keys k ()) (Registry.toml_key_opt row))
         Registry.all;
       (* The table a provider, model or binding number sits in. A binding
          is [[<provider>.<model>]] under a provider the file declares. *)
       let number_table table : Runtime_number_key.table option =
         match List.map strip_toml_quotes (split_dotted_key_segments table) with
         | [ "providers"; _ ] -> Some Provider
         | [ "providers"; _; sub ] when String.equal sub Runtime_number_key.usage_read_table ->
           Some Provider_usage_read
         | [ "providers"; _; sub ] when String.equal sub Runtime_number_key.shared_dispatch_table
           -> Some Provider_shared_dispatch
         | [ "models"; _ ] -> Some Model
         | [ "models"; _; sub ] when String.equal sub Runtime_number_key.capabilities_table ->
           Some Model_capabilities
         | [ pid; _ ] when known_provider_mem known_provider_ids (String.lowercase_ascii pid) ->
           Some Binding
         | _ -> None
       in
       (* A number the runtime parser reads in a provider, model or binding
          table, as Runtime_number_key declares it. *)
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
       let cache_retention_kind =
         Config_field_kind.enum_of_choices_or_invalid "cache_retention"
           (List.map
              Runtime_schema.cache_retention_to_string
              Runtime_schema.all_of_cache_retention)
       in
       List.iter
         (fun (full_key, toml_v) ->
            if not (Hashtbl.mem known_keys full_key)
            then (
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
                && is_secret_key full_key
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
              let cat = category_of_runtime_key full_key in
              let is_cache_retention =
                String.equal (String.lowercase_ascii (strip_toml_quotes key)) "cache-retention"
              in
              let kind =
                if sec
                then Config_field_kind.Secret
                else if is_cache_retention
                then cache_retention_kind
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
              let reload_scope =
                classify_runtime_key_reload_scope ~known_provider_ids full_key
              in
              push
                cat
                (make_runtime_field ~table ~key ~full_key ~kind
                   ~current_value:(toml_value_to_field_value ~secret:sec toml_v)
                   ~default_value:Val_null ~provenance:Prov_project ~reload_scope ~secret:sec
                   ~writable:(kind_is_writable kind)
                   ~description:("Declared runtime.toml key " ^ full_key) ())))
         doc;
       (* 4. Optional descriptors for declared providers, models, and bindings *)
       let seen_providers : (string, unit) Hashtbl.t = Hashtbl.create 16 in
       let seen_models : (string, unit) Hashtbl.t = Hashtbl.create 16 in
       let seen_bindings : (string * string, unit) Hashtbl.t = Hashtbl.create 32 in
       let provider_order = ref [] in
       let model_order = ref [] in
       let binding_order = ref [] in
       let add_provider pid =
         if (not (String.equal pid "")) && not (Hashtbl.mem seen_providers pid)
         then (
           Hashtbl.replace seen_providers pid ();
           provider_order := pid :: !provider_order)
       in
       let add_model mid =
         if (not (String.equal mid "")) && not (Hashtbl.mem seen_models mid)
         then (
           Hashtbl.replace seen_models mid ();
           model_order := mid :: !model_order)
       in
       let add_binding pid mid =
         let pair = pid, mid in
         if (not (String.equal pid ""))
            && (not (String.equal mid ""))
            && not (Hashtbl.mem seen_bindings pair)
         then (
           Hashtbl.replace seen_bindings pair ();
           binding_order := pair :: !binding_order)
       in
       (* Only tables the file writes take optional keys. A parsed config
          also holds the ids its [efforts] expand into, which no table
          declares; writing a key under one declares that id a second time,
          and the runtime parser refuses the duplicate. *)
       List.iter
         (fun (full_key, _) ->
            let table, _ = split_table_key full_key in
            let segs = split_dotted_key_segments table |> List.map strip_toml_quotes in
            match segs with
            | "providers" :: pid :: _ -> add_provider pid
            | "models" :: mid :: _ -> add_model mid
            | [ pid; mid ]
              when known_provider_mem known_provider_ids (String.lowercase_ascii pid) ->
              add_binding pid mid
            | _ -> ())
         doc;
       let push_optional_descriptor ~table ~key ~kind ~description () =
         let full_key = table ^ "." ^ key in
         if not (Hashtbl.mem known_keys full_key)
         then (
           Hashtbl.replace known_keys full_key ();
           let descriptor =
             make_runtime_field ~table ~key ~full_key ~kind ~current_value:Val_null
               ~default_value:Val_null ~provenance:Prov_default ~reload_scope:Hot_reload
               ~secret:false ~writable:true ~description ()
           in
           push Cat_runtime_providers { descriptor with value_state = Optional_unset })
       in
       List.iter
         (fun pid ->
            let table = "providers." ^ Toml_line_editor.render_key pid in
            push_optional_descriptor ~table ~key:Runtime_schema.store_key
              ~kind:Config_field_kind.Boolean
              ~description:"Enable server-side response storage (OpenAI Responses API)" ();
            push_optional_descriptor ~table
              ~key:Runtime_schema.explicit_context_cache_ttl_s_key ~kind:ttl_kind
              ~description:"Provider-level explicit context cache TTL in seconds" ())
         (List.rev !provider_order);
       List.iter
         (fun mid ->
            let table = "models." ^ Toml_line_editor.render_key mid in
            push_optional_descriptor ~table
              ~key:Runtime_schema.explicit_context_cache_ttl_s_key ~kind:ttl_kind
              ~description:"Model-level explicit context cache TTL in seconds" ();
            push_optional_descriptor ~table ~key:"efforts"
              ~kind:Config_field_kind.String_list
              ~description:
                "Parameterized reasoning effort variants expanded into <id>@<effort> runtimes"
              ())
         (List.rev !model_order);
       List.iter
         (fun (pid, mid) ->
            let table =
              Toml_line_editor.render_key pid ^ "." ^ Toml_line_editor.render_key mid
            in
            push_optional_descriptor ~table ~key:"cache-retention"
              ~kind:cache_retention_kind
              ~description:"Prompt cache retention tier (5m | 1h | in_memory | 24h)" ();
            push_optional_descriptor ~table ~key:"efforts"
              ~kind:Config_field_kind.String_list
              ~description:"Parameterized reasoning effort variants for this provider binding"
              ())
         (List.rev !binding_order);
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

let read_keeper_runtime_assignment_context ~base_path ~keeper_name_opt =
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  if not (Sys.file_exists runtime_path)
  then None, []
  else (
    match Fs_compat.load_file runtime_path with
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception Sys_error _ -> None, []
    | raw ->
      let assigned_runtime_opt =
        match keeper_name_opt, Keeper_toml_loader.parse_toml raw with
        | Some name, Ok doc ->
          (match List.assoc_opt ("runtime.assignments." ^ name) doc with
           | Some (Keeper_toml_loader.Toml_string s) ->
             let trimmed = String.trim s in
             if String.equal trimmed "" then None else Some trimmed
           | Some
               ( Keeper_toml_loader.Toml_int _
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
           | None -> None)
        | None, _ | Some _, Error _ -> None
      in
      let runtime_choices =
        match Runtime_toml.parse_string raw with
        | Error _ -> []
        | Ok cfg ->
          let lane_ids =
            List.map (fun (l : Runtime_schema.lane_decl) -> l.id) cfg.lane_decls
          in
          let binding_ids =
            List.filter_map
              (fun (b : Runtime_schema.binding) ->
                 if b.enabled then Some (Runtime_schema.binding_key b) else None)
              cfg.bindings
          in
          let base = lane_ids @ binding_ids in
          let with_assigned =
            match assigned_runtime_opt with
            | Some cur when not (List.mem cur base) -> cur :: base
            | Some _ | None -> base
          in
          let seen = Hashtbl.create 32 in
          List.filter
            (fun id ->
               if Hashtbl.mem seen id
               then false
               else (
                 Hashtbl.replace seen id ();
                 true))
            with_assigned
      in
      assigned_runtime_opt, runtime_choices)
;;

let keeper_schema_fields ~doc ~is_create ~assigned_runtime_opt ~runtime_choices ~sandbox_image_kind =
  let lookup full_key = List.assoc_opt full_key doc in
  let prov_of full_key =
    if is_create
    then Prov_default
    else if Option.is_some (lookup full_key)
    then Prov_keeper
    else Prov_default
  in
  let field ~cat ~kind ?(writable = true) ?(default_value = Val_null) ?(reload = Next_turn)
      ~description toml_key =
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
             | None -> default_value)
        ; default_value
        ; provenance = prov_of full_key
        ; value_state = (if Option.is_some written then Written_unshipped else Inherited)
        ; shipped_value = None
        ; reload_scope = reload
        ; secret = false
        ; writable
        ; description
        ; meta = None
        } )
  in
  let runtime_assignment_field =
    let written = (not is_create) && Option.is_some assigned_runtime_opt in
    let prov = if written then Prov_project else Prov_default in
    let kind =
      match Config_field_kind.runtime_target_of_choices runtime_choices with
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
      ; reload_scope = Next_turn
      ; secret = false
      ; writable = true
      ; description =
          "Assigned runtime or failover lane stored in runtime.toml [runtime.assignments]"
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
        ~reload:Restart_required
        ~description:"Canonical Keeper identifier matching filename <name>.toml"
    | Group ->
      field key ~cat:Cat_keepers_autonomy ~kind:Config_field_kind.Line
        ~description:
          "Group id: the file name of groups/<id>.toml in the config directory. The group file has to exist; blank removes the Keeper from its group"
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
          (* A new Keeper has no profile until the operator picks one: boot
             refuses one without, so showing docker there would show a value
             nothing writes. *)
          (if is_create
           then Val_null
           else Val_string (Sandbox_profile.sandbox_profile_to_string Sandbox_profile.Docker))
        ~description:"Execution isolation backend (docker | microvm | remote_ssh)"
    | Network_mode ->
      field key ~cat:Cat_sandbox_infra ~kind:(enum Sandbox_profile.valid_network_mode_strings)
        ~default_value:
          (Val_string (Sandbox_profile.network_mode_to_string Sandbox_profile.Network_none))
        ~description:"Sandbox outbound network boundary (none | inherit | policy)"
    | Sandbox_image ->
      field key ~cat:Cat_sandbox_infra ~kind:sandbox_image_kind
        ~description:"Container or microVM image reference"
    | Microvm_backend ->
      field key ~cat:Cat_sandbox_infra ~kind:(enum Keeper_microvm_backend.valid_strings)
        ~description:
          "Hypervisor runtime for microvm profile (apple_container | microsandbox | nerdctl_kata)"
    | Microvm_memory ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.Line
        ~description:
          "MicroVM guest memory: a whole number followed by m or g. Unset uses the workspace default"
    | Microvm_cpus ->
      field key ~cat:Cat_sandbox_infra
        ~kind:(whole_number ~min_inclusive:1 Shared_types.Number_unit.Count)
        ~description:"MicroVM guest CPU count. Unset uses the workspace default"
    | Remote_endpoint ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.Line
        ~description:"Named SSH endpoint from runtime.toml [exec.ssh.endpoints.<name>]"
    | Observation_run ->
      field key ~cat:Cat_sandbox_infra ~kind:(enum Sandbox_profile.valid_observation_run_strings)
        ~description:
          "Box a command runs in before the judge is asked (observe | guest_local). Not for the docker profile"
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
    | Tools_deny ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.String_list
        ~default_value:(Val_string_list [])
        ~description:"Model-visible built-in tool names denied for this Keeper"
    | Tools_attached_allow ->
      field key ~cat:Cat_sandbox_infra ~kind:Config_field_kind.String_list
        ~default_value:(Val_string_list [])
        ~description:"Explicitly allowed attached connector/addon tools for this Keeper"
    | Skills_names ->
      field key ~cat:Cat_keepers_autonomy ~kind:Config_field_kind.String_list
        ~default_value:(Val_string_list [])
        ~description:"Ordered skill package names loaded into this Keeper's context"
    | Voice_always_allow ->
      field key ~cat:Cat_economy_connectors ~kind:Config_field_kind.Boolean
        ~default_value:(Val_bool false) ~reload:Hot_reload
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
    let file_sha256 = Auth.sha256_hash raw_text in
    let by_cat : (config_category, field_spec list) Hashtbl.t = Hashtbl.create 8 in
    List.iter (fun c -> Hashtbl.replace by_cat c []) all_config_categories;
    let assigned_runtime_opt, runtime_choices =
      read_keeper_runtime_assignment_context ~base_path ~keeper_name_opt
    in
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
        | Ok layouts ->
          (match Config_field_kind.enum_of_choices (List.map fst layouts) with
           | Some kind -> kind
           | None -> Config_field_kind.Line)
    in
    List.iter
      (fun (cat, spec) ->
         let prev =
           match Hashtbl.find_opt by_cat cat with
           | Some lst -> lst
           | None -> []
         in
         Hashtbl.replace by_cat cat (spec :: prev))
      (keeper_schema_fields ~doc ~is_create ~assigned_runtime_opt ~runtime_choices
         ~sandbox_image_kind);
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

let group_schema ~base_path ~id =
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
        | Ok group ->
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
            ; reload_scope = Next_turn
            ; secret = false
            ; writable
            ; description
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
                ~description:"Goal ids the group works on"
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
            ; file_sha256 = Auth.sha256_hash raw
            ; categories =
                [ { category = Cat_keepers_autonomy
                  ; id = config_category_to_string Cat_keepers_autonomy
                  ; title = config_category_title Cat_keepers_autonomy
                  ; fields
                  }
                ]
            }))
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
  | Model id -> `Assoc [ "kind", `String "model"; "id", `String id ]
  | Binding { provider; model; model_table } ->
    `Assoc
      [ "kind", `String "binding"
      ; "provider", `String provider
      ; "model", `String model
      ; ( "model_table"
        , match model_table with
          | Some table -> `String table
          | None -> `Null )
      ]
  | Lane id -> `Assoc [ "kind", `String "lane"; "id", `String id ]
  | Exact_lane id -> `Assoc [ "kind", `String "exact_lane"; "id", `String id ]
  | Addon_lane id -> `Assoc [ "kind", `String "addon_lane"; "id", `String id ]
  | Ssh_pool id -> `Assoc [ "kind", `String "ssh_pool"; "id", `String id ]
  | Section id -> `Assoc [ "kind", `String "section"; "id", `String id ]
;;

let field_spec_to_json (f : field_spec) =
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
      ; "sub_group", Json_util.string_opt_to_json sub_group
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
       ; "provenance", `String (provenance_to_string f.provenance)
       ; "value_state", `String (value_state_to_string f.value_state)
       ; ( "shipped_value"
         , match f.shipped_value with
           | Some value -> field_value_to_json value
           | None -> `Null )
       ; "reload_scope", `String (reload_scope_to_string f.reload_scope)
       ; "secret", `Bool f.secret
       ; "writable", `Bool f.writable
       ; "description", `String f.description
       ]
     @ Config_field_kind.wire_members f.kind
     @ entity_members)
;;

let schema_data_to_json (data : schema_data) =
  let keeper_members =
    if not data.has_keeper_field
    then []
    else [ "keeper", Json_util.string_opt_to_json data.keeper ]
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
