module Number_unit = Shared_types.Number_unit
module Kind = Shared_types.Config_field_kind

type value_kind =
  | Boolean
  | Integer of Shared_types.Number_unit.t
  | Float of Shared_types.Number_unit.t
  | String

type value_range =
  | Unbounded
  | Integer_range of
      { min_inclusive : int option
      ; max_inclusive : int option
      }
  | Float_range of
      { lower : Shared_types.Config_field_kind.bound option
      ; upper : Shared_types.Config_field_kind.bound option
      }

(* [Toml_and_env]: the TOML key seeds the variable, and a variable set in the
   process environment is a caller override that wins. [Toml_only]: the TOML key
   is the only input and the process environment is not read, so the shell that
   started the server cannot change what the file says; [env_name] is then only
   the key the boot load stores the value under. [Env_only]: no TOML key. *)
type exposure =
  | Toml_and_env of string
  | Toml_only of string
  | Env_only

(* How the operator surface reads the value a runtime consumer sees. A
   [Reader] calls the owning typed accessor and says what is shown for its
   result; it may raise [Env_config_core.Config_error] for a malformed input. A
   credential is projected as present or absent, never as its value. *)
type effective =
  | Reader of (unit -> Setting_display.t)
  | Credential_presence

(* The operator-facing group a row is listed under. *)
type category =
  | Turn
  | Bootstrap
  | Lifecycle
  | Heartbeat
  | Diagnostics
  | Supervisor
  | Metrics
  | Memory
  | Maintenance
  | Media
  | Board
  | Transport
  | Sandbox
  | Web_search
  | Operator
  | Host_pressure
  | Otel
  | Lane_addons
  | Session
  | Voice
  | Dashboard
  | Shutdown

(* When a value saved to runtime.toml takes effect. [On_save]: each reader
   calls the row's accessor at every use, so the new value holds once it is in
   the boot store. [After_restart]: a reader keeps the value it read when the
   server or its own loop started. *)
type applies =
  | On_save
  | After_restart

type default =
  | Shown of Setting_display.t
  | Shipped of string

type setting =
  { env_name : string
  ; exposure : exposure
  ; effective : effective
  ; value_kind : value_kind
  ; value_range : value_range
  ; value_meaning : (string -> (unit, string) result) option
  ; applies : applies
  ; unset_problem : unit -> string option
  ; default : default
  ; consumers : string list
  ; category : category
  ; description : string
  }

let int_range ?min ?max () = Integer_range { min_inclusive = min; max_inclusive = max }

let inclusive_bound = Option.map (fun value -> Kind.Inclusive value)

(* A float from [min] (on it) to [max] (on it); either end may be left out. *)
let float_range ?min ?max () =
  Float_range { lower = inclusive_bound min; upper = inclusive_bound max }
;;

(* A float strictly above [above], up to [max] (on it). *)
let float_above ?max above =
  Float_range { lower = Some (Kind.Exclusive above); upper = inclusive_bound max }
;;

let display_bool value = Setting_display.Bool value
let display_int value = Setting_display.Int value
let display_file_float value = Setting_display.Float value
let display_text value = Setting_display.Text value
let display_string_option = Option.fold ~none:Setting_display.Unset ~some:display_text
let display_float_option = Option.fold ~none:Setting_display.Unset ~some:display_file_float

(* The web-search chain admits a provider on the same test, a non-blank
   value. *)
let display_credential_presence = function
  | Some value when String.trim value <> "" -> Setting_display.Withheld
  | Some _ | None -> Setting_display.Unset
;;

let row
    ?(range = Unbounded)
    ?meaning
    ?(applies = After_restart)
    ?(unset_problem = fun () -> None)
    ~effective
    ~env_name
    ~exposure
    ~value_kind
    ~default
    ~consumers
    ~category
    description
  =
  { env_name
  ; exposure
  ; effective
  ; value_kind
  ; value_range = range
  ; value_meaning = meaning
  ; applies
  ; unset_problem
  ; default
  ; consumers
  ; category
  ; description
  }
;;

let setting
    ?range
    ?meaning
    ?applies
    ?unset_problem
    ~effective
    ~env_name
    ~exposure
    ~value_kind
    ~default
    ~consumers
    ~category
    description
  =
  row ?range ?meaning ?applies ?unset_problem ~effective ~env_name ~exposure ~value_kind
    ~default:(Shown default) ~consumers ~category description
;;

(* A [Toml_and_env] row whose default is the value the runtime.toml of this
   build holds at [toml_key]. One argument names both, so the key the row
   reads and the key its default is shown from cannot differ. *)
let shipped_setting
    ?range
    ?meaning
    ?applies
    ~effective
    ~env_name
    ~toml_key
    ~value_kind
    ~consumers
    ~category
    description
  =
  row ?range ?meaning ?applies ~effective ~env_name
    ~exposure:(Toml_and_env toml_key) ~value_kind ~default:(Shipped toml_key)
    ~consumers ~category description
;;

(* As [shipped_setting], for a [Toml_only] row: the process environment does
   not feed it, so the workspace's runtime.toml and then this build's decide
   the value. *)
let shipped_file_setting
    ?range
    ?meaning
    ?applies
    ~effective
    ~env_name
    ~toml_key
    ~value_kind
    ~consumers
    ~category
    description
  =
  row ?range ?meaning ?applies ~effective ~env_name
    ~exposure:(Toml_only toml_key) ~value_kind ~default:(Shipped toml_key)
    ~consumers ~category description
;;

let shown_default row =
  match row.default with
  | Shown shown -> shown
  | Shipped key ->
    (match row.value_kind with
     | Boolean -> display_bool (Shipped_runtime_toml.bool key)
     | Integer _ -> display_int (Shipped_runtime_toml.int key)
     | Float _ -> display_file_float (Shipped_runtime_toml.float key)
     | String -> display_text (Shipped_runtime_toml.string key))
;;

let default_display row = Setting_display.to_string (shown_default row)

(* A web-search provider's API address. Brave's LLM context reads Brave's
   key, so it has no row of its own. SearXNG takes no key, so its address is
   also what admits it into the default order. An unset key reads as "(none)",
   not as a refusal: [Keeper_runtime_config] runs every reader before the
   file loads, and only a search that reaches the provider needs the key. *)
let web_search_address_setting provider =
  setting
    ~meaning:(fun text ->
      Result.map (fun (_ : string option) -> ()) (Web_search_provider.parse_address text))
    ~effective:
      (Reader
         (fun () ->
            match Web_search_provider.configured_address provider with
            | Ok address -> display_string_option address
            | Error detail -> raise (Env_config_core.Config_error detail)))
    ~env_name:(Web_search_provider.address_env_name provider)
    ~exposure:(Toml_only (Web_search_provider.address_key provider))
    ~value_kind:String
    ~default:Setting_display.Unset
    ~consumers:[ "Tool_misc_web_search" ]
    ~category:Web_search
    (Printf.sprintf
       "Base address of the %s search API; the caller adds the path"
       (Web_search_provider.label provider))
;;

(* An unset address reads as "(none)". A refused one raises, as the web search
   addresses above do. *)
let office_editor_address_setting which =
  setting
    ~meaning:(fun text ->
      Result.map (fun (_ : Public_base_url.t) -> ()) (Public_base_url.parse text))
    ~effective:
      (Reader
         (fun () ->
            match Office_editor_setting.address which with
            | Ok address ->
              display_string_option
                (Option.map (fun (url : Public_base_url.t) -> url.text) address)
            | Error detail -> raise (Env_config_core.Config_error detail)))
    ~env_name:(Office_editor_setting.store_name which)
    ~exposure:(Toml_only (Office_editor_setting.toml_key which))
    ~value_kind:String
    ~default:Setting_display.Unset
    ~applies:On_save
    ~consumers:[ "Server_routes_http_routes_office_editor"; "Server_request_authority" ]
    ~category:Dashboard
    (Office_editor_setting.description which)
;;

module Keeper_oauth = Env_config_runtime.Keeper_oauth

let oauth_setting ?range ?meaning
    ?(consumers = [ "Server_keeper_oauth"; "Server_keeper_oauth_http" ])
    (field : 'a Keeper_oauth.setting) value_kind display description =
  shipped_file_setting ?range ?meaning
    ~effective:(Reader (fun () -> display (field.read ())))
    ~env_name:field.store_name ~toml_key:field.toml_key ~value_kind
    ~consumers
    ~category:Transport description
;;

(* Each consumer of a {!File_setting} calls its reader at each use, so a row is
   [On_save] unless what it feeds runs once when the server starts. *)
let file_setting ?range ?(applies = On_save) ~consumers ~category
    (field : 'a File_setting.t) value_kind display description =
  shipped_file_setting ?range ~applies
    ~effective:(Reader (fun () -> display (File_setting.read field)))
    ~env_name:field.store_name ~toml_key:field.toml_key ~value_kind
    ~consumers ~category description
;;

(* Keep rows grouped by operator-facing category and TOML namespace. A row
   leaves with the contract it described; a key that names a removed row is
   then an unknown key to boot/save validation, like any other. *)
let all =
  [ shipped_file_setting
      (* The clamp in Env_config_keeper.KeeperLaneGate is [0.001, 600], which
         is what this range repeats. Its doc comment says "(0, 600]"; the code
         is the one an operator meets. *)
      ~range:(float_range ~min:0.001 ~max:600. ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_keeper.KeeperLaneGate.admission_wait_budget_sec ())))
      ~env_name:Env_config_keeper.KeeperLaneGate.admission_wait_budget_sec_env
      ~toml_key:Env_config_keeper.KeeperLaneGate.admission_wait_budget_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Keeper_msg_async submit lane" ]
      ~category:Turn
      "Seconds a submit waits for its lane before reporting it unavailable"
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_bool (Env_config_keeper.KeeperReactive.enabled ())))
      ~env_name:Env_config_keeper.KeeperReactive.enabled_env
      ~toml_key:Env_config_keeper.KeeperReactive.enabled_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Keeper_lifecycle_gate_env"; "Keeper_world_observation" ]
      ~category:Lifecycle
      "Global kill-switch for reactive keeper turns"
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_bool (Env_config_keeper.KeeperBootstrap.enabled ())))
      ~env_name:Env_config_keeper.KeeperBootstrap.enabled_env
      ~toml_key:Env_config_keeper.KeeperBootstrap.enabled_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Keeper_lifecycle_gate_env"; "Keeper_activation_readiness" ]
      ~category:Lifecycle
      "Global switch for automatic Keeper startup and spontaneous turns"
  ; setting
      ~meaning:
        (fun text ->
           Result.map
             (fun (_ : string) -> ())
             (Env_config_keeper.KeeperAutonomous.validate_wake_prompt text))
      ~effective:
        (Reader
           (fun () ->
              (* Reports the same string the prompt builder uses, so the settings
                 panel and the turn agree. *)
              display_text (Env_config_keeper.KeeperAutonomous.wake_prompt ())))
      ~env_name:"MASC_KEEPER_AUTONOMOUS_WAKE_PROMPT"
      ~exposure:(Toml_only Env_config_keeper.KeeperAutonomous.wake_prompt_toml_key)
      ~value_kind:String
      ~default:(display_text Env_config_keeper.KeeperAutonomous.default_wake_prompt)
      ~consumers:[ "Keeper_unified_prompt" ]
      ~category:Lifecycle
      "User message an autonomous turn is woken with, before any keeper override"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperKeepalive.interval_sec ())))
      ~applies:On_save
      ~env_name:Env_config_keeper.KeeperKeepalive.interval_sec_env
      ~toml_key:Env_config_keeper.KeeperKeepalive.interval_sec_toml_key
      ~value_kind:(Integer Number_unit.Seconds_between)
      ~consumers:[ "Env_config_keeper.KeeperKeepalive"; "Keeper_heartbeat_loop" ]
      ~category:Heartbeat
      "Seconds until an idle Keeper wakes by itself; twice and then four times as long while nothing comes"
  ; shipped_file_setting
      ~range:(float_above ~max:3600.0 0.0)
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_keeper.KeeperKeepalive.stall_retry_interval_sec ())))
      ~env_name:Env_config_keeper.KeeperKeepalive.stall_retry_interval_sec_env
      ~toml_key:Env_config_keeper.KeeperKeepalive.stall_retry_interval_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Env_config_keeper.KeeperKeepalive"
        ; "Keeper_heartbeat_loop"
        ; "Keeper_direct_input_restart"
        ]
      ~category:Turn
      "Seconds a Keeper waits before it runs a stalled turn's input again from the start"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ~max:1000 ())
      ~effective:
        (Reader
           (fun () -> display_int (Env_config_keeper.KeeperKeepalive.stall_retry_max ())))
      ~env_name:Env_config_keeper.KeeperKeepalive.stall_retry_max_env
      ~toml_key:Env_config_keeper.KeeperKeepalive.stall_retry_max_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:
        [ "Env_config_keeper.KeeperKeepalive"
        ; "Keeper_heartbeat_loop"
        ; "Keeper_direct_input_restart"
        ]
      ~category:Turn
      "Times a stalled turn's input runs again from the start (heartbeat: in a row, chat: per operation); 0 keeps the plain cadence"
  ; shipped_file_setting
      ~range:(int_range ~min:15 ~max:3600 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperRuntime.snapshot_sec ())))
      ~applies:On_save
      ~env_name:Env_config_keeper.KeeperRuntime.snapshot_sec_env
      ~toml_key:Env_config_keeper.KeeperRuntime.snapshot_sec_toml_key
      ~value_kind:(Integer Number_unit.Seconds_between)
      ~consumers:[ "Env_config_keeper.KeeperRuntime"; "Keeper_heartbeat_loop" ]
      ~category:Heartbeat
      "Keepalive snapshot interval in seconds"
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_bool (Env_config_keeper.WorkAsHeartbeat.enabled ())))
      ~applies:On_save
      ~env_name:Env_config_keeper.WorkAsHeartbeat.enabled_env
      ~toml_key:Env_config_keeper.WorkAsHeartbeat.enabled_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Env_config_keeper.WorkAsHeartbeat"; "Keeper_heartbeat_loop" ]
      ~category:Heartbeat
      "Count successful workspace work heartbeat as presence proof"
  ; shipped_file_setting
      ~range:(float_range ~min:0.1 ~max:10.0 ())
      ~effective:(Reader (fun () -> display_file_float (Env_config_keeper.KeeperKeepalive.sleep_chunk_sec ())))
      ~env_name:Env_config_keeper.KeeperKeepalive.sleep_chunk_sec_env
      ~toml_key:Env_config_keeper.KeeperKeepalive.sleep_chunk_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:[ "Env_config_keeper.KeeperKeepalive"; "Keeper_heartbeat_loop" ]
      ~category:Heartbeat
      "Interruptible heartbeat sleep chunk in seconds"
  ; shipped_file_setting
      ~range:
        (float_range
           ~min:Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec
           ~max:3600.0
           ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float (Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec ())))
      ~env_name:Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec_env
      ~toml_key:Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Env_config_keeper.KeeperKeepalive"
        ; "Keeper_runtime_failure_route"
        ; "Keeper_turn_driver"
        ; "Keeper_heartbeat_loop"
        ]
      ~category:Heartbeat
      "Fallback cap for provider rests without usable reset hints, in seconds; provider hints are preserved"
  ; shipped_file_setting
      ~range:
        (float_range
           ~min:Env_config_keeper.KeeperKeepalive.resting_usage_read_interval_min_sec
           ~max:Env_config_keeper.KeeperKeepalive.resting_usage_read_interval_max_sec
           ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_keeper.KeeperKeepalive.resting_usage_read_interval_sec ())))
      ~env_name:Env_config_keeper.KeeperKeepalive.resting_usage_read_interval_sec_env
      ~toml_key:Env_config_keeper.KeeperKeepalive.resting_usage_read_interval_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:[ "Env_config_keeper.KeeperKeepalive"; "Runtime_provider_usage_read" ]
      ~category:Heartbeat
      "Seconds between rounds of usage reads of the Codex, Antigravity and Muse Code accounts that wait for a spent usage window"
  ; shipped_file_setting
      (* Blank is unset, as the reader reads it: the text check and the reader
         must agree on what the file may hold. *)
      ~meaning:
        (fun text ->
          if String.trim text = "" then Ok ()
          else
            Result.map
              (fun (_ : Env_config_keeper.KeeperKeepalive.turn_tick) -> ())
              (Env_config_keeper.KeeperKeepalive.turn_tick_of_string text))
      ~effective:
        (Reader
           (fun () ->
              (match Env_config_keeper.KeeperKeepalive.turn_tick_sec () with
              | Ok tick ->
                display_text (Env_config_keeper.KeeperKeepalive.turn_tick_to_string tick)
              | Error detail -> raise (Env_config_core.Config_error detail))))
      ~applies:On_save
      ~env_name:Env_config_keeper.KeeperKeepalive.turn_tick_sec_env
      ~toml_key:Env_config_keeper.KeeperKeepalive.turn_tick_sec_toml_key
      ~value_kind:String
      ~consumers:
        [ "Keeper_heartbeat_loop"; "Keeper_keepalive_signal" ]
      ~category:Heartbeat
      "Keeper tick length in seconds, or off: an at_tick wake waits for that Keeper's next tick boundary, and off wakes at once"
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_bool (Env_config_keeper.KeeperWireCapture.enabled ())))
      ~env_name:Env_config_keeper.KeeperWireCapture.enabled_env
      ~toml_key:Env_config_keeper.KeeperWireCapture.enabled_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Env_config_keeper.KeeperWireCapture"; "Keeper wire capture" ]
      ~category:Diagnostics
      "Enable diagnostic provider wire capture"
  ; (* Sized in TOML beside the switch that turns the feature on. [wire_capture]
       is an owned namespace: a key with no setting of its own is rejected as
       unknown at load, so sizing capture there needs a row for each key.

       Both are bounded diagnostic budgets — the range below is enforced when
       the file loads — and the consequential switch, whether raw provider
       payloads are captured at all, is operator-editable here too. *)
    shipped_file_setting
      ~range:(int_range ~min:1 ~max:30 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperWireCapture.retention_days ())))
      ~env_name:Env_config_keeper.KeeperWireCapture.retention_days_env
      ~toml_key:Env_config_keeper.KeeperWireCapture.retention_days_toml_key
      ~value_kind:(Integer Number_unit.Days)
      ~consumers:[ "Env_config_keeper.KeeperWireCapture"; "Keeper wire capture retention" ]
      ~category:Diagnostics
      "Wire-capture retention in days"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ~max:1073741824 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperWireCapture.max_bytes ())))
      ~env_name:Env_config_keeper.KeeperWireCapture.max_bytes_env
      ~toml_key:Env_config_keeper.KeeperWireCapture.max_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Env_config_keeper.KeeperWireCapture"; "Keeper wire capture retention" ]
      ~category:Diagnostics
      "Maximum active and retained wire-capture bytes"
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_bool (Env_config_keeper.KeeperRuntime.debug ())))
      ~env_name:Env_config_keeper.KeeperRuntime.debug_env
      ~toml_key:Env_config_keeper.KeeperRuntime.debug_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Env_config_keeper.KeeperRuntime"; "Keeper logging" ]
      ~category:Diagnostics
      "Enable keeper debug logging"
  ; shipped_file_setting
      ~effective:
        (Reader (fun () -> display_bool (Env_config_runtime.Process_memory_log.enabled ())))
      ~env_name:Env_config_runtime.Process_memory_log.enabled_env
      ~toml_key:Env_config_runtime.Process_memory_log.enabled_toml_key
      ~value_kind:Boolean
      ~consumers:
        [ "Server_runtime_bootstrap.initialize_owner_state_blocking"; "Server_memory_log.run" ]
      ~category:Diagnostics
      "Write the server's resident memory, OCaml heap and running Keeper turns to the server log"
  ; shipped_file_setting
      ~range:(float_range ~min:Env_config_runtime.Process_memory_log.interval_min_sec ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float (Env_config_runtime.Process_memory_log.interval_sec ())))
      ~env_name:Env_config_runtime.Process_memory_log.interval_env
      ~toml_key:Env_config_runtime.Process_memory_log.interval_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:
        [ "Server_runtime_bootstrap.initialize_owner_state_blocking"; "Server_memory_log.run" ]
      ~category:Diagnostics
      "Seconds between two server memory log lines"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:
        (Reader
           (fun () ->
              display_int
                (Option.value ~default:0 (Env_config_runtime.Executor.domain_count_override ()))))
      ~env_name:(Env_setting.Int_knob.env_name Env_setting.Int_knob.Executor_domain_count)
      ~toml_key:(Env_setting.Int_knob.toml_key Env_setting.Int_knob.Executor_domain_count)
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Env_config_runtime.Executor"; "Server_runtime_bootstrap" ]
      ~category:Operator
      "Executor domain count override; 0 keeps the host-aware recommendation"
  ; shipped_setting
      ~range:(int_range ~min:0 ())
      ~effective:
        (Reader
           (fun () ->
              (* The server defers to the OCaml runtime when this is set. *)
              let applied =
                match Sys.getenv_opt "OCAMLRUNPARAM" with
                | Some _ -> (Gc.get ()).space_overhead
                | None -> Env_config_runtime.Server_gc.space_overhead ()
              in
              display_int applied))
      ~env_name:(Env_setting.Int_knob.env_name Env_setting.Int_knob.Gc_space_overhead)
      ~toml_key:(Env_setting.Int_knob.toml_key Env_setting.Int_knob.Gc_space_overhead)
      ~value_kind:(Integer Number_unit.Percent)
      ~consumers:[ "Env_config_runtime.Server_gc"; "Server_runtime_bootstrap" ]
      ~category:Operator
      "OCaml GC space_overhead the server sets at boot when OCAMLRUNPARAM is unset"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:
        (Reader (fun () -> display_int (Env_config_runtime.Workspace_file.max_read_bytes_live ())))
      ~env_name:(Env_setting.Int_knob.env_name Env_setting.Int_knob.Workspace_file_max_read_bytes)
      ~toml_key:(Env_setting.Int_knob.toml_key Env_setting.Int_knob.Workspace_file_max_read_bytes)
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Env_config_runtime.Workspace_file"; "Server_routes_http_routes_workspace" ]
      ~category:Operator
      "Maximum bytes the IDE workspace file endpoint serves in one response"
  ; shipped_file_setting
      ~range:(float_range ~min:0.0 ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime_services.Operator.keeper_list_cache_ttl_sec ())))
      ~env_name:Env_config_runtime_services.Operator.keeper_list_cache_ttl_env
      ~toml_key:Env_config_runtime_services.Operator.keeper_list_cache_ttl_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Keeper_tool_surface_ops.keeper_list_cache_ttl_s" ]
      ~category:Operator
      "TTL in seconds for the Keeper list cache; 0 disables reuse"
  ; shipped_file_setting
      ~range:(float_range ~min:0.5 ~max:60.0 ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime_services.Host_pressure.fd_poll_interval_sec ())))
      ~env_name:Env_config_runtime_services.Host_pressure.fd_poll_interval_env
      ~toml_key:Env_config_runtime_services.Host_pressure.fd_poll_interval_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:[ "Host_fd_pressure_poller.start" ]
      ~category:Host_pressure
      "Seconds between reads of the host fd pressure state file"
  ; shipped_file_setting
      ~range:
        (int_range
           ~min:Env_config_keeper.KeeperTurn.batch_limit_min
           ~max:Env_config_keeper.KeeperTurn.batch_limit_max
           ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperTurn.batch_limit ())))
      ~env_name:Env_config_keeper.KeeperTurn.batch_limit_env
      ~toml_key:Env_config_keeper.KeeperTurn.batch_limit_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Keeper_config.keeper_batch_limit"; "Server transition outbox recovery" ]
      ~category:Turn
      "Keeper queues one server maintenance pass recovers deliveries for; it does not size a turn"
  ; shipped_file_setting
      ~range:
        (float_range
           ~min:Env_config_keeper.KeeperTurn.temperature_min
           ~max:Env_config_keeper.KeeperTurn.temperature_max
           ())
      ~effective:(Reader (fun () -> display_file_float (Env_config_keeper.KeeperTurn.temperature ())))
      ~applies:On_save
      ~env_name:Env_config_keeper.KeeperTurn.temperature_env
      ~toml_key:Env_config_keeper.KeeperTurn.temperature_toml_key
      ~value_kind:(Float Number_unit.Plain)
      ~consumers:[ "Keeper_config.keeper_unified_temperature"; "Runtime_inference" ]
      ~category:Turn
      "Fallback sampling temperature for keeper turns"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:
        (Reader
           (fun () -> display_int (Env_config_keeper.KeeperTurn.compaction_anchor_max_bytes ())))
      ~env_name:Env_config_keeper.KeeperTurn.compaction_anchor_max_bytes_env
      ~toml_key:Env_config_keeper.KeeperTurn.compaction_anchor_max_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Keeper_compaction.effective_anchor_budget" ]
      ~category:Turn
      "Largest compaction anchor a Keeper prompt carries, in bytes"
  ; setting
      ~effective:
        (Reader
           (fun () ->
              (match Env_config_keeper.KeeperTurn.enable_thinking () with
              | Some enabled -> display_bool enabled
              | None -> Setting_display.Provider_default)))
      ~applies:On_save
      ~env_name:"MASC_KEEPER_ENABLE_THINKING"
      ~exposure:(Toml_only "turn.enable_thinking")
      ~value_kind:Boolean
      ~default:Setting_display.Provider_default
      ~consumers:[ "Keeper_config.keeper_enable_thinking"; "Keeper_agent_run" ]
      ~category:Turn
      "Pass the thinking-mode request to the selected runtime"
  ; setting
      ~range:
        (float_above ~max:Env_config_keeper.KeeperKeepalive.provider_call_deadline_max_sec 0.0)
      ~effective:
        (Reader
           (fun () ->
              (match Env_config_keeper.KeeperKeepalive.stream_idle_timeout_sec () with
              | Some value -> display_file_float value
              | None ->
                display_file_float
                  Env_config_keeper.KeeperKeepalive.stream_idle_failsafe_floor_sec)))
      ~env_name:Env_config_keeper.KeeperKeepalive.stream_idle_timeout_env_key
      ~exposure:(Toml_only "turn.stream_idle_timeout_sec")
      ~value_kind:(Float Number_unit.Seconds)
      ~default:
        (* Unset, the resolved layer uses this fail-safe floor. *)
        (display_file_float Env_config_keeper.KeeperKeepalive.stream_idle_failsafe_floor_sec)
      ~consumers:
        [ "Keeper_runtime_resolved"; "Runtime_agent_context"; "Server_runtime_bootstrap" ]
      ~category:Turn
      "Streaming provider inter-line idle timeout; also how soon a quiet connection ends when \
       its peer cannot be reached, before the first line too"
  ; setting
      ~range:
        (float_above ~max:Env_config_keeper.KeeperKeepalive.provider_call_deadline_max_sec 0.0)
      ~effective:
        (Reader
           (fun () ->
              (match Env_config_keeper.KeeperKeepalive.first_event_timeout_sec () with
              | Some value -> display_file_float value
              | None ->
                display_file_float
                  Env_config_keeper.KeeperKeepalive.first_event_failsafe_floor_sec)))
      ~env_name:Env_config_keeper.KeeperKeepalive.first_event_timeout_env_key
      ~exposure:(Toml_only "turn.first_event_timeout_sec")
      ~value_kind:(Float Number_unit.Seconds)
      ~default:
        (* Unset, the resolved layer uses this fail-safe floor. *)
        (display_file_float Env_config_keeper.KeeperKeepalive.first_event_failsafe_floor_sec)
      ~consumers:[ "Keeper_runtime_resolved"; "Runtime_agent_context" ]
      ~category:Turn
      "Streaming provider first-event (TTFT/prefill) timeout"
  ; setting
      ~range:
        (float_range
           ~min:Env_config_keeper.KeeperKeepalive.provider_call_deadline_min_sec
           ~max:Env_config_keeper.KeeperKeepalive.provider_call_deadline_max_sec
           ())
      ~effective:
        (Reader
           (fun () ->
              (match Env_config_keeper.KeeperKeepalive.provider_call_deadline_sec_override () with
              | Some value -> display_file_float value
              | None ->
                display_file_float
                  Env_config_keeper.KeeperKeepalive.provider_call_deadline_failsafe_floor_sec)))
      ~env_name:Env_config_keeper.KeeperKeepalive.provider_call_deadline_env_key
      ~exposure:(Toml_only "turn.provider_call_deadline_sec")
      ~value_kind:(Float Number_unit.Seconds)
      ~default:
        (* Unset, the resolved layer uses this fail-safe floor. *)
        (display_file_float Env_config_keeper.KeeperKeepalive.provider_call_deadline_failsafe_floor_sec)
      ~consumers:
        [ "Keeper_runtime_resolved"
        ; "Keeper_turn_driver_try_provider attempt watchdog"
        ; "Keeper_provider_subcall"
        ; "Keeper_identity_tools MCP transport"
        ]
      ~category:Turn
      "No-progress threshold for a provider call attempt and a tool's provider sub-call"
  ; shipped_file_setting
      ~range:
        (int_range
           ~min:Env_config_keeper.KeeperAdmissionBounds.max_events_floor
           ~max:Env_config_keeper.KeeperAdmissionBounds.max_events_ceiling
           ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperAdmissionBounds.max_events ())))
      ~env_name:Env_config_keeper.KeeperAdmissionBounds.max_events_env_key
      ~toml_key:Env_config_keeper.KeeperAdmissionBounds.max_events_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:
        [ "Env_config_keeper.KeeperAdmissionBounds"
        ; "Keeper_heartbeat_stimulus_intake ready_batch"
        ]
      ~category:Turn
      "Maximum durable queue selections admitted into one turn; the rest stay pending for a later turn (#29365)"
  ; shipped_file_setting
      ~range:(int_range ~min:Env_config_keeper.KeeperPatchWalks.value_floor ())
      ~effective:
        (Reader (fun () -> display_int (Env_config_keeper.KeeperPatchWalks.max_concurrent ())))
      ~env_name:Env_config_keeper.KeeperPatchWalks.max_concurrent_env_key
      ~toml_key:Env_config_keeper.KeeperPatchWalks.max_concurrent_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Keeper_patch_walk_run.pool" ]
      ~category:Turn
      "Patch walks that run at once in this server"
  ; shipped_file_setting
      ~range:(int_range ~min:Env_config_keeper.KeeperPatchWalks.value_floor ())
      ~effective:
        (Reader
           (fun () -> display_int (Env_config_keeper.KeeperPatchWalks.browser_max_concurrent ())))
      ~env_name:Env_config_keeper.KeeperPatchWalks.browser_max_concurrent_env_key
      ~toml_key:Env_config_keeper.KeeperPatchWalks.browser_max_concurrent_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Keeper_patch_walk_run.pool" ]
      ~category:Turn
      "Patch walks that open pages in the browser and run at once, beside the others"
  ; shipped_file_setting
      ~range:(int_range ~min:Env_config_keeper.KeeperPatchWalks.value_floor ())
      ~effective:
        (Reader
           (fun () -> display_int (Env_config_keeper.KeeperPatchWalks.answer_retention_days ())))
      ~env_name:Env_config_keeper.KeeperPatchWalks.answer_retention_days_env_key
      ~toml_key:Env_config_keeper.KeeperPatchWalks.answer_retention_days_toml_key
      ~value_kind:(Integer Number_unit.Days)
      ~consumers:[ "Patch walk answer store" ]
      ~category:Turn
      "Days a patch walk's stored answer is kept"
  ; file_setting File_setting.own_board_posts_max (Integer Number_unit.Count) display_int
      ~range:(int_range ~min:0 ~max:1000 ())
      ~consumers:[ "Keeper_world_observation" ]
      ~category:Turn
      "A Keeper's own newest Board posts shown to it each turn; 0 shows none"
  ; file_setting File_setting.fleet_messages_max (Integer Number_unit.Count) display_int
      ~range:(int_range ~min:0 ~max:1000 ())
      ~consumers:[ "Keeper_world_observation" ]
      ~category:Turn
      "Workspace announcements shown to a Keeper each turn; 0 shows none"
  ; file_setting File_setting.own_calls_per_turn (Integer Number_unit.Count) display_int
      ~range:(int_range ~min:File_setting.minimum_own_calls_per_turn ())
      ~consumers:[ "Keeper_unified_prompt" ]
      ~category:Turn
      "Detailed tool calls per recent turn. Preserve the first call, newest refusal and last call."
  ; file_setting File_setting.own_turns_max (Integer Number_unit.Count) display_int
      ~range:(int_range ~min:0 ~max:200 ())
      ~consumers:[ "Keeper_world_observation"; "Keeper_unified_turn" ]
      ~category:Turn
      "Recent turns for the Keeper's own actions and earlier work event deliveries. Zero disables both reads."
  ; file_setting File_setting.checkpoint_save_min_interval_sec (Float Number_unit.Seconds)
      display_file_float
      ~range:(float_range ~min:0.0 ~max:600.0 ())
      ~consumers:[ "Keeper_turn_checkpoint" ]
      ~category:Turn
      "Seconds between two checkpoint saves inside a turn; 0 saves at every step"
  ; file_setting File_setting.redact_account_names Boolean display_bool
      ~consumers:[ "Keeper_tool_execute_redaction"; "Keeper_chat_store_redaction" ]
      ~category:Turn
      "Mask account names found in secret files, as tokens and passwords always are"
  ; file_setting File_setting.approval_wait_sec (Float Number_unit.Seconds) display_file_float
      ~range:(float_range ~min:0.0 ~max:3600.0 ())
      ~consumers:[ "Server_keeper_chat_turn" ]
      ~category:Turn
      "Seconds to wait in chat. At 0, Patchbay queues human reviews in Gate and ordinary chat waits for an answer"
  ; file_setting File_setting.approval_late_window_sec (Float Number_unit.Seconds) display_file_float
      ~range:(float_range ~min:0.0 ())
      ~consumers:[ "Keeper_late_approval" ]
      ~category:Turn
      "Seconds to answer after timeout and again to retry; 0 disables late answers for new timeouts"
  ; file_setting File_setting.judge_max_concurrent (Integer Number_unit.Count) display_int
      ~range:(int_range ~min:1 ~max:16 ())
      ~consumers:[ "Keeper_gate_auto_judge_queue"; "Keeper_gate_auto_judge_worker"; "Keeper_gate_auto_judge_recovery" ]
      ~category:Turn
      "Automatic approval judgements that run at once for one Keeper"
  ; file_setting File_setting.judge_thinking_blocks (Integer Number_unit.Count) display_int
      ~range:(int_range ~min:0 ~max:1000 ())
      ~consumers:[ "Hitl_summary_request" ]
      ~category:Turn
      "A Keeper's newest thinking blocks given to the automatic approval judge; 0 gives none"
  ; file_setting File_setting.judge_stderr_bytes (Integer Number_unit.Bytes) display_int
      ~range:(int_range ~min:0 ~max:65536 ())
      ~consumers:[ "Keeper_gate_authorization" ]
      ~category:Turn
      "Bytes of a refused trial run's error output given to the automatic approval judge"
  ; file_setting File_setting.judge_reads_instructions_and_results Boolean display_bool
      ~consumers:
        [ "Keeper_tools_agent_core_bundle"; "Keeper_gate_causal_context"
        ; "Hitl_summary_flow_prepare"; "Keeper_gate_cable" ]
      ~category:Turn
      "Send instructions, additional tool calls, results and descriptions to the judges' models"
  ; setting
      ~range:
        (float_range
           ~min:Env_config_keeper.KeeperKeepalive.body_timeout_min_sec
           ~max:Env_config_keeper.KeeperKeepalive.body_timeout_max_sec
           ())
      ~effective:
        (Reader
           (fun () ->
              display_float_option
                (Env_config_keeper.KeeperKeepalive.body_timeout_sec_override ())))
      ~env_name:Env_config_keeper.KeeperKeepalive.body_timeout_env_key
      ~exposure:(Toml_only Env_config_keeper.KeeperKeepalive.body_timeout_toml_key)
      ~value_kind:(Float Number_unit.Seconds)
      ~default:Setting_display.Unset
      ~consumers:[ "Keeper_runtime_resolved"; "Runtime_agent_context sync body reader" ]
      ~category:Turn
      "Non-streaming provider response-body deadline"
  ; shipped_file_setting
      ~range:(int_range ~min:10 ~max:1000 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperProactive.stage_timing_ring_size ())))
      ~env_name:Env_config_keeper.KeeperProactive.stage_timing_ring_size_env
      ~toml_key:Env_config_keeper.KeeperProactive.stage_timing_ring_size_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Keeper proactive stage timing" ]
      ~category:Turn
      "Stage timing telemetry ring capacity"
  ; shipped_file_setting
      ~range:(float_range
        ~min:Env_config_keeper.KeeperSupervisor.sweep_interval_min_sec
        ~max:Env_config_keeper.KeeperSupervisor.sweep_interval_max_sec ())
      ~effective:(Reader (fun () -> display_file_float (Env_config_keeper.KeeperSupervisor.sweep_interval_sec ())))
      ~env_name:Env_config_keeper.KeeperSupervisor.sweep_interval_env
      ~toml_key:Env_config_keeper.KeeperSupervisor.sweep_interval_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:[ "Env_config_keeper_supervisor"; "Keeper_supervisor" ]
      ~category:Supervisor
      "Supervisor sweep interval in seconds"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperMetrics.max_file_bytes ())))
      ~env_name:Env_config_keeper.KeeperMetrics.max_file_bytes_env
      ~toml_key:Env_config_keeper.KeeperMetrics.max_file_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Env_config_keeper.KeeperMetrics"; "Keeper_types_support.append_jsonl_line" ]
      ~category:Metrics
      "Auxiliary Keeper JSONL log size before rotation (bytes; 0 disables)"
  ; shipped_file_setting
      ~range:(int_range ~min:Env_config_keeper.KeeperMetrics.max_rotated_files_min ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperMetrics.max_rotated_files ())))
      ~env_name:Env_config_keeper.KeeperMetrics.max_rotated_files_env
      ~toml_key:Env_config_keeper.KeeperMetrics.max_rotated_files_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Env_config_keeper.KeeperMetrics"; "Keeper_types_support.append_jsonl_line" ]
      ~category:Metrics
      "Auxiliary Keeper JSONL log backups retained (0 discards old versions)"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperMetrics.store_max_bytes ())))
      ~env_name:Env_config_keeper.KeeperMetrics.store_max_bytes_env
      ~toml_key:Env_config_keeper.KeeperMetrics.store_max_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Keeper_types_support.keeper_metrics_storage"; "Keeper_metrics_storage" ]
      ~category:Metrics
      "Date-sharded Keeper metric byte target (0 keeps all; oldest completed files pruned)"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:
        (Reader (fun () -> display_int (Env_config_runtime_services.Telemetry.max_bytes ())))
      ~env_name:Env_config_runtime_services.Telemetry.max_bytes_env
      ~toml_key:Env_config_runtime_services.Telemetry.max_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Telemetry_eio.telemetry_max_bytes" ]
      ~category:Metrics
      "Telemetry JSONL byte cap; positive overrides, 0 (or non-positive) disables byte-cap pruning"
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_bool (Env_config_keeper.KeeperMemoryOs.recall_enabled ())))
      ~env_name:Env_config_keeper.KeeperMemoryOs.recall_env_key
      ~toml_key:Env_config_keeper.KeeperMemoryOs.recall_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Env_config_keeper.KeeperMemoryOs"; "Keeper memory recall" ]
      ~category:Memory
      "Include ordinary memory in the initial request. A resumed session can keep unchanged entries."
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperMemoryOs.facts_max_bytes ())))
      ~env_name:Env_config_keeper.KeeperMemoryOs.facts_max_bytes_env_key
      ~toml_key:Env_config_keeper.KeeperMemoryOs.facts_max_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Env_config_keeper.KeeperMemoryOs"; "Keeper memory commits" ]
      ~category:Memory
      "Rendered current facts size in bytes that triggers a Keeper memory molt"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperMemoryOs.read_max_turns ())))
      ~env_name:Env_config_keeper.KeeperMemoryOs.read_max_turns_env_key
      ~toml_key:Env_config_keeper.KeeperMemoryOs.read_max_turns_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Env_config_keeper.KeeperMemoryOs"; "Librarian questions" ]
      ~category:Memory
      "Most unread turns one Librarian question carries; the rest are asked right after"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperMemoryOs.digest_max_bytes ())))
      ~env_name:Env_config_keeper.KeeperMemoryOs.digest_max_bytes_env_key
      ~toml_key:Env_config_keeper.KeeperMemoryOs.digest_max_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Env_config_keeper.KeeperMemoryOs"; "Keeper_memory_digest" ]
      ~category:Memory
      "Byte target for the ordinary memory digest. Search can find omitted facts when available."
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_bool (Env_config_keeper.KeeperWikiContents.enabled ())))
      ~env_name:Env_config_keeper.KeeperWikiContents.enabled_env_key
      ~toml_key:Env_config_keeper.KeeperWikiContents.enabled_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Keeper_wiki_contents" ]
      ~category:Turn
      "Include the wiki page count and valid names when the Keeper can use the wiki reader. Without it, show only the count."
  ; shipped_file_setting
      ~effective:
        (Reader
           (fun () ->
              (match Env_config_keeper.KeeperMemoryOs.librarian_config_state () with
              | Env_config_keeper.KeeperMemoryOs.Enabled -> display_bool true
              | Env_config_keeper.KeeperMemoryOs.Disabled -> display_bool false
              | Env_config_keeper.KeeperMemoryOs.Invalid ->
                raise
                  (Env_config_core.Config_error
                     (Env_config_keeper.KeeperMemoryOs.librarian_env_key
                      ^ " is malformed")))))
      ~env_name:Env_config_keeper.KeeperMemoryOs.librarian_env_key
      ~toml_key:Env_config_keeper.KeeperMemoryOs.librarian_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Env_config_keeper.KeeperMemoryOs"; "Keeper memory librarian" ]
      ~category:Memory
      "After restart, extract memories from completed turns. Turning this off keeps existing memories and conversations. Re-enabling resumes from the last read."
  ; shipped_file_setting
      ~range:(int_range ~min:1 ~max:10485760 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperVision.max_image_bytes ())))
      ~env_name:Env_config_keeper.KeeperVision.max_image_bytes_env
      ~toml_key:Env_config_keeper.KeeperVision.max_image_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Keeper vision tool" ]
      ~category:Media
      "Maximum image bytes accepted by the vision tool"
  ; shipped_file_setting
      ~range:(int_range ~min:4096 ~max:131072 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperVision.max_output_tokens ())))
      ~env_name:Env_config_keeper.KeeperVision.max_output_tokens_env
      ~toml_key:Env_config_keeper.KeeperVision.max_output_tokens_toml_key
      ~value_kind:(Integer Number_unit.Tokens)
      ~consumers:[ "Keeper vision tool" ]
      ~category:Media
      "Output-token budget for the vision tool, shared by reasoning and answer"
  ; shipped_file_setting
      ~range:(float_range ~min:0.0 ~max:5.0 ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float (Env_config_keeper.KeeperVision.candidate_backoff_base_sec ())))
      ~env_name:Env_config_keeper.KeeperVision.candidate_backoff_base_sec_env
      ~toml_key:Env_config_keeper.KeeperVision.candidate_backoff_base_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Keeper vision runtime failover" ]
      ~category:Media
      "Base delay between vision runtime candidates"
  ; shipped_file_setting
      ~range:(float_range ~min:0.0 ~max:30.0 ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float (Env_config_keeper.KeeperVision.candidate_backoff_max_sec ())))
      ~env_name:Env_config_keeper.KeeperVision.candidate_backoff_max_sec_env
      ~toml_key:Env_config_keeper.KeeperVision.candidate_backoff_max_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Keeper vision runtime failover" ]
      ~category:Media
      "Maximum delay between vision runtime candidates"
  ; shipped_file_setting
      ~range:(int_range ~min:256 ~max:8192 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperVision.max_dimension ())))
      ~env_name:Env_config_keeper.KeeperVision.max_dimension_env
      ~toml_key:Env_config_keeper.KeeperVision.max_dimension_toml_key
      ~value_kind:(Integer Number_unit.Pixels)
      ~consumers:[ "Keeper_vision_downscale" ]
      ~category:Media
      "Maximum image dimension (longest edge) sent to vision models before downscaling"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ~max:52428800 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperGeneratedMedia.max_bytes ())))
      ~env_name:Env_config_keeper.KeeperGeneratedMedia.max_bytes_env
      ~toml_key:Env_config_keeper.KeeperGeneratedMedia.max_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Keeper generated-media store (Attachment_store)" ]
      ~category:Media
      "Maximum bytes accepted for one generated-media artifact"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ~max:268435456 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperPeerArtifact.max_bytes ())))
      ~env_name:Env_config_keeper.KeeperPeerArtifact.max_bytes_env
      ~toml_key:Env_config_keeper.KeeperPeerArtifact.max_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Keeper peer artifact export" ]
      ~category:Media
      "Maximum bytes a Keeper may hand to a peer as one exported artifact"
  ; shipped_file_setting
      ~range:(int_range ~min:16777216 ~max:2147483648 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperResultFilter.memory_bytes ())))
      ~env_name:Env_config_keeper.KeeperResultFilter.memory_bytes_env
      ~toml_key:Env_config_keeper.KeeperResultFilter.memory_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "keeper_artifact_read filter" ]
      ~category:Media
      "Memory one stored-result filter run may use"
  ; shipped_file_setting
      ~range:(int_range ~min:1000000 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperResultFilter.fuel ())))
      ~env_name:Env_config_keeper.KeeperResultFilter.fuel_env
      ~toml_key:Env_config_keeper.KeeperResultFilter.fuel_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "keeper_artifact_read filter" ]
      ~category:Media
      "WebAssembly instructions one stored-result filter run may execute"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ~max:256 ())
      ~effective:(Reader (fun () -> display_int (Env_config_keeper.KeeperResultFilter.concurrent ())))
      ~env_name:Env_config_keeper.KeeperResultFilter.concurrent_env
      ~toml_key:Env_config_keeper.KeeperResultFilter.concurrent_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "keeper_artifact_read filter" ]
      ~category:Media
      "Stored-result filter runs side by side; a further call waits"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:(Reader (fun () -> display_int (Env_config_runtime.Attachments.max_bytes ())))
      ~env_name:Env_config_runtime.Attachments.max_bytes_env
      ~toml_key:Env_config_runtime.Attachments.max_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Attachment_store.max_bytes" ]
      ~category:Media
      "Maximum non-video attachment payload size in bytes"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:(Reader (fun () -> display_int (Env_config_runtime.Attachments.max_video_bytes ())))
      ~env_name:Env_config_runtime.Attachments.max_video_bytes_env
      ~toml_key:Env_config_runtime.Attachments.max_video_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Attachment_store.max_video_bytes" ]
      ~category:Media
      "Maximum video attachment payload size in bytes"
  ; oauth_setting ~meaning:Keeper_oauth.validate_name Keeper_oauth.registration_name String display_text
      "Default name for dynamic OAuth registration when a service declares none"
  ; oauth_setting ~meaning:Keeper_oauth.validate_callback_path Keeper_oauth.callback_path String display_text
      "Path where Keeper OAuth receives the browser redirect after consent"
  ; (* The browser schedules the status read with a signed 32-bit millisecond delay. *)
    oauth_setting ~range:(int_range ~min:1 ~max:(Int32.to_int Int32.max_int / 1000) ())
      Keeper_oauth.login_window_sec (Integer Number_unit.Seconds) display_int
      "Seconds a Keeper OAuth login can wait for consent"
  ; oauth_setting ~range:(float_range ~min:1.0 ~max:120.0 ())
      ~consumers:[ "Server_keeper_oauth"; "Server_keeper_oauth_http"; "Keeper_identity_tools" ]
      Keeper_oauth.request_timeout_sec (Float Number_unit.Seconds) display_file_float
      "Seconds each Keeper OAuth HTTP request (discovery, registration, token exchange) may wait"
  ; oauth_setting ~meaning:Keeper_oauth.validate_user_agent_product
      ~consumers:[ "Server_keeper_oauth"; "Server_keeper_oauth_http"; "Keeper_identity_tools" ]
      Keeper_oauth.user_agent_product String display_text
      "HTTP User-Agent product token sent on Keeper OAuth requests"
  ; oauth_setting Keeper_oauth.cimd_enabled Boolean display_bool
      "Publish and use the OAuth client metadata document on public HTTPS installations"
  ; oauth_setting ~meaning:Keeper_oauth.validate_name Keeper_oauth.cimd_name String display_text
      "Client name in the public OAuth metadata document"
  ; oauth_setting ~meaning:Keeper_oauth.validate_cimd_path Keeper_oauth.cimd_path String display_text
      "Path of the public OAuth client metadata document"
  ; oauth_setting Keeper_oauth.cimd_loopback Boolean display_bool
      "Include the local HTTP listener's loopback callbacks in the public document"
  ; shipped_file_setting
      ~meaning:Env_config_runtime.Mcp_client_config.validate_name
      ~effective:
        (Reader
           (fun () -> display_text (Env_config_runtime.Mcp_client_config.client_name.read ())))
      ~env_name:Env_config_runtime.Mcp_client_config.client_name.store_name
      ~toml_key:Env_config_runtime.Mcp_client_config.client_name.toml_key
      ~value_kind:String
      ~consumers:
        [ "Keeper_identity_tools"
        ; "Tool_misc_web_search"
        ; "Lane_addon_worker_protocol"
        ; "Keeper_media_reading_producer"
        ]
      ~category:Transport
      "Client name sent in outbound MCP initialize clientInfo and stateless _meta"
  ; shipped_file_setting
      ~meaning:Env_config_runtime.Mcp_client_config.validate_name
      ~effective:
        (Reader
           (fun () -> display_text (Env_config_runtime.Mcp_client_config.client_title.read ())))
      ~env_name:Env_config_runtime.Mcp_client_config.client_title.store_name
      ~toml_key:Env_config_runtime.Mcp_client_config.client_title.toml_key
      ~value_kind:String
      ~consumers:[ "Keeper_identity_tools"; "Tool_misc_web_search" ]
      ~category:Transport
      "Display title sent in outbound MCP initialize clientInfo and stateless _meta"
  ; shipped_file_setting
      ~meaning:Env_config_runtime.Mcp_client_config.validate_user_agent_product
      ~effective:
        (Reader
           (fun () ->
              display_text (Env_config_runtime.Mcp_client_config.user_agent_product.read ())))
      ~env_name:Env_config_runtime.Mcp_client_config.user_agent_product.store_name
      ~toml_key:Env_config_runtime.Mcp_client_config.user_agent_product.toml_key
      ~value_kind:String
      ~consumers:[ "Keeper_identity_tools"; "Tool_misc_web_search" ]
      ~category:Transport
      "HTTP User-Agent product token sent on outbound MCP HTTP requests"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:(Reader (fun () -> display_file_float (Env_config_slack.ping_interval_sec ())))
      ~env_name:Env_config_slack.ping_interval_store_name
      ~toml_key:Env_config_slack.ping_interval_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:[ "Slack_socket_client Socket Mode connections" ]
      ~category:Transport
      "Seconds between WebSocket Pings on each Slack Socket Mode connection; a ping interval with no frame from Slack reconnects"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:(Reader (fun () -> display_file_float (Env_config_slack.reconnect_first_wait_sec ())))
      ~env_name:Env_config_slack.reconnect_first_wait_store_name
      ~toml_key:Env_config_slack.reconnect_first_wait_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Slack_socket_client Socket Mode reconnects"
        ; "Server_slack_open_call calls tried again while a Slack app opens"
        ]
      ~category:Transport
      "Seconds before a Slack Socket Mode connection is opened again the first time; each wait after that doubles"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:(Reader (fun () -> display_file_float (Env_config_slack.reconnect_max_wait_sec ())))
      ~env_name:Env_config_slack.reconnect_max_wait_store_name
      ~toml_key:Env_config_slack.reconnect_max_wait_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Slack_socket_client Socket Mode reconnects"
        ; "Server_slack_open_call calls tried again while a Slack app opens"
        ]
      ~category:Transport
      "Seconds the longest wait before a Slack Socket Mode connection is opened again may be; a reconnect's random spread can stretch one wait to 125% of this"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:(Reader (fun () -> display_file_float (Env_config_slack.download_deadline_sec ())))
      ~env_name:Env_config_slack.download_deadline_store_name
      ~toml_key:Env_config_slack.download_deadline_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Keeper_slack_inbound_files files of an inbound Slack message" ]
      ~category:Transport
      "Seconds all the files of one inbound Slack message may take to be described and downloaded"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:(Reader (fun () -> display_file_float (Env_config_slack.upload_timeout_sec ())))
      ~env_name:Env_config_slack.upload_timeout_store_name
      ~toml_key:Env_config_slack.upload_timeout_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Keeper_chat_slack files of a Keeper's reply"
        ; "Keeper_surface_post_send files a Keeper posts to Slack"
        ]
      ~category:Transport
      "Seconds each request of a Slack file upload may take"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:(Reader (fun () -> display_file_float (Env_config_discord.download_deadline_sec ())))
      ~env_name:Env_config_discord.download_deadline_store_name
      ~toml_key:Env_config_discord.download_deadline_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Keeper_discord_inbound_media files of an inbound Discord message" ]
      ~category:Transport
      "Seconds all the files of one inbound Discord message may take to be found and downloaded"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:(Reader (fun () -> display_file_float (Env_config_discord.upload_timeout_sec ())))
      ~env_name:Env_config_discord.upload_timeout_store_name
      ~toml_key:Env_config_discord.upload_timeout_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Discord_rest_client files and voice messages in replies and approved posts" ]
      ~category:Transport
      "Seconds each Discord file or voice message request may take"
  ; shipped_file_setting
      (* Slack sends an event again when no acknowledgement comes in 3 s. *)
      ~range:(float_above ~max:3.0 0.0)
      ~effective:(Reader (fun () -> display_file_float (Env_config_slack.read_before_ack_sec ())))
      ~env_name:Env_config_slack.read_before_ack_store_name
      ~toml_key:Env_config_slack.read_before_ack_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Server_slack_names"; "Server_slack_reaction_intake" ]
      ~category:Transport
      "Seconds shared by Slack reads before acknowledging one message or reaction"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:(Reader (fun () -> display_file_float (Env_config_slack.user_info_ttl_sec ())))
      ~env_name:Env_config_slack.user_info_ttl_store_name
      ~toml_key:Env_config_slack.user_info_ttl_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Server_slack_in_process_gateway users.info answers, one cache per Slack app" ]
      ~category:Transport
      "Seconds a Slack users.info answer (name, workspace, bot flag) is reused before it is asked again"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:
        (Reader (fun () -> display_file_float (Env_config_slack.user_info_failure_ttl_sec ())))
      ~env_name:Env_config_slack.user_info_failure_ttl_store_name
      ~toml_key:Env_config_slack.user_info_failure_ttl_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Server_slack_in_process_gateway users.info answers, one cache per Slack app" ]
      ~category:Transport
      "Seconds a failed Slack users.info answer is kept; names in text and mentions are not asked for again until then"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ~max:0x7fffffff ())
      ~effective:(Reader (fun () -> display_int (Env_config_slack.context_max_entries ())))
      ~env_name:Env_config_slack.context_max_entries_store_name
      ~toml_key:Env_config_slack.context_max_entries_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Server_slack_in_process_gateway viewing contexts of every Slack app" ]
      ~category:Transport
      "How many Slack viewing contexts are kept for all apps together; past this the one used longest ago is dropped"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ~max:0x7fffffff ())
      ~effective:(Reader (fun () -> display_int (H2_response_limits.max_concurrent_streams ())))
      ~env_name:"MASC_H2_MAX_CONCURRENT_STREAMS"
      ~toml_key:H2_response_limits.max_concurrent_streams_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:["Server_bootstrap_http H2 and Auto listeners"]
      ~category:Transport
      "Maximum peer request streams per H2 connection"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ~max:max_int ())
      ~effective:(Reader (fun () -> display_int (H2_response_limits.max_pending_bytes ())))
      ~env_name:"MASC_H2_MAX_PENDING_RESPONSE_BYTES"
      ~toml_key:H2_response_limits.max_pending_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:["Http_h2_response_ledger listener payload admission"]
      ~category:Transport
      "Maximum retained application response payload bytes across one listener"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ~max:H2_response_limits.max_settings_value ())
      ~effective:(Reader (fun () -> display_int (H2_response_limits.initial_window_size ())))
      ~env_name:"MASC_H2_INITIAL_WINDOW_SIZE"
      ~toml_key:H2_response_limits.initial_window_size_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:["Server_bootstrap_http H2, Auto and HTTPS listeners"]
      ~category:Transport
      "Flow-control window each H2 stream starts with, in bytes"
  ; shipped_file_setting
      ~range:
        (int_range
           ~min:Env_config_runtime.Transport.h1_read_buffer_size_min
           ~max:Env_config_runtime.Transport.h1_read_buffer_size_max
           ())
      ~effective:(Reader (fun () -> display_int (Env_config_runtime.Transport.h1_read_buffer_size ())))
      ~env_name:Env_config_runtime.Transport.h1_read_buffer_size_name
      ~toml_key:Env_config_runtime.Transport.h1_read_buffer_size_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:["Server_bootstrap_http HTTP/1.1 connections on the H1, Auto and HTTPS listeners"]
      ~category:Transport
      "Bytes an HTTP/1.1 connection reads a request into; the request line and each header line must fit"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ~max:Env_config_runtime.Transport.https_port_max ())
      ~effective:
        (Reader
           (fun () ->
              (match Env_config_runtime.Transport.https_port () with
               | Some port -> display_int port
               | None -> display_int 0)))
      ~env_name:Env_config_runtime.Transport.https_port_name
      ~toml_key:Env_config_runtime.Transport.https_port_toml_key
      ~value_kind:(Integer Number_unit.Plain)
      ~consumers:["Server_bootstrap_http TLS listener"]
      ~category:Transport
      "HTTPS listener port (TLS 1.3, ALPN h2 and http/1.1); 0 turns the listener off"
  ; setting
      ~effective:
        (Reader
           (fun () -> display_string_option (Env_config_runtime.Transport.tls_cert_file ())))
      ~env_name:"MASC_TLS_CERT_FILE"
      ~exposure:(Toml_only "transport.tls_cert_file")
      ~value_kind:String
      ~default:Setting_display.Unset
      ~consumers:["Server_tls_material"]
      ~category:Transport
      "PEM certificate chain for the HTTPS listener; unset, a self-signed pair under <base-path>/.masc/tls is used"
  ; setting
      ~effective:
        (Reader
           (fun () -> display_string_option (Env_config_runtime.Transport.tls_key_file ())))
      ~env_name:"MASC_TLS_KEY_FILE"
      ~exposure:(Toml_only "transport.tls_key_file")
      ~value_kind:String
      ~default:Setting_display.Unset
      ~consumers:["Server_tls_material"]
      ~category:Transport
      "PEM private key for transport.tls_cert_file; set both or neither"
  ; (* The address people open is a property of the workspace: two servers
       started from one shell on two base paths have two addresses, and one
       exported variable can name only one of them. The file of each base path
       names its own; the variable stays a per-launch override. *)
    setting
      ~meaning:(fun text ->
        Result.map (fun (_ : Public_base_url.t) -> ()) (Public_base_url.parse text))
      ~effective:
        (Reader
           (fun () ->
              Env_config_core.masc_http_base_url_opt ()
              |> Option.map (fun (base : Public_base_url.t) -> base.text)
              |> display_string_option))
      ~env_name:Env_config_core.http_base_url_name
      ~exposure:(Toml_only Env_config_core.http_base_url_toml_key)
      ~value_kind:String
      ~default:Setting_display.Derived
      ~consumers:
        [ "Server_bootstrap_http listener config"
        ; "Server_accounts login client preflight"
        ; "Server_request_authority trust policy"
        ; "Masc_cli_auth invitation link"
        ]
      ~category:Transport
      "Public http(s) origin people open for this workspace; unset, the address the listener binds"
  ; shipped_setting
      ~meaning:(fun text ->
        match Http_origin.parse_csv text with
        | Ok _ -> Ok ()
        | Error (`Malformed _) ->
          Error "expected comma-separated serialized HTTP(S) origins with no paths")
      ~effective:
        (Reader (fun () -> display_text (Env_config_runtime.Transport.dev_mutation_origins ())))
      ~env_name:Env_config_runtime.Transport.dev_mutation_origins_env
      ~toml_key:Env_config_runtime.Transport.dev_mutation_origins_toml_key
      ~value_kind:String
      ~consumers:[ "Server_auth_config.read_env" ]
      ~category:Transport
      "Comma-separated origins of local dev servers, such as the dashboard's Vite server, that may send writes; blank allows none"
  ; (* Judged as [Env_config_core.masc_host_opt] reads it: trimmed, with
       blank meaning unset. A server takes its bind address before the
       workspace's file is applied, so [Server_bootstrap_http.resolve_host]
       reads the key itself; this row is what lets the file hold it. *)
    shipped_setting
      ~meaning:(fun text ->
        match String.trim text with
        | "" -> Ok ()
        | host ->
          (match Ipaddr.of_string host with
           | Ok (_ : Ipaddr.t) -> Ok ()
           | Error (`Msg (_ : string)) ->
             Error
               "expected an IPv4 or IPv6 address such as 127.0.0.1 or ::1; a \
                name such as localhost is not resolved"))
      ~effective:(Reader (fun () -> display_text (Env_config_runtime.Transport.host ())))
      ~env_name:Env_config_core.host_env_key
      ~toml_key:Env_config_runtime.Transport.host_toml_key
      ~value_kind:String
      ~consumers:
        [ "Server_bootstrap_http.resolve_host"; "Server_keeper_oauth loopback redirect" ]
      ~category:Transport
      "Address the HTTP server binds when --host is not given"
  ; shipped_file_setting
      ~range:(float_range ~min:0.0 ())
      ~effective:
        (Reader (fun () -> display_file_float (Env_config_runtime.Rate_bucket.rate ())))
      ~env_name:Env_config_runtime.Rate_bucket.rate_env
      ~toml_key:Env_config_runtime.Rate_bucket.rate_toml_key
      ~value_kind:(Float Number_unit.Per_second)
      ~consumers:[ "Rate_limit.create_of_config" ]
      ~category:Transport
      "Requests per second one client address may send"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:(Reader (fun () -> display_int (Env_config_runtime.Rate_bucket.burst ())))
      ~env_name:Env_config_runtime.Rate_bucket.burst_env
      ~toml_key:Env_config_runtime.Rate_bucket.burst_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Rate_limit.create_of_config" ]
      ~category:Transport
      "Burst capacity of one client address's bucket"
  ; shipped_file_setting
      ~range:(float_range ~min:0.0 ())
      ~effective:
        (Reader (fun () -> display_file_float (Env_config_runtime.Rate_bucket.agent_rate ())))
      ~env_name:Env_config_runtime.Rate_bucket.agent_rate_env
      ~toml_key:Env_config_runtime.Rate_bucket.agent_rate_toml_key
      ~value_kind:(Float Number_unit.Per_second)
      ~consumers:[ "Rate_limit.create_agent_of_config" ]
      ~category:Transport
      "Requests per second one resolved agent or token may send"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:
        (Reader (fun () -> display_int (Env_config_runtime.Rate_bucket.agent_burst ())))
      ~env_name:Env_config_runtime.Rate_bucket.agent_burst_env
      ~toml_key:Env_config_runtime.Rate_bucket.agent_burst_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Rate_limit.create_agent_of_config" ]
      ~category:Transport
      "Burst capacity of one resolved agent's or token's bucket"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime_services.RateLimit.cleanup_interval_seconds ())))
      ~env_name:Env_config_runtime_services.RateLimit.cleanup_interval_env
      ~toml_key:Env_config_runtime_services.RateLimit.cleanup_interval_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:[ "Rate_limit.start_global_cleanup_loop" ]
      ~category:Transport
      "Seconds between the passes that drop stale rate limit buckets"
  ; shipped_file_setting
      ~range:(float_range ~min:0.0 ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime_services.RateLimit.entry_max_age_seconds ())))
      ~env_name:Env_config_runtime_services.RateLimit.entry_max_age_env
      ~toml_key:Env_config_runtime_services.RateLimit.entry_max_age_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Rate_limit.start_global_cleanup_loop" ]
      ~category:Transport
      "Seconds a rate limit bucket may sit unused before a pass drops it"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:
        (Reader
           (fun () ->
              display_int (Env_config_runtime_services.Maintenance.jsonl_retention_days ())))
      ~env_name:Env_config_runtime_services.Maintenance.jsonl_retention_days_env
      ~toml_key:Env_config_runtime_services.Maintenance.jsonl_retention_days_toml_key
      ~value_kind:(Integer Number_unit.Days)
      ~consumers:
        [ "Server_runtime_startup_maintenance.prune_jsonl_at_resolved_window"
        ; "Server_runtime_startup_maintenance.startup_sweep_orphan_hygiene"
        ; "Tool_metrics_persist.hydrate"
        ; "Keeper_chat_failure_projection.persist_all"
        ; "Keeper_chat_failure_projection.retry_all"
        ; "Server_tool_blob_sweep.start"
        ]
      ~category:Maintenance
      "Days of dated JSONL day files kept under .masc, and of tool results that no record \
       names and nothing uses"
  ; shipped_file_setting
      ~range:(float_range ~min:1.0 ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime_services.Timeouts.maintenance_pulse_interval_sec ())))
      ~env_name:Env_config_runtime_services.Timeouts.maintenance_pulse_interval_env
      ~toml_key:Env_config_runtime_services.Timeouts.maintenance_pulse_interval_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:
        [ "Completion_authority_agent"
        ; "Goal_criterion_agent"
        ; "Goal_verification_agent"
        ; "Keeper_board_attention_worker"
        ; "Lane_addon_configuration_pass"
        ; "Lane_addon_fleet_broadcast"
        ; "Server_keeper_build_maintenance"
        ; "Server_keeper_volume_maintenance"
        ; "Server_sandbox_volume_gc_report"
        ; "Server_telegram_in_process_gateway"
        ]
      ~category:Maintenance
      "Seconds between maintenance pulses"
  ; shipped_file_setting
      ~range:
        (float_range ~min:Env_config_runtime_services.Timeouts.repo_sync_interval_min_sec ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime_services.Timeouts.repo_sync_interval_sec ())))
      ~env_name:Env_config_runtime_services.Timeouts.repo_sync_interval_env
      ~toml_key:Env_config_runtime_services.Timeouts.repo_sync_interval_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:[ "Server_repo_sync_loop" ]
      ~category:Maintenance
      "Seconds between two passes that sync the auto_sync repositories whose own interval has passed"
  ; shipped_file_setting
      ~range:(float_range ~min:1.0 ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime_services.ScheduleRunner.interval_sec_live ())))
      ~env_name:Env_config_runtime_services.ScheduleRunner.interval_env
      ~toml_key:Env_config_runtime_services.ScheduleRunner.interval_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:
        [ "Env_config_runtime_services.ScheduleRunner"
        ; "Server_schedule_runner_policy"
        ; "Tool_schedule"
        ]
      ~category:Maintenance
      "Schedule runner due-row poll interval (seconds, floor 1.0); stale_after is derived as interval x4"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:
        (Reader
           (fun () ->
              match Env_config_runtime_services.Maintenance.runtime_manifest_retention_days () with
              | Env_config_core.Retain_forever -> display_int 0
              | Env_config_core.Prune_after_days days -> display_int days))
      ~env_name:Env_config_runtime_services.Maintenance.runtime_manifest_retention_days_env
      ~toml_key:Env_config_runtime_services.Maintenance.runtime_manifest_retention_days_toml_key
      ~value_kind:(Integer Number_unit.Days)
      ~consumers:[ "Keeper_runtime_manifest_housekeeping.retention_days" ]
      ~category:Maintenance
      "Days of Keeper runtime manifest JSONL trace files kept; 0 keeps all forever"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:
        (Reader
           (fun () ->
              display_int
                (Env_config_runtime_services.Maintenance.terminal_schedule_retention_days ())))
      ~applies:On_save
      ~env_name:Env_config_runtime_services.Maintenance.terminal_schedule_retention_days_env
      ~toml_key:Env_config_runtime_services.Maintenance.terminal_schedule_retention_days_toml_key
      ~value_kind:(Integer Number_unit.Days)
      ~consumers:[ "Server_schedule_runner_loop" ]
      ~category:Maintenance
      "Days a finished schedule stays in the ledger after the wake that ended it"
  ; file_setting File_setting.task_archive_retention_days (Integer Number_unit.Days) display_int
      ~range:(int_range ~min:1 ~max:365 ())
      ~consumers:[ "Server_bootstrap_maintenance" ]
      ~category:Maintenance
      "Days a finished task stays in the live backlog before it moves to the archive"
  ; file_setting File_setting.checkpoint_history_retained (Integer Number_unit.Count) display_int
      ~range:(int_range ~min:0 ~max:12 ())
      ~consumers:[ "Keeper_turn_checkpoint"; "Keeper_context_core"; "Keeper_official_client_host" ]
      ~category:Maintenance
      "Past checkpoints of a session kept beside the current one; 0 keeps none"
  ; file_setting File_setting.completion_review_retention_days (Integer Number_unit.Days) display_int
      ~range:(int_range ~min:1 ())
      ~applies:After_restart
      ~consumers:[ "Server_runtime_startup_maintenance" ]
      ~category:Maintenance
      "Days the record of a completion review stays after its verdict reached the Task"
  ; file_setting File_setting.webhook_retention_days (Integer Number_unit.Days) display_int
      ~range:(int_range ~min:1 ())
      ~consumers:[ "Server_retention" ]
      ~category:Maintenance
      "Days a received webhook stays in the inbox"
  ; file_setting File_setting.cleanup_interval_sec (Float Number_unit.Seconds) display_file_float
      ~range:(float_above 0.0)
      ~consumers:[ "Server_keeper_build_maintenance" ]
      ~category:Sandbox
      "Seconds between two passes that remove old build and remote work folders"
  ; file_setting File_setting.cleanup_builds Boolean display_bool
      ~consumers:[ "Keeper_cleanup_attempt" ]
      ~category:Sandbox
      "Remove unused Dune build folders inside a resting Keeper's microVM"
  ; file_setting File_setting.cleanup_builds_retention_sec (Float Number_unit.Seconds)
      display_file_float
      ~range:(float_above 0.0)
      ~consumers:[ "Keeper_cleanup_attempt" ]
      ~category:Sandbox
      "Seconds a build folder may go unchanged before it is removed"
  ; file_setting File_setting.cleanup_remote Boolean display_bool
      ~consumers:[ "Keeper_cleanup_attempt" ]
      ~category:Sandbox
      "Remove untouched entries under a remote_ssh Keeper's work root"
  ; file_setting File_setting.cleanup_remote_retention_sec (Float Number_unit.Seconds)
      display_file_float
      ~range:(float_above 0.0)
      ~consumers:[ "Keeper_cleanup_attempt" ]
      ~category:Sandbox
      "Seconds every file of an entry may go unchanged before the entry is removed"
  ; file_setting File_setting.cleanup_remote_timeout_sec (Float Number_unit.Seconds)
      display_file_float
      ~range:(float_above 0.0)
      ~consumers:[ "Keeper_cleanup_attempt" ]
      ~category:Sandbox
      "Seconds one Keeper's cleanup may run on its remote endpoint"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:
        (Reader
           (fun () -> display_int (Env_config_runtime_services.RateLimit.max_entries ())))
      ~env_name:Env_config_runtime_services.RateLimit.max_entries_env
      ~toml_key:Env_config_runtime_services.RateLimit.max_entries_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Rate_limit.create" ]
      ~category:Transport
      "Rate limit buckets one limiter holds at most"
  ; shipped_file_setting
      ~range:(float_range ~min:0.0 ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime_services.RateLimit.full_entry_max_age_seconds ())))
      ~env_name:Env_config_runtime_services.RateLimit.full_entry_max_age_env
      ~toml_key:Env_config_runtime_services.RateLimit.full_entry_max_age_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Rate_limit.create" ]
      ~category:Transport
      "Seconds a rate limit bucket may sit unused before a full table drops it"
  ; shipped_file_setting
      ~range:(int_range ~min:10 ~max:1024 ())
      ~effective:
        (Reader (fun () -> display_int (Env_config_runtime.Tools.list_page_size ())))
      ~env_name:Env_config_runtime.Tools.list_page_size_env
      ~toml_key:Env_config_runtime.Tools.list_page_size_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Mcp_server_eio_tool_profile.page_items_with_cursor" ]
      ~category:Transport
      "Items one MCP list page holds: tools, resources, resource templates, prompts"
  ; shipped_file_setting
      ~range:(int_range ())
      ~effective:
        (Reader
           (fun () ->
              display_int
                (Env_config_runtime.Sse_connect_guard.Re_read.connect_max_in_window ())))
      ~env_name:(Env_setting.Int_knob.env_name Env_setting.Int_knob.Sse_connect_max_in_window)
      ~toml_key:(Env_setting.Int_knob.toml_key Env_setting.Int_knob.Sse_connect_max_in_window)
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Env_config_runtime.Sse_connect_guard"; "Server_mcp_transport_http_conn" ]
      ~category:Transport
      "SSE reconnects admitted inside one window; <= 0 disables the window limit"
  ; shipped_file_setting
      ~range:(float_range ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime.Sse_connect_guard.Re_read.reconnect_min_interval_seconds ())))
      ~env_name:
        (Env_setting.Float_knob.env_name Env_setting.Float_knob.Sse_reconnect_min_interval_s)
      ~toml_key:
        (Env_setting.Float_knob.toml_key Env_setting.Float_knob.Sse_reconnect_min_interval_s)
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Env_config_runtime.Sse_connect_guard"; "Server_mcp_transport_http_conn" ]
      ~category:Transport
      "Minimum interval between SSE reconnects for one session; <= 0 disables the cooldown"
  ; shipped_file_setting
      ~range:(float_range ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime.Sse_connect_guard.Re_read.connect_window_seconds ())))
      ~env_name:(Env_setting.Float_knob.env_name Env_setting.Float_knob.Sse_connect_window_s)
      ~toml_key:(Env_setting.Float_knob.toml_key Env_setting.Float_knob.Sse_connect_window_s)
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Env_config_runtime.Sse_connect_guard"; "Server_mcp_transport_http_conn" ]
      ~category:Transport
      "Sliding window over which SSE reconnects are counted; <= 0 disables the window limit"
  ; shipped_file_setting
      ~range:(int_range ~min:Env_config_runtime.Transport.tcp_listen_backlog_min ())
      ~effective:(Reader (fun () -> display_int (Env_config_runtime.Transport.tcp_listen_backlog ())))
      ~env_name:(Env_setting.Int_knob.env_name Env_setting.Int_knob.Tcp_listen_backlog)
      ~toml_key:(Env_setting.Int_knob.toml_key Env_setting.Int_knob.Tcp_listen_backlog)
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Env_config_runtime.Transport"; "Http_server_eio.make_config" ]
      ~category:Transport
      "TCP listen backlog, at least 1"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:
        (Reader
           (fun () ->
              display_int
                (max 1 (Env_setting.Int_knob.get Env_setting.Int_knob.Channel_gate_max_content_bytes))))
      ~env_name:(Env_setting.Int_knob.env_name Env_setting.Int_knob.Channel_gate_max_content_bytes)
      ~toml_key:(Env_setting.Int_knob.toml_key Env_setting.Int_knob.Channel_gate_max_content_bytes)
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Channel_gate.max_content_length" ]
      ~category:Transport
      "Largest inbound connector message in bytes; floored at 1"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:
        (Reader (fun () ->
           display_file_float (Env_config_runtime.Transport.connector_preview_interval_sec ())))
      ~env_name:Env_config_runtime.Transport.connector_preview_interval_store_name
      ~toml_key:Env_config_runtime.Transport.connector_preview_interval_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:[ "Keeper_chat_discord"; "Keeper_chat_slack" ]
      ~category:Transport
      "Seconds between coalesced message previews on Slack and Discord"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:
        (Reader (fun () ->
           display_file_float (Env_config_runtime.Transport.mcp_task_after_sec ())))
      ~env_name:Env_config_runtime.Transport.mcp_task_after_store_name
      ~toml_key:Env_config_runtime.Transport.mcp_task_after_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Mcp_server_eio_protocol.run_tool_call" ]
      ~category:Transport
      "Seconds a tools/call may run before a client that supports MCP tasks gets a taskId"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:(Reader (fun () -> display_int (Env_config_runtime.Transport.max_body_bytes ())))
      ~env_name:Env_config_runtime.Transport.max_body_bytes_env
      ~toml_key:Env_config_runtime.Transport.max_body_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Http_server_eio.Request.max_body_bytes"; "Http_reqd.read_body" ]
      ~category:Transport
      "Maximum HTTP request body size in bytes"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:
        (Reader (fun () -> display_int (Env_config_runtime.Transport.ws_max_inbound_frame_bytes ())))
      ~env_name:Env_config_runtime.Transport.ws_max_inbound_frame_bytes_env
      ~toml_key:Env_config_runtime.Transport.ws_max_inbound_frame_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Server_websocket_upgrade.max_inbound_frame_bytes" ]
      ~category:Transport
      "Maximum inbound WebSocket frame payload size accepted before close code 1009; 0 disables"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:
        (Reader
           (fun () -> display_int (Env_config_runtime.Transport.ws_max_inbound_message_bytes ())))
      ~env_name:Env_config_runtime.Transport.ws_max_inbound_message_bytes_env
      ~toml_key:Env_config_runtime.Transport.ws_max_inbound_message_bytes_toml_key
      ~value_kind:(Integer Number_unit.Bytes)
      ~consumers:[ "Server_websocket_upgrade.max_inbound_message_bytes" ]
      ~category:Transport
      "Maximum accumulated inbound WebSocket message payload size across fragments before close code 1009; 0 disables"
  ; shipped_file_setting
      ~range:(float_range ~min:30.0 ~max:600.0 ())
      ~effective:
        (Reader
           (fun () -> display_file_float (Env_config_runtime.Transport.startup_stall_sec ())))
      ~env_name:Env_config_runtime.Transport.startup_stall_env
      ~toml_key:Env_config_runtime.Transport.startup_stall_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Server_runtime_bootstrap.start_startup_watchdog"; "Server_startup_state" ]
      ~category:Transport
      "Seconds without boot progress before the startup watchdog ends the process"
  ; file_setting File_setting.keeper_retry_sec (Integer Number_unit.Seconds) display_int
      ~range:(int_range ~min:5 ~max:300 ())
      ~applies:After_restart
      ~consumers:[ "Server_bootstrap_loops" ]
      ~category:Bootstrap
      "Seconds before a Keeper that did not start with the server is tried again"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:
        (Reader (fun () -> display_file_float (Env_config_runtime.Session.max_age_seconds ())))
      ~env_name:Env_config_runtime.Session.max_age_env
      ~toml_key:Env_config_runtime.Session.max_age_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Mcp_session_store.drop_idle_forever"
        ; "Sse.register"
        ]
      ~category:Session
      "Seconds an idle MCP session lives; the cleanup pass runs every tenth of it"
  ; shipped_file_setting
      ~range:(float_range ~min:0.0 ())
      ~effective:
        (Reader
           (fun () -> display_file_float (Env_config_runtime.Session.sse_grace_period_seconds ())))
      ~env_name:Env_config_runtime.Session.sse_grace_period_env
      ~toml_key:Env_config_runtime.Session.sse_grace_period_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Server_mcp_transport_http_session.reap_stale_sessions" ]
      ~category:Session
      "Seconds a transport session is kept after its SSE stream closes"
  ; shipped_setting
      ~range:(float_range ~min:0.0 ())
      ~effective:
        (Reader (fun () -> display_file_float (Env_config_runtime.Shutdown.notify_delay_sec ())))
      ~env_name:Env_config_runtime.Shutdown.notify_delay_sec_env
      ~toml_key:Env_config_runtime.Shutdown.notify_delay_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Shutdown.config_from_env_result"; "Masc_server_shutdown" ]
      ~category:Shutdown
      "Delay between the SSE shutdown notice and the cleanup hooks (seconds)"
  ; shipped_setting
      ~range:(float_range ~min:0.0 ())
      ~effective:
        (Reader (fun () -> display_file_float (Env_config_runtime.Shutdown.cleanup_timeout_sec ())))
      ~env_name:Env_config_runtime.Shutdown.cleanup_timeout_sec_env
      ~toml_key:Env_config_runtime.Shutdown.cleanup_timeout_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Shutdown.config_from_env_result"; "Masc_server_shutdown"; "bin/main_stdio_eio.ml" ]
      ~category:Shutdown
      "Cleanup timeout during shutdown (seconds)"
  ; shipped_setting
      ~range:(float_above 0.0)
      ~effective:
        (Reader (fun () -> display_file_float (Env_config_runtime.Shutdown.force_timeout_sec ())))
      ~env_name:Env_config_runtime.Shutdown.force_timeout_sec_env
      ~toml_key:Env_config_runtime.Shutdown.force_timeout_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Shutdown.config_from_env_result"; "Masc_server_shutdown"; "bin/main_stdio_eio.ml" ]
      ~category:Shutdown
      "Force exit timeout during shutdown (seconds)"
  ; shipped_file_setting
      ~range:(float_range ~min:1.0 ())
      ~effective:
        (Reader
           (fun () -> display_file_float (Env_config_runtime.Voice.http_request_timeout_sec ())))
      ~env_name:Env_config_runtime.Voice.http_request_timeout_env
      ~toml_key:Env_config_runtime.Voice.http_request_timeout_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Voice_bridge_transport"; "Voice_probe" ]
      ~category:Voice
      "Seconds one Voice MCP HTTP request or voice scan may take"
  ; shipped_file_setting
      ~range:(float_range ~min:0.2 ())
      ~effective:
        (Reader
           (fun () -> display_file_float (Env_config_runtime.Voice.audio_test_tone_timeout_sec ())))
      ~env_name:Env_config_runtime.Voice.audio_test_tone_timeout_env
      ~toml_key:Env_config_runtime.Voice.audio_test_tone_timeout_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Voice_player.play_tone" ]
      ~category:Voice
      "Seconds the audio test tone may take, sox start-up included"
  ; shipped_file_setting
      ~meaning:Env_config_runtime.Voice.validate_whisper_model_url
      ~effective:(Reader (fun () -> display_text (Env_config_runtime.Voice.whisper_model_url ())))
      ~env_name:Env_config_runtime.Voice.whisper_model_url_env
      ~toml_key:Env_config_runtime.Voice.whisper_model_url_toml_key
      ~value_kind:String
      ~consumers:[ "Sandbox_prerequisites.catalog" ]
      ~category:Voice
      "Address of the speech model setup downloads for whisper-cli"
  ; shipped_file_setting
      ~range:(float_range ~min:0.0 ())
      ~effective:
        (Reader (fun () -> display_file_float (Env_config_runtime.Board.flush_interval_sec ())))
      ~env_name:Env_config_runtime.Board.flush_interval_env
      ~toml_key:Env_config_runtime.Board.flush_interval_toml_key
      ~value_kind:(Float Number_unit.Seconds_between)
      ~consumers:[ "Board_core_persist.maybe_sweep" ]
      ~category:Board
      "Seconds between board persistence flushes"
  ; shipped_file_setting
      ~range:(int_range ~min:Env_config_runtime.Board.flusher_inbox_min_capacity ())
      ~effective:
        (Reader
           (fun () -> display_int (Env_config_runtime.Board.flusher_inbox_capacity_live ())))
      ~env_name:(Env_setting.Int_knob.env_name Env_setting.Int_knob.Board_flusher_inbox_capacity)
      ~toml_key:(Env_setting.Int_knob.toml_key Env_setting.Int_knob.Board_flusher_inbox_capacity)
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Env_config_runtime.Board"; "Board_core_persist" ]
      ~category:Board
      "Board flusher inbox capacity"
  ;(* The workspace default for a microVM guest's size. A keeper's own
       [microvm_memory] / [microvm_cpus] wins per dimension. runtime.toml is
       the only input and the process environment is not read: [masc restart]
       hands the server the environment of whichever shell ran it, and a shell
       opened before its rc file changed carried an old size into the server
       three times on 2026-10-29. The file is read once at server start, so a
       change takes a restart; a running guest booted with another size is
       replaced at the keeper's next turn rather than adopted. *)
    shipped_file_setting
      ~meaning:
        (fun text ->
           Result.map
             (fun (_ : Keeper_microvm_guest_size.memory option) -> ())
             (Env_config_sandbox.Runtime.microvm_memory_configured text))
      ~effective:
        (Reader
           (fun () ->
              (match Env_config_sandbox.Runtime.microvm_memory () with
              | Ok memory -> display_text (Keeper_microvm_guest_size.memory_argv memory)
              | Error detail -> raise (Env_config_core.Config_error detail))))
      ~env_name:"MASC_KEEPER_MICROVM_MEMORY"
      ~toml_key:Env_config_sandbox.Runtime.microvm_memory_toml_key
      ~value_kind:String
      ~consumers:
        [ "Keeper_turn_sandbox_runtime microvm boot"
        ; "Keeper_sandbox_control resource_config"
        ]
      ~category:Sandbox
      "MicroVM guest memory: a whole number followed by m or g"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:
        (Reader
           (fun () ->
              (match Env_config_sandbox.Runtime.microvm_cpus () with
              | Ok cpus -> display_int (Keeper_microvm_guest_size.cpus_count cpus)
              | Error detail -> raise (Env_config_core.Config_error detail))))
      ~env_name:"MASC_KEEPER_MICROVM_CPUS"
      ~toml_key:Env_config_sandbox.Runtime.microvm_cpus_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:
        [ "Keeper_turn_sandbox_runtime microvm boot"
        ; "Keeper_sandbox_control resource_config"
        ]
      ~category:Sandbox
      "MicroVM guest CPU count"
  ; (* Read from the file at each setup, check and server start. The worker
       takes it at a boot, so a running one waits for the next check. *)
    shipped_file_setting
      ~meaning:
        (fun text ->
           Result.map
             (fun (_ : Keeper_microvm_guest_size.memory option) -> ())
             (Env_config_sandbox.Runtime.firecracker_worker_memory_configured text))
      ~applies:On_save
      ~effective:
        (Reader
           (fun () ->
              (match Env_config_sandbox.Runtime.firecracker_worker_memory () with
              | Ok memory -> display_text (Keeper_microvm_guest_size.memory_argv memory)
              | Error detail -> raise (Env_config_core.Config_error detail))))
      ~env_name:"MASC_FIRECRACKER_WORKER_MEMORY"
      ~toml_key:Env_config_sandbox.Runtime.firecracker_worker_memory_toml_key
      ~value_kind:String
      ~consumers:[ "Managed_workspace_pool worker setup and check" ]
      ~category:Sandbox
      "Memory of the Linux worker that runs Firecracker guests on a Mac: a whole number \
       followed by m or g, 2g or more"
  ; shipped_file_setting
      ~meaning:
        (fun text ->
           Result.map
             (fun (_ : Document_renderer_setting.runtime) -> ())
             (Document_renderer_setting.parse text))
      ~applies:On_save
      ~effective:
        (Reader
           (fun () ->
              (match Document_renderer_setting.runtime () with
              | Ok runtime -> display_text (Document_renderer_setting.to_string runtime)
              | Error detail -> raise (Env_config_core.Config_error detail))))
      ~env_name:Document_renderer_setting.store_name
      ~toml_key:Document_renderer_setting.toml_key
      ~value_kind:String
      ~consumers:[ "Document_renderer"; "masc document-renderer-setup" ]
      ~category:Sandbox
      "Container engine that turns documents into pages, text and exported files: docker \
       or apple_container. After changing it, masc document-renderer-setup builds the \
       image there"
  ; (* Read at each guest boot. It raises only for a value the operator set,
       like the two rows above. Its unset default is the host's resolver, and
       a host whose resolver a guest cannot use must not stop the config from
       loading: that is the file the operator sets the key in. The guest boot
       refuses instead, naming this key. *)
    setting
      ~meaning:
        (fun text ->
           Result.map
             (fun (_ : Ipaddr.t option) -> ())
             (Env_config_sandbox.Runtime.microvm_dns_configured text))
      ~effective:
        (Reader
           (fun () ->
              (match Env_config_sandbox.Runtime.microvm_dns_effective () with
              | Ok address -> display_string_option (Option.map Ipaddr.to_string address)
              | Error detail -> raise (Env_config_core.Config_error detail))))
      ~unset_problem:Env_config_sandbox.Runtime.microvm_dns_host_problem
      ~env_name:"MASC_KEEPER_MICROVM_DNS"
      ~exposure:(Toml_only "sandbox.microvm_dns")
      ~value_kind:String
      ~default:Setting_display.Unset
      ~consumers:[ "Keeper_turn_sandbox_runtime microvm boot" ]
      ~category:Sandbox
      "Nameserver (an IP address) handed to a microVM guest on the default network. \
       Blank copies the host's first resolver; a guest is refused when that resolver \
       is zone-scoped, link-local, loopback or multicast"
  ; shipped_file_setting
      ~range:(int_range ~min:Env_config_sandbox.Hardening.min_pids_limit ())
      ~effective:(Reader (fun () -> display_int (Env_config_sandbox.Hardening.pids_limit ())))
      ~env_name:Env_config_sandbox.Hardening.pids_limit_env
      ~toml_key:Env_config_sandbox.Hardening.pids_limit_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Keeper_docker_limits" ]
      ~category:Sandbox
      "PID limit for hardened keeper containers"
  ; shipped_file_setting
      ~range:(int_range ~min:Env_config_sandbox.Hardening.min_nofile_limit ())
      ~effective:(Reader (fun () -> display_int (Env_config_sandbox.Hardening.nofile_limit ())))
      ~env_name:Env_config_sandbox.Hardening.nofile_limit_env
      ~toml_key:Env_config_sandbox.Hardening.nofile_limit_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Keeper_docker_limits" ]
      ~category:Sandbox
      "Soft and hard nofile limit inside hardened keeper containers"
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_text (Env_config_sandbox.Hardening.memory ())))
      ~env_name:Env_config_sandbox.Hardening.memory_env
      ~toml_key:Env_config_sandbox.Hardening.memory_toml_key
      ~value_kind:String
      ~consumers:[ "Keeper_docker_limits" ]
      ~category:Sandbox
      "Memory limit for hardened keeper containers"
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_text (Env_config_sandbox.Hardening.tmpfs_size ())))
      ~env_name:Env_config_sandbox.Hardening.tmpfs_size_env
      ~toml_key:Env_config_sandbox.Hardening.tmpfs_size_toml_key
      ~value_kind:String
      ~consumers:[ "Keeper_docker_limits" ]
      ~category:Sandbox
      "Writable /tmp tmpfs size for hardened keeper containers"
  ; shipped_file_setting
      ~meaning:(fun text ->
        if String.trim text = ""
        then Error "a muse permission profile name, such as :ask-me"
        else Ok ())
      ~effective:
        (Reader (fun () -> display_text (Env_config_runtime.Official_clients.muse_permission_profile ())))
      ~env_name:Env_config_runtime.Official_clients.muse_permission_profile_env
      ~toml_key:Env_config_runtime.Official_clients.muse_permission_profile_toml_key
      ~value_kind:String
      ~consumers:[ "Runtime_muse_home.prepare" ]
      ~category:Sandbox
      "Permission profile a Muse Code host runs under, written into its own HOME's settings"
  ; shipped_file_setting
      ~meaning:Env_config_runtime.Keeper_oauth.validate_name
      ~effective:
        (Reader (fun () -> display_text (Env_config_runtime.Official_clients.client_name ())))
      ~env_name:Env_config_runtime.Official_clients.client_name_env
      ~toml_key:Env_config_runtime.Official_clients.client_name_toml_key
      ~value_kind:String
      ~consumers:[ "Runtime_acp_client"; "Runtime_codex_app_server" ]
      ~category:Transport
      "Client name sent in initialize clientInfo to official client hosts (ACP and Codex)"
  ; shipped_file_setting
      ~meaning:Env_config_runtime.Keeper_oauth.validate_name
      ~effective:
        (Reader (fun () -> display_text (Env_config_runtime.Official_clients.client_title ())))
      ~env_name:Env_config_runtime.Official_clients.client_title_env
      ~toml_key:Env_config_runtime.Official_clients.client_title_toml_key
      ~value_kind:String
      ~consumers:[ "Runtime_codex_app_server" ]
      ~category:Transport
      "Display title sent in initialize clientInfo to Codex app-server hosts"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:
        (Reader
           (fun () ->
              display_file_float (Env_config_runtime.Official_clients.admission_timeout_sec ())))
      ~env_name:Env_config_runtime.Official_clients.admission_timeout_env
      ~toml_key:Env_config_runtime.Official_clients.admission_timeout_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Runtime_adapter"; "Runtime_claude_code"; "Runtime_codex_app_server" ]
      ~category:Transport
      "Seconds Claude Code and Codex may stay silent before they take a turn's request"
  ; shipped_file_setting
      ~range:(float_above 0.0)
      ~effective:
        (Reader
           (fun () ->
              display_file_float (Env_config_runtime.Official_clients.session_idle_sec ())))
      ~env_name:Env_config_runtime.Official_clients.session_idle_env
      ~toml_key:Env_config_runtime.Official_clients.session_idle_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Keeper_acp_runtime" ]
      ~category:Transport
      "Seconds an unused ACP client process is kept"
  ; shipped_file_setting
      ~range:(float_above ~max:1.0 0.0)
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime.Official_clients.context_rollover_threshold ())))
      ~env_name:Env_config_runtime.Official_clients.context_rollover_threshold_env
      ~toml_key:Env_config_runtime.Official_clients.context_rollover_threshold_toml_key
      ~value_kind:(Float Number_unit.Multiple)
      ~consumers:[ "Keeper_acp_runtime" ]
      ~category:Transport
      "Share of its context window an ACP session may use before the next turn opens a new one"
  ; shipped_file_setting
      ~range:
        (Float_range
           { lower = Some (Kind.Inclusive 0.0); upper = Some (Kind.Exclusive 1.0) })
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime.Official_clients.compaction_keep_ratio ())))
      ~env_name:Env_config_runtime.Official_clients.compaction_keep_ratio_env
      ~toml_key:Env_config_runtime.Official_clients.compaction_keep_ratio_toml_key
      ~value_kind:(Float Number_unit.Multiple)
      ~consumers:[ "Keeper_acp_runtime" ]
      ~category:Transport
      "Share of the newest history a summary leaves as it is in an ACP client's next session"
  ; shipped_file_setting
      ~range:(float_range ~min:30. ())
      ~effective:
        (Reader
           (fun () -> display_file_float (Env_config_sandbox.Runtime.microvm_remove_timeout_sec ())))
      ~env_name:Env_config_sandbox.Runtime.microvm_remove_timeout_sec_env
      ~toml_key:Env_config_sandbox.Runtime.microvm_remove_timeout_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Server_runtime_startup_maintenance" ]
      ~category:Sandbox
      "Seconds to wait for a microVM guest to be removed"
  ; shipped_file_setting
      ~range:(float_range ~min:1. ())
      ~effective:
        (Reader (fun () -> display_file_float (Env_config_sandbox.Runtime.answer_timeout_sec ())))
      ~env_name:Env_config_sandbox.Runtime.answer_timeout_sec_env
      ~toml_key:Env_config_sandbox.Runtime.answer_timeout_sec_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:
        [ "Keeper_sandbox_remote"; "Keeper_ssh_session_check"
        ; "Keeper_turn_sandbox_runtime_start"; "Keeper_turn_sandbox_runtime_outlived_guest"
        ]
      ~category:Sandbox
      "Seconds a sandbox may take to come up, or to answer a login or a command"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:
        (Reader (fun () -> display_int (Env_config_sandbox.Runtime.microvm_connect_timeout_sec ())))
      ~env_name:Env_config_sandbox.Runtime.microvm_connect_timeout_sec_env
      ~toml_key:Env_config_sandbox.Runtime.microvm_connect_timeout_sec_toml_key
      ~value_kind:(Integer Number_unit.Seconds)
      ~consumers:
        [ "Keeper_turn_sandbox_runtime_remote_endpoint"; "Keeper_turn_sandbox_runtime_firecracker" ]
      ~category:Sandbox
      "Seconds one request may wait for a microVM on this machine to take its connection"
  ; shipped_file_setting
      ~effective:
        (Reader (fun () -> display_text (Env_config_sandbox.Runtime.microvm_work_volume_size ())))
      ~env_name:Env_config_sandbox.Runtime.microvm_work_volume_size_env
      ~toml_key:Env_config_sandbox.Runtime.microvm_work_volume_size_toml_key
      ~value_kind:String
      ~consumers:[ "Keeper_turn_sandbox_runtime_work_volume"; "Keeper_sandbox_control" ]
      ~category:Sandbox
      "Ceiling of the per-keeper microVM work volume"
  ; shipped_file_setting
      ~effective:
        (Reader (fun () -> display_text (Env_config_sandbox.Runtime.microvm_build_volume_size ())))
      ~env_name:Env_config_sandbox.Runtime.microvm_build_volume_size_env
      ~toml_key:Env_config_sandbox.Runtime.microvm_build_volume_size_toml_key
      ~value_kind:String
      ~consumers:[ "Keeper_turn_sandbox_runtime_work_volume" ]
      ~category:Sandbox
      "Ceiling of the per-keeper microVM build volume"
  ; shipped_file_setting
      ~effective:
        (Reader (fun () -> display_text (Env_config_sandbox.Runtime.docker_playground_container_root ())))
      ~env_name:
        Env_config_sandbox.Runtime.docker_playground_container_root_env
      ~toml_key:
        Env_config_sandbox.Runtime.docker_playground_container_root_toml_key
      ~value_kind:String
      ~consumers:[ "Keeper_sandbox_config.container_root_of_agent" ]
      ~category:Sandbox
      "Container-side root under which keeper playground bundles are mounted"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:(Reader (fun () -> display_int (Env_config_sandbox.Preflight.ssh_ttl_sec ())))
      ~env_name:Env_config_sandbox.Preflight.ssh_ttl_sec_env
      ~toml_key:Env_config_sandbox.Preflight.ssh_ttl_sec_toml_key
      ~value_kind:(Integer Number_unit.Seconds)
      ~consumers:[ "Keeper_sandbox_remote" ]
      ~category:Sandbox
      "Seconds an SSH endpoint readiness observation is reused for a refusal or a write"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:
        (Reader (fun () -> display_int (Env_config_sandbox.Preflight.ssh_read_ttl_sec ())))
      ~env_name:Env_config_sandbox.Preflight.ssh_read_ttl_sec_env
      ~toml_key:Env_config_sandbox.Preflight.ssh_read_ttl_sec_toml_key
      ~value_kind:(Integer Number_unit.Seconds)
      ~consumers:[ "Keeper_sandbox_remote" ]
      ~category:Sandbox
      "Seconds a read-only call reuses an observation that found the SSH endpoint readable"
  ; shipped_file_setting
      ~range:(int_range ~min:0 ())
      ~effective:
        (Reader (fun () -> display_int (Env_config_sandbox.Preflight.ssh_disk_free_min_kib ())))
      ~env_name:Env_config_sandbox.Preflight.ssh_disk_free_min_kib_env
      ~toml_key:Env_config_sandbox.Preflight.ssh_disk_free_min_kib_toml_key
      ~value_kind:(Integer Number_unit.Kibibytes)
      ~consumers:[ "Keeper_sandbox_remote" ]
      ~category:Sandbox
      "Free KiB an SSH endpoint's remote root needs"
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_text (Env_config_sandbox.Hardening.seccomp_profile ())))
      ~env_name:Env_config_sandbox.Hardening.seccomp_profile_env
      ~toml_key:Env_config_sandbox.Hardening.seccomp_profile_toml_key
      ~value_kind:String
      ~consumers:[ "Env_config_sandbox.Hardening"; "Keeper_sandbox_runtime" ]
      ~category:Sandbox
      "Optional seccomp profile path for hardened keeper containers"
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_bool (Env_config_sandbox.Hardening.require_rootless ())))
      ~env_name:Env_config_sandbox.Hardening.require_rootless_env
      ~toml_key:Env_config_sandbox.Hardening.require_rootless_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Env_config_sandbox.Hardening"; "Keeper_sandbox_runtime" ]
      ~category:Sandbox
      "Fail closed unless Docker reports rootless mode"
  ; shipped_file_setting
      ~effective:(Reader (fun () -> display_bool (Env_config_sandbox.Hardening.require_userns ())))
      ~env_name:Env_config_sandbox.Hardening.require_userns_env
      ~toml_key:Env_config_sandbox.Hardening.require_userns_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Env_config_sandbox.Hardening"; "Keeper_sandbox_runtime" ]
      ~category:Sandbox
      "Fail closed unless Docker reports userns support"
  ; shipped_setting
      ~effective:(Reader (fun () -> display_bool (Env_config_sandbox.Preflight.enabled ())))
      ~env_name:Env_config_sandbox.Preflight.enabled_env
      ~toml_key:Env_config_sandbox.Preflight.enabled_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Env_config_sandbox.Preflight"; "Keeper_sandbox_runtime" ]
      ~category:Sandbox
      "Master switch for keeper_up and diagnostics sandbox preflight checks"
  ; setting
      ~effective:(Reader (fun () -> display_string_option (Env_config_secret_refs.op_path ())))
      ~env_name:Env_config_secret_refs.op_store_name
      ~exposure:(Toml_only Env_config_secret_refs.op_toml_key)
      ~value_kind:String
      ~default:Setting_display.Unset
      ~consumers:[ "Keeper_secret_ref" ]
      ~category:Sandbox
      "The op executable that reads the 1Password references in Keeper secret scopes"
  ; setting
      ~effective:(Reader (fun () -> display_string_option (Env_config_secret_refs.token_file ())))
      ~env_name:Env_config_secret_refs.token_file_store_name
      ~exposure:(Toml_only Env_config_secret_refs.token_file_toml_key)
      ~value_kind:String
      ~default:Setting_display.Unset
      ~consumers:[ "Keeper_secret_ref" ]
      ~category:Sandbox
      "File holding the 1Password service account token given to op alone"
  ; shipped_file_setting
      (* At most 20: the server reads references before Keepers start and
         beats the startup watchdog after each one. A read past its limit
         also waits the child's 2s kill grace, and the watchdog's shortest
         stall is 30s. *)
      ~range:(float_above ~max:20.0 0.0)
      ~effective:(Reader (fun () -> display_file_float (Env_config_secret_refs.read_timeout_sec ())))
      ~env_name:Env_config_secret_refs.read_timeout_store_name
      ~toml_key:Env_config_secret_refs.read_timeout_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Keeper_secret_ref" ]
      ~category:Sandbox
      "Seconds one op read of a Keeper secret reference may run"
  ; web_search_address_setting Web_search_provider.Searxng
  ; web_search_address_setting Web_search_provider.Brave
  ; web_search_address_setting Web_search_provider.Tavily
  ; web_search_address_setting Web_search_provider.Exa
  ; web_search_address_setting Web_search_provider.Ollama
  ; web_search_address_setting Web_search_provider.Zai
  ; setting
      ~meaning:(fun text ->
        Result.map
          (fun (_ : Web_search_provider.t list) -> ())
          (Web_search_provider.parse_order text))
      ~effective:
        (Reader
           (fun () ->
              display_string_option
                (Env_config_runtime.Tools.web_search_provider_order_opt ())))
      ~env_name:"MASC_WEB_SEARCH_PROVIDER_ORDER"
      ~exposure:(Toml_only "web_search.provider_order")
      ~value_kind:String
      ~default:Setting_display.Unset
      ~consumers:[ "Env_config_runtime.Inference"; "Tool_misc_web_search" ]
      ~category:Web_search
      "Web-search providers to use, in order; unset, every provider with a key or an address"
    (* Provider credentials are Env_only on purpose: runtime.toml is
       committed, so secrets never gain a TOML key. Presence of a key
       admits its provider into the search chain, except [zai]: its key
       is the GLM model provider's, so that provider joins only when
       named. *)
  ; setting
      ~effective:Credential_presence
      ~env_name:"BRAVE_SEARCH_API_KEY"
      ~exposure:Env_only
      ~value_kind:String
      ~default:Setting_display.Unset
      ~consumers:[ "Tool_misc_web_search" ]
      ~category:Web_search
      "Brave Search API key (admits the brave and brave_llm_context providers)"
  ; setting
      ~effective:Credential_presence
      ~env_name:"TAVILY_API_KEY"
      ~exposure:Env_only
      ~value_kind:String
      ~default:Setting_display.Unset
      ~consumers:[ "Tool_misc_web_search" ]
      ~category:Web_search
      "Tavily API key (admits the tavily provider)"
  ; setting
      ~effective:Credential_presence
      ~env_name:"EXA_API_KEY"
      ~exposure:Env_only
      ~value_kind:String
      ~default:Setting_display.Unset
      ~consumers:[ "Tool_misc_web_search" ]
      ~category:Web_search
      "Exa API key (admits the exa provider)"
  ; setting
      ~effective:Credential_presence
      ~env_name:"OLLAMA_API_KEY"
      ~exposure:Env_only
      ~value_kind:String
      ~default:Setting_display.Unset
      ~consumers:[ "Tool_misc_web_search" ]
      ~category:Web_search
      "Ollama account API key (admits the ollama provider)"
  ; setting
      ~effective:Credential_presence
      ~env_name:"ZAI_API_KEY"
      ~exposure:Env_only
      ~value_kind:String
      ~default:Setting_display.Unset
      ~consumers:[ "Tool_misc_web_search" ]
      ~category:Web_search
      "z.ai GLM Coding Plan key (the zai provider reads it when named in provider_order; the glm-coding model provider reads the same variable)"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ~max:60 ())
      ~effective:(Reader (fun () -> display_int (Env_config_runtime.Tools.web_search_timeout_sec ())))
      ~env_name:Env_config_runtime.Tools.web_search_timeout_env
      ~toml_key:Env_config_runtime.Tools.web_search_timeout_toml_key
      ~value_kind:(Integer Number_unit.Seconds)
      ~consumers:[ "Env_config_runtime.Inference"; "Tool_misc_web_search" ]
      ~category:Web_search
      "Web-search request timeout in seconds"
  ; shipped_file_setting
      ~range:(float_range ~min:0.0 ())
      ~effective:(Reader (fun () -> display_file_float (Env_config_runtime.Tools.web_search_cache_ttl_sec ())))
      ~env_name:Env_config_runtime.Tools.web_search_cache_ttl_env
      ~toml_key:Env_config_runtime.Tools.web_search_cache_ttl_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Env_config_runtime.Inference"; "Tool_misc_web_search" ]
      ~category:Web_search
      "Web-search result cache TTL in seconds"
  ; shipped_file_setting
      ~meaning:Env_config_runtime.Tools.validate_searxng_image
      ~effective:
        (Reader (fun () -> display_text (Env_config_runtime.Tools.web_search_searxng_image ())))
      ~env_name:Env_config_runtime.Tools.web_search_searxng_image_env
      ~toml_key:Env_config_runtime.Tools.web_search_searxng_image_toml_key
      ~value_kind:String
      ~consumers:[ "Sandbox_prerequisites.searxng_image"; "scripts/searxng-local.sh" ]
      ~category:Web_search
      "Pinned SearXNG container image reference used by sandbox setup and scripts/searxng-local.sh"
  ; shipped_setting
      ~effective:(Reader (fun () -> display_bool (Env_config_runtime.Otel.enabled ())))
      ~env_name:Env_config_runtime.Otel.enabled_env
      ~toml_key:Env_config_runtime.Otel.enabled_toml_key
      ~value_kind:Boolean
      ~consumers:[ "Otel_config.load"; "Otel_spans" ]
      ~category:Otel
      "Export OpenTelemetry spans and metrics to the OTLP endpoint"
  ; shipped_setting
      ~meaning:(fun text ->
        Result.map
          (fun (_ : string option) -> ())
          (Env_config_runtime.Otel.endpoint_configured text))
      ~effective:
        (Reader (fun () -> display_string_option (Env_config_runtime.Otel.endpoint ())))
      ~env_name:Env_config_runtime.Otel.endpoint_env
      ~toml_key:Env_config_runtime.Otel.endpoint_toml_key
      ~value_kind:String
      ~consumers:[ "Otel_config.load"; "Otel_spans.setup_exporter" ]
      ~category:Otel
      "OTLP/HTTP collector base address; the exporter appends /v1/traces, /v1/metrics and /v1/logs"
  ; setting
      ~range:(float_range ~min:1.0 ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float
                (Env_config_runtime.Lane_addon_control.command_timeout_sec ())))
      ~env_name:Env_config_runtime.Lane_addon_control.store_name
      ~exposure:(Toml_only Env_config_runtime.Lane_addon_control.toml_key)
      ~value_kind:(Float Number_unit.Seconds)
      ~default:
        (Result.fold
           ~ok:display_file_float
           ~error:display_text
           Env_config_runtime.Lane_addon_control.shipped_command_timeout_sec)
      ~consumers:
        [ "Lane_addon_worker_backend container engine control"
        ; "Server_routes_http_routes_lane_addons package image inspection"
        ]
      ~category:Lane_addons
      "Seconds one command against a Lane Add-on container engine may take"
  ; shipped_file_setting
      ~range:(float_range ~min:0.0 ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float (Env_config_runtime.Dashboard.keeper_action_stale_sec ())))
      ~env_name:Env_config_runtime.Dashboard.keeper_action_stale_env
      ~toml_key:Env_config_runtime.Dashboard.keeper_action_stale_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Server_dashboard_http_composite_claims" ]
      ~category:Dashboard
      "Seconds a waiting Keeper with pending work may go without progress before a probe is advised"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:
        (Reader
           (fun () ->
              display_int (Env_config_runtime.Dashboard.access_change_ring_entries ())))
      ~env_name:Env_config_runtime.Dashboard.access_change_ring_entries_env
      ~toml_key:Env_config_runtime.Dashboard.access_change_ring_entries_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Server_accounts.run access change ring" ]
      ~category:Dashboard
      "How many of the newest access changes the server keeps for the Account activity tab"
  ; shipped_file_setting
      ~range:(int_range ~min:1 ())
      ~effective:
        (Reader
           (fun () -> display_int (Env_config_runtime.Dashboard.activity_summary_rows ())))
      ~env_name:Env_config_runtime.Dashboard.activity_summary_rows_env
      ~toml_key:Env_config_runtime.Dashboard.activity_summary_rows_toml_key
      ~value_kind:(Integer Number_unit.Count)
      ~consumers:[ "Server_dashboard_http_keeper_activity_summary.handle_get" ]
      ~category:Dashboard
      "How many tool-call rows one activity summary reads for one Keeper"
  ; office_editor_address_setting Office_editor_setting.Editor
  ; office_editor_address_setting Office_editor_setting.Masc_for_the_editor
  ; setting
      ~effective:(Reader (fun () -> display_string_option (Office_editor_setting.secret_file ())))
      ~env_name:Office_editor_setting.secret_file_store_name
      ~exposure:(Toml_only Office_editor_setting.secret_file_toml_key)
      ~value_kind:String
      ~default:Setting_display.Unset
      ~applies:On_save
      ~consumers:[ "Server_routes_http_routes_office_editor" ]
      ~category:Dashboard
      "File holding the secret shared with the ONLYOFFICE Docs server, which calls it JWT_SECRET (at least 32 bytes)"
  ; setting
      ~effective:(Reader (fun () -> display_string_option (Office_editor_setting.socket_folder ())))
      ~env_name:Office_editor_setting.socket_folder_store_name
      ~exposure:(Toml_only Office_editor_setting.socket_folder_toml_key)
      ~value_kind:String
      ~default:Setting_display.Unset
      ~applies:After_restart
      ~consumers:[ "Server_office_editor_sockets" ]
      ~category:Dashboard
      "Folder of the two sockets that connect masc with an ONLYOFFICE Docs container that has no network. Set, masc itself listens at dashboard.office_editor_url"
  ; shipped_file_setting
      ~range:(float_range ~min:60.0 ~max:(7.0 *. Masc_time_constants.day) ())
      ~effective:
        (Reader
           (fun () ->
              display_file_float (Env_config_runtime.Dashboard.agent_stuck_threshold_sec ())))
      ~applies:On_save
      ~env_name:Env_config_runtime.Dashboard.agent_stuck_threshold_env
      ~toml_key:Env_config_runtime.Dashboard.agent_stuck_threshold_toml_key
      ~value_kind:(Float Number_unit.Seconds)
      ~consumers:[ "Dashboard_labels" ]
      ~category:Dashboard
      "Seconds without activity after which the dashboard calls an agent stuck"
  ]
;;

let toml_key_opt setting =
  match setting.exposure with
  | Toml_and_env key | Toml_only key -> Some key
  | Env_only -> None
;;

let reads_process_env setting =
  match setting.exposure with
  | Toml_and_env _ | Env_only -> true
  | Toml_only _ -> false
;;

let toml_settings = List.filter (fun row -> Option.is_some (toml_key_opt row)) all

let on_save_settings =
  List.filter
    (fun row ->
       match row.applies with
       | On_save -> true
       | After_restart -> false)
    toml_settings
;;

let file_owned_env_names =
  List.filter_map
    (fun row -> if reads_process_env row then None else Some row.env_name)
    toml_settings

let toml_env_mappings =
  List.filter_map
    (fun row -> Option.map (fun key -> key, row.env_name) (toml_key_opt row))
    toml_settings
;;

let find_by_toml_key key =
  List.find_opt
    (fun row ->
       match toml_key_opt row with
       | Some candidate -> String.equal candidate key
       | None -> false)
    all
;;

let shown_value setting =
  match setting.effective with
  | Reader read -> read ()
  | Credential_presence ->
    display_credential_presence (Env_config_core.raw_value_opt setting.env_name)
;;

let effective_value setting = Setting_display.to_string (shown_value setting)

(* A [Toml_only] row ignores the process environment, so the layer in effect is
   the file's value or the default whatever the shell exported. *)
let effective_source setting =
  if reads_process_env setting
  then Config_boot_overrides.source setting.env_name
  else (
    match Config_boot_overrides.get_opt setting.env_name with
    | Some _ -> Config_boot_overrides.Boot_override
    | None -> Config_boot_overrides.Default)
;;

(* A boot override is the runtime file's value, so it reads "toml". *)
let source_label = function
  | Config_boot_overrides.Boot_override -> "toml"
  | Config_boot_overrides.Env -> "env"
  | Config_boot_overrides.Default -> "default"
;;

let value_kind_label = function
  | Boolean -> "boolean"
  | Integer _ -> "integer"
  | Float _ -> "float"
  | String -> "string"
;;

let value_range_label = function
  | Unbounded -> "unbounded"
  | Integer_range { min_inclusive = None; max_inclusive = None } -> "whole numbers"
  | Integer_range { min_inclusive; max_inclusive } ->
    Printf.sprintf
      "[%s, %s]"
      (Option.fold ~none:"-inf" ~some:string_of_int min_inclusive)
      (Option.fold ~none:"+inf" ~some:string_of_int max_inclusive)
  | Float_range { lower = None; upper = None } -> "finite numbers"
  | Float_range { lower; upper } ->
    let lower =
      match lower with
      | Some (Kind.Inclusive value) -> Printf.sprintf "[%g" value
      | Some (Kind.Exclusive value) -> Printf.sprintf "(%g" value
      | None -> "(-inf"
    in
    let upper =
      match upper with
      | Some (Kind.Inclusive value) -> Printf.sprintf "%g]" value
      | Some (Kind.Exclusive value) -> Printf.sprintf "%g)" value
      | None -> "+inf]"
    in
    Printf.sprintf "%s, %s" lower upper
;;

let category_label = function
  | Turn -> "turn"
  | Bootstrap -> "bootstrap"
  | Lifecycle -> "lifecycle"
  | Heartbeat -> "heartbeat"
  | Diagnostics -> "diagnostics"
  | Supervisor -> "supervisor"
  | Metrics -> "metrics"
  | Memory -> "memory"
  | Maintenance -> "maintenance"
  | Media -> "media"
  | Board -> "board"
  | Transport -> "transport"
  | Sandbox -> "sandbox"
  | Web_search -> "web_search"
  | Operator -> "operator"
  | Host_pressure -> "host_pressure"
  | Otel -> "otel"
  | Lane_addons -> "lane_addons"
  | Session -> "session"
  | Voice -> "voice"
  | Dashboard -> "dashboard"
  | Shutdown -> "shutdown"
;;

;;

;;

let range_to_yojson = function
  | Unbounded -> `Assoc [ "kind", `String "unbounded" ]
  | Integer_range { min_inclusive; max_inclusive } ->
    `Assoc
      [ "kind", `String "integer"
      ; "min_inclusive", Json_encode.int_opt min_inclusive
      ; "max_inclusive", Json_encode.int_opt max_inclusive
      ]
  | Float_range { lower; upper } ->
    `Assoc
      [ "kind", `String "float"
      ; "min_inclusive", Json_encode.float_opt (Kind.inclusive lower)
      ; "min_exclusive", Json_encode.float_opt (Kind.exclusive lower)
      ; "max_inclusive", Json_encode.float_opt (Kind.inclusive upper)
      ; "max_exclusive", Json_encode.float_opt (Kind.exclusive upper)
      ]
;;

let setting_to_yojson row =
  `Assoc
    [ "key", (match toml_key_opt row with Some value -> `String value | None -> `Null)
    ; "env", `String row.env_name
    ; ( "exposure"
      , `String
          (match row.exposure with
           | Toml_and_env _ -> "toml_and_env"
           | Toml_only _ -> "toml_only"
           | Env_only -> "env_only") )
    ; "type", `String (value_kind_label row.value_kind)
    ; "range", range_to_yojson row.value_range
    ; "default", `String (default_display row)
    ; "consumers", `List (List.map (fun value -> `String value) row.consumers)
    ; "category", `String (category_label row.category)
    ; "description", `String row.description
    ]
;;

let schema_to_yojson () =
  let toml_count = List.length toml_settings in
  let env_only_count = List.length all - toml_count in
  `Assoc
    [ "authority", `String "Keeper_runtime_setting_registry"
    ; "count", `Int (List.length all)
    ; "toml_count", `Int toml_count
    ; "env_only_count", `Int env_only_count
    ; "settings", `List (List.map setting_to_yojson all)
    ]
;;
