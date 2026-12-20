(** Runtime operations used by the keeper MCP tool surface. *)
open Tool_args
open Keeper_types
open Keeper_meta_contract
open Keeper_meta_store
open Keeper_types_profile
open Keeper_runtime
open Result.Syntax
module Turn = Keeper_turn
type 'a context = 'a Keeper_types_profile.context = {
  config : Workspace.config;
  agent_name : string;
  sw : Eio.Switch.t;
  clock : 'a Eio.Time.clock;
  proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t option;
  net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option;
  publication_recovery_provider :
    Keeper_publication_recovery_availability.provider;
}
type tool_result = Keeper_types_profile.tool_result
let schemas = Keeper_schema.schemas

(* The class travels with the error. Without it every relay below had to guess
   what somebody else's string meant, and guessing produced "the tool crashed"
   for a name that simply does not exist. *)
type handler_error =
  | Message_error of Tool_result.tool_failure_class * string
  | Payload_error of Tool_result.tool_failure_class * Yojson.Safe.t

let message_error ~class_ result =
  Result.map_error (fun error -> Message_error (class_, error)) result

let tool_result_of_handler_error = function
  | Message_error (class_, message) -> tool_result_error ~class_ message
  | Payload_error (class_, data) -> tool_result_error_data ~class_ data
;;

module Cache_map = Map.Make (String)

type json_cache_entry = {
  value : Yojson.Safe.t;
  expires_at : float;
}

type json_cache_slot =
  | Cache_computing of unit ref
  | Cache_value of json_cache_entry

type json_cache = {
  generation : int;
  entries : json_cache_slot Cache_map.t;
}
(* Only explicit invalidation changes this identity. Publishing another
   reader's key must not make a completed roster read start over, and
   distinct query keys (e.g. default names-only vs detailed TUI roster)
   coexist within the same generation instead of evicting one another. *)
let json_cache_generation = Atomic.make 0
let empty_json_cache () =
  { generation = Atomic.fetch_and_add json_cache_generation 1
  ; entries = Cache_map.empty
  }
let keeper_list_cache = Atomic.make (empty_json_cache ())
let cache_ttl_seconds env_var ~default =
  match Env_config_core.raw_value_opt env_var with
  | None -> default
  | Some raw ->
      let trimmed = String.trim raw in
      let emit_failure reason =
        Otel_metric_store.inc_counter
          Otel_metric_store.metric_tool_keeper_cache_ttl_parse_failures
          ~labels:[ ("env_var", env_var); ("reason", reason) ]
          ();
        Log.Keeper.warn
          "cache_ttl_seconds: %s=%S parse failure (%s); using default %.3fs"
          env_var trimmed reason default
      in
      (match Parse_outcome.parse_safe Float.of_string trimmed with
       | Ok value when Stdlib.Float.compare value 0.0 >= 0 -> value
       | Ok _ ->
           emit_failure "negative_or_nan";
           default
       | Error (`Json_parse_error _) ->
           (* Float.of_string never raises Yojson errors; defensive arm. *)
           emit_failure "invalid_float";
           default
       | Error (`Other _) ->
           emit_failure "invalid_float";
           default)
let keeper_list_cache_ttl_s () =
  cache_ttl_seconds
    Env_config_runtime_services.Operator.keeper_list_cache_ttl_env
    ~default:
      (Shipped_runtime_toml.float
         Env_config_runtime_services.Operator.keeper_list_cache_ttl_toml_key)
let invalidate_json_cache cache_ref =
  Atomic.set cache_ref (empty_json_cache ())
let invalidate_keeper_list_cache () = invalidate_json_cache keeper_list_cache
type json_cache_publication = Cache_published | Cache_superseded | Cache_invalidated

let rec remove_pending_json_cache_entry cache_ref ~generation ~key ~ticket =
  let cache = Atomic.get cache_ref in
  if Int.equal cache.generation generation then
    match Cache_map.find_opt key cache.entries with
    | Some (Cache_computing pending) when pending == ticket ->
        let next = { cache with entries = Cache_map.remove key cache.entries } in
        if not (Atomic.compare_and_set cache_ref cache next) then
          remove_pending_json_cache_entry cache_ref ~generation ~key ~ticket
    | Some (Cache_computing _ | Cache_value _) | None -> ()

let rec publish_json_cache_entry cache_ref ~generation ~key ~ticket ~entry =
  let cache = Atomic.get cache_ref in
  if not (Int.equal cache.generation generation) then Cache_invalidated
  else
    match Cache_map.find_opt key cache.entries with
    | Some (Cache_computing pending) when pending == ticket ->
        let now = Time_compat.now () in
        let live_entries =
          Cache_map.filter
            (fun _ -> function
              | Cache_computing _ -> true
              | Cache_value cached -> Stdlib.Float.compare now cached.expires_at < 0)
            cache.entries
        in
        let next =
          { cache with entries = Cache_map.add key (Cache_value entry) live_entries }
        in
        if Atomic.compare_and_set cache_ref cache next then Cache_published
        else begin
          Otel_metric_store.inc_counter
            Otel_metric_store.metric_tool_keeper_cache_cas_conflicts ();
          publish_json_cache_entry cache_ref ~generation ~key ~ticket ~entry
        end
    | Some (Cache_computing _ | Cache_value _) | None -> Cache_superseded

let rec cached_json_by_key cache_ref ~key ~ttl_s compute =
  let now = Time_compat.now () in
  let cache = Atomic.get cache_ref in
  let compute_for_ticket ticket =
    let generation = cache.generation in
    let value, publication =
      Fun.protect
        ~finally:(fun () ->
          remove_pending_json_cache_entry cache_ref ~generation ~key ~ticket)
        (fun () ->
          let value = compute () in
          let entry = { value; expires_at = Time_compat.now () +. ttl_s } in
          value, publish_json_cache_entry cache_ref ~generation ~key ~ticket ~entry)
    in
    match publication with
    | Cache_published | Cache_superseded -> value
    | Cache_invalidated -> cached_json_by_key cache_ref ~key ~ttl_s compute
  in
  match Cache_map.find_opt key cache.entries with
  | Some (Cache_value entry) when Stdlib.Float.compare now entry.expires_at < 0 ->
      entry.value
  | Some (Cache_computing ticket) -> compute_for_ticket ticket
  | Some (Cache_value _) | None ->
      (* A miss group shares one publication ticket. Only its first result may
         replace that slot. Pruning a completed value cannot recreate the
         ticket, and unrelated publications retain slots still computing. *)
      let ticket = ref () in
      let next =
        { cache with entries = Cache_map.add key (Cache_computing ticket) cache.entries }
      in
      if Atomic.compare_and_set cache_ref cache next then compute_for_ticket ticket
      else cached_json_by_key cache_ref ~key ~ttl_s compute

module For_testing = struct
  let reset_keeper_list_cache () =
    Atomic.set keeper_list_cache (empty_json_cache ())
  let invalidate_keeper_list_cache = invalidate_keeper_list_cache
  let cached_keeper_list_data ~key ~ttl_s compute =
    cached_json_by_key keeper_list_cache ~key ~ttl_s compute
  let keeper_list_cache_entry_count () =
    Cache_map.cardinal (Atomic.get keeper_list_cache).entries
end
let annotate_keeper_json ~runtime_class json =
  match json with
  | `Assoc fields ->
      `Assoc (("runtime_class", `String runtime_class) :: fields)
  | other -> other

let prepare_keeper_up_identity ctx args =
  let name = String.trim (get_string args "name" "") in
  let* resolved =
    read_meta_resolved ctx.config name
    |> Result.map_error (fun err -> Printf.sprintf "%s" err)
  in
  match resolved with
  | None -> Ok args
  | Some (_resolved_name, meta) ->
      let prepared_args =
        match args with
        | `Assoc fields ->
            `Assoc
              (("name", `String meta.name)
              :: List.remove_assoc "name" fields)
        | other -> other
      in
      Ok prepared_args
let startup_not_ready_error_data elapsed =
  `Assoc
    [ ("error", `String "server_initializing")
    ; ( "message"
      , `String
          (Printf.sprintf
             "MASC server is still starting (%.0fs elapsed). Retry in a few seconds."
             elapsed) )
    ]
let with_keeper_startup_gate f =
  if not (Server_startup_state.snapshot ()).state_ready then begin
    let elapsed = Server_startup_state.elapsed_since_start () in
    Log.Keeper.warn "keeper_up rejected: server not ready (%.1fs since start)" elapsed;
    tool_result_error_data ~class_:Tool_result.Dependency_unavailable (startup_not_ready_error_data elapsed)
  end else
    f ()
let execute_keeper_up ?judged_keeper ctx args : tool_result =
  match
    let* prepared_args =
      match judged_keeper with
      | Some k ->
        Ok (Keeper_tool_access.with_judged_keeper_arg ~argument:"name" ~keeper_name:k args)
      | None -> prepare_keeper_up_identity ctx args
    in
    let result = Turn.handle_keeper_up ?judged_keeper ctx prepared_args in
    if not (tool_result_success result) then
      Ok result
    else
      let json = Tool_result.data result in
      invalidate_keeper_list_cache ();
      Ok (tool_result_ok_data (annotate_keeper_json ~runtime_class:"keeper" json))
  with
  | Ok result -> result
  | Error err -> tool_result_error ~class_:Tool_result.Runtime_failure err
let keeper_brief_meta_json (meta : keeper_meta) =
  `Assoc
    [
      ("name", `String meta.name);
      ("trace_id", `String (Keeper_id.Trace_id.to_string meta.runtime.trace_id));
      ("created_at", `String meta.created_at); ("updated_at", `String meta.updated_at);
      (* The sandbox the keeper is declared to run in. On the roster because
         that is where an operator compares keepers: reading it one keeper at a
         time means opening a detail pane per row, and the question is almost
         always about the fleet rather than about one of them. *)
      ( "sandbox_profile",
        `String
          (Keeper_types_profile_sandbox.sandbox_profile_to_string
             meta.sandbox_profile) );
    ]

let keeper_list_effective_meta_error_json name err =
  `Assoc
    [
      ("keeper", `String name);
      ("message", `String err);
      ("terminal_reason", `String "effective_meta_read_failed");
      ("severity", `String "error");
      ("operator_action_required", `Bool true);
      ("next_action", `String "fix_keeper_toml_or_keeper_instructions");
    ]

let keeper_list_error_row_json ?persisted_meta ?profile_group ~runtime_class config name err =
  let persisted_meta =
    match persisted_meta with
    | Some meta -> meta
    | None ->
        (match read_meta config name with
         | Ok (Some meta) -> Some meta
         | Ok None | Error _ -> None)
  in
  let keepalive_running =
    match persisted_meta with
    | Some meta -> Keeper_status_bridge.runtime_keepalive_running config meta
    | None -> false
  in
  let persisted_fields =
    match persisted_meta with
    | Some meta ->
        [
          ("meta", keeper_brief_meta_json meta);
          ("created_at", `String meta.created_at);
          ("updated_at", `String meta.updated_at);
          ("activation_mode", Keeper_activation_mode.to_yojson meta.activation_mode);
        ]
    | None ->
        [
          ("meta", `Null);
          ("created_at", `Null);
          ("updated_at", `Null);
        ]
  in
  let group_fields =
    match profile_group with
    | Some group -> [ "group", Json_util.string_opt_to_json group ]
    | None -> []
  in
  error_assoc
    ([
       ("runtime_class", `String runtime_class);
       ("name", `String name);
       ("keepalive_running", `Bool keepalive_running);
       ("effective_meta_error", keeper_list_effective_meta_error_json name err);
     ]
     @ group_fields @ persisted_fields)

let keeper_failure_cause = function
  | Keeper_registry.Turn_consecutive_failures _ -> "turn"
  | Keeper_registry.Provider_runtime_error _ -> "provider"
  | Keeper_registry.Turn_configuration_error _ -> "configuration"
  | Keeper_registry.Official_client_recovery_required _ -> "client_recovery"
  | Keeper_registry.Fiber_unresolved _ -> "fiber"
  | Keeper_registry.Exception _ -> "exception"
  | Keeper_registry.Operator_interrupt -> "operator_interrupt"

(* Whether the Keeper's next dispatch would wait on a resting runtime path (a
   provider quota window or a rate limit). It reads the walk the heartbeat
   reads after a failed turn, so the list and the loop answer one question.
   It is a reading beside [status], not part of it: a resting path is an
   expected state, not a fault.

   [release_at] is when the walk releases. It can differ from a time a
   provider stated: a later path the walk promotes can release first, and a
   path holding a rate limit and a quota window releases at the later of the
   two. [release_basis] is who set that time on the path that owns it. A rest
   the provider gave no end ends at MASC's own floor or cap, fixed when the
   rest was noted, so the time does not move between reads. *)
let walk_rest_json = function
  | Keeper_turn_driver.Walk_head_serving { runtime_id } ->
    `Assoc
      [ "status", `String Keeper_turn_driver.walk_rest_serving_wire
      ; "runtime_id", `String runtime_id
      ]
  | Keeper_turn_driver.Walk_waits_until { release_at; release_basis; resting_runtime_id } ->
    `Assoc
      [ "status", `String Keeper_turn_driver.walk_rest_resting_wire
      ; "runtime_id", `String resting_runtime_id
      ; "release_at", `Float release_at
      ; "release_basis", `String (Keeper_turn_driver.release_basis_to_wire release_basis)
      ]

let runtime_path_rest_json ~keeper_name ~now assignment_id =
  walk_rest_json
    (Keeper_turn_driver.assignment_walk_rest ~keeper_name
       ~spill:(Runtime.spill_of_keeper ~keeper_name) ~now assignment_id)

(* What one row of the Keeper list carries. A roster row answers which Keepers
   exist and whether each can take work: name, status, phase, health, paused
   and runtime_path_rest. A Running, healthy Keeper whose every path rests
   cannot dispatch until a path releases, and only runtime_path_rest says so.
   A detail row adds everything a Keeper pane shows: meta, last failure,
   runtime blocker and lane, recent turns. A roster row also skips the
   receipt, turn pulse and blocker reads the detail row needs; the path rest
   reads in-memory rest records, not disk. *)
type keeper_list_row_shape =
  | Roster_row
  | Detail_row

(* The list also publishes a diagnostic row on bad metadata. A delegation
   decision only needs the short reading for the exact owner the caller
   selected. Neither an error row with persisted meta nor a resolved alias
   is that owner's reading. *)
type keeper_row_request =
  | List_row of keeper_list_row_shape
  | Delegate_candidate of Keeper_turn_driver.walk_rest

let keeper_row_json ~request ~runtime_class config name =
  let load_declaration keeper =
    Keeper_types_profile.load_keeper_declaration_for_base_path
      ~base_path:config.Workspace.base_path keeper
  in
  let group_of_declaration declaration = declaration.Keeper_types_profile.declared_group in
  let effective_meta, persisted_meta, profile_group =
    match
      Keeper_stored_meta.read config name ~read_file:(fun () ->
        read_meta_resolved config name
        |> Result.map (Option.map (fun (_resolved_name, persisted) -> persisted)))
    with
    | Error err ->
        let group =
          Result.to_option (load_declaration name) |> Option.map group_of_declaration
        in
        Error err, None, group
    | Ok None -> Ok None, None, None
    | Ok (Some persisted) ->
        let declaration = load_declaration persisted.name in
        let group = Result.to_option declaration |> Option.map group_of_declaration in
        (match Result.bind declaration (fun declaration -> declaration.profile_defaults) with
         | Error error ->
             Error
               (Printf.sprintf
                  "invalid keeper profile for keeper %s: %s"
                  persisted.name
                  (Keeper_types_profile.keeper_toml_load_error_to_string error)),
             Some persisted, group
         | Ok defaults ->
             let resolved = Keeper_meta_contract.effective_meta_of_profile_defaults defaults persisted in
             Result.map Option.some resolved, Some persisted, group)
  in
  match effective_meta, request with
  | Error _, Delegate_candidate _ -> None
  | Error err, List_row _ ->
      Some
        (keeper_list_error_row_json
           ~persisted_meta ?profile_group ~runtime_class config name err)
  | Ok None, (List_row _ | Delegate_candidate _) -> None
  | Ok (Some (meta : keeper_meta)), Delegate_candidate _
    when not (String.equal meta.name name) -> None
  | Ok (Some (meta : keeper_meta)), (List_row _ | Delegate_candidate _) ->
      let now_ts = Time_compat.now () in
      (* Phase, health, liveness and the current failure share one registry
         reading. The last recorded error is a different observation. *)
      let registry_entry = Keeper_registry.get ~base_path:config.base_path meta.name in
      let registry_phase = Option.map (fun entry -> entry.Keeper_registry.phase) registry_entry in
      let lifecycle = Option.map Keeper_registry.Lifecycle_reading.of_entry registry_entry in
      let diagnostic =
        Keeper_status_runtime.keeper_diagnostic_json
          ~meta
          ~lifecycle ~history_items:[] ~now_ts
      in
      (* One keeper is described by four separate readings, and each row
         carries its own field for one of them rather than a single word that
         answers for all four:

           phase        lifecycle state machine  - which cell it is in
           health       phase and turn history   - is it running, has it turned,
                                                   are its turns failing
           paused       operator override        - did a person stop it
           next_action  what to do about it      - already derived from health

         [status] is the display word for [health] ({!Keeper_status_runtime.
         keeper_surface_status}). Both are published so a reader compares the
         reading, not the word.

         The diagnostic already carries health and next_action; this only stops
         discarding them. *)
      let status = Keeper_status_runtime.keeper_surface_status ~diagnostic in
      let health =
        Keeper_status_runtime.keeper_health_to_string
          (Keeper_status_runtime.keeper_diagnostic_health
             ~diagnostic
             ~source:"keeper_list_row")
      in
      let phase =
        match registry_phase with
        | Some p -> Keeper_state_machine.phase_to_string p
        | None -> "offline"
      in
      let runtime_path_rest =
        match request with
        | Delegate_candidate rest -> walk_rest_json rest
        | List_row _ ->
          runtime_path_rest_json ~keeper_name:meta.name ~now:now_ts
            (Keeper_meta_contract.runtime_id_of_meta meta)
      in
      match request with
      (* Registration can end after the queue was sampled for this name. *)
      | Delegate_candidate _ when Option.is_none registry_entry -> None
      | List_row Roster_row | Delegate_candidate _ ->
        Some
          (`Assoc
            [ ("name", `String meta.name)
            ; ("status", `String status)
            ; ("phase", `String phase)
            ; ("health", `String health)
            ; ("paused", `Bool meta.paused)
            ; ("runtime_path_rest", runtime_path_rest)
            ])
      | List_row Detail_row ->
      (* A turn or fiber cause leads; a failing workspace heartbeat shows
         when there is no cause. The same order picks [runtime_blocker]. *)
      let last_failure =
        Option.bind registry_entry (fun entry ->
          let at_json = Option.fold ~none:`Null ~some:(fun value -> `Float value) in
          match entry.Keeper_registry.last_failure_reason, entry.Keeper_registry.heartbeat_failure with
          | Some reason, (Some _ | None) ->
            Some
              (`Assoc
                [ ("cause", `String (keeper_failure_cause reason))
                ; ("at_unix", at_json entry.Keeper_registry.last_failure_at)
                ])
          | None, Some heartbeat ->
            Some
              (`Assoc
                [ ("cause", `String "heartbeat")
                ; ("at_unix", at_json (Some heartbeat.Keeper_registry.last_failed_at))
                ])
          | None, None -> None)
      in
      (* Shown exactly while health reads failing: the Running phase and a
         failure observation. *)
      let failing_since =
        match lifecycle with
        | Some
            { Keeper_registry.Lifecycle_reading.phase = Running
            ; failure = Keeper_registry.Failure_observed { since = Some at }
            } -> `Float at
        | Some
            { Keeper_registry.Lifecycle_reading.phase = Running
            ; failure =
                (Keeper_registry.Failure_observed { since = None }
                | Keeper_registry.No_failure_observed)
            }
        | Some
            { Keeper_registry.Lifecycle_reading.phase =
                Offline | Draining | Paused | Stopped | Crashed | Restarting
            ; failure = (Keeper_registry.Failure_observed _ | Keeper_registry.No_failure_observed)
            }
        | None -> `Null
      in
      (* The run of failed turns behind a failing row: how many, and when it
         began. The durable store keeps the count and not the start, so a
         streak restored at registration has [since] null. [failing_since]
         cannot say that: it also takes a heartbeat failure's start, so it
         can carry a time while this streak's start is not known. Sent while
         the phase is Running, when health reads failing. *)
      let turn_failure_streak =
        match registry_entry with
        | Some
            { Keeper_registry.phase = Running
            ; turn_failure_streak = Some { count; since }
            ; _
            } ->
          `Assoc
            [ "count", `Int count
            ; ( "since"
              , match since with
                | Some at -> `Float at
                | None -> `Null )
            ]
        | Some { Keeper_registry.phase = Running; turn_failure_streak = None; _ }
        | Some
            { Keeper_registry.phase =
                Offline | Draining | Paused | Stopped | Crashed | Restarting
            ; turn_failure_streak = Some _ | None
            ; _
            }
        | None -> `Null
      in
      let recent_turns =
        Keeper_turn_pulse.recent_turns_json
          ~base_path:config.Workspace.base_path
          ~keeper_name:meta.name
      in
      let runtime_blocker =
        (match
           Option.bind registry_entry (fun entry ->
             Keeper_status_bridge.runtime_blocker_observation_of_entry
               ~latest_receipt:(fun () ->
                 Keeper_execution_receipt.read_latest_receipt config meta.name)
               entry)
         with
         | Some _ as registry -> registry
         | None -> Keeper_status_bridge.sandbox_lane_blocker_observation config meta)
        |> Option.map
             (fun (observation : Keeper_status_bridge.runtime_blocker_observation) ->
                observation.surface)
      in
      let runtime_blocker_summary =
        Option.map (fun blocker -> Lazy.force blocker.Keeper_status_bridge.summary)
          runtime_blocker
      in
      (* The machine wire a human-sentence summary replaced. The TUI draws it
         dimmed under the sentence, so the row carries it beside the summary. *)
      let runtime_blocker_signature =
        Option.bind runtime_blocker (fun blocker -> blocker.Keeper_status_bridge.signature)
      in
      let latest_receipt = Keeper_execution_receipt.latest_json config meta.name in
      let runtime_lane_observation =
        match latest_receipt with
        | None -> `Null
        | Some receipt ->
          Keeper_execution_receipt.runtime_lane_observation_of_receipt_json receipt
          |> Keeper_execution_receipt.runtime_lane_observation_to_yojson
      in
      let disposition =
        Option.bind latest_receipt Keeper_execution_receipt.receipt_operator_disposition
      in
      let operator_disposition, operator_disposition_reason =
        match disposition with
        | Some (kind, reason) ->
            ( `String (Keeper_execution_receipt.operator_disposition_kind_to_string kind)
            , `String (Keeper_execution_receipt.operator_disposition_reason_to_string reason) )
        | None -> (`Null, `Null)
      in
      let keepalive_running =
        Keeper_status_runtime.keepalive_running_of_phase registry_phase
      in
      (* A supervisor restart clears the failure reason and keeps the turn
         streak, and an operator interrupt replaces the reason without
         touching it. Health still reads failing from the streak then, so
         the streak is the fault the row's verdict reads whenever the
         blocker left is none or one nobody ends. *)
      let streak_fault =
        match registry_entry with
        | Some
            { Keeper_registry.phase = Running
            ; turn_failure_streak = Some { count; since = _ }
            ; _
            } ->
          Keeper_status_bridge_blocker.runtime_blocker_surface_of_failure_reason
            ~latest_receipt:(fun () ->
              Keeper_execution_receipt.read_latest_receipt config meta.name)
            (Keeper_registry.Turn_consecutive_failures count)
        | Some
            { Keeper_registry.phase =
                Offline | Draining | Paused | Stopped | Crashed | Restarting
            ; turn_failure_streak = Some _ | None
            ; _
            }
        | Some { Keeper_registry.phase = Running; turn_failure_streak = None; _ }
        | None -> None
      in
      let fault =
        match runtime_blocker with
        | Some { Keeper_status_bridge.blocker_class; _ } ->
          (match Keeper_status_bridge_blocker.owner_of_class blocker_class with
           | Keeper_status_bridge_blocker.Owner_next_attempt
           | Keeper_status_bridge_blocker.Owner_person -> runtime_blocker
           | Keeper_status_bridge_blocker.Owner_nobody ->
             (match streak_fault with
              | Some _ -> streak_fault
              | None -> runtime_blocker))
        | None -> streak_fault
      in
      let attention =
        Keeper_status_bridge_blocker.attention_of_blocker
          ~disposition
          ~wakes_on_its_own:(keepalive_running && not meta.paused)
          fault
      in
      (* The action the diagnostic already derived. Absent means the diagnostic
         did not name one, which is a different thing from "nothing to do", so
         it publishes as null rather than as an empty string. *)
      let next_action =
        Json_util.string_opt_to_json
          (Json_util.get_string diagnostic "next_action_path")
      in
      let context_obs_fields =
        Keeper_context_observation_projection.context_fields
          ~config
          ~keeper_name:meta.name
          ~current_trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
      in
      let group_json = Json_util.string_opt_to_json (Option.join profile_group) in
      Some
        (`Assoc (
          [
            ("runtime_class", `String runtime_class); ("name", `String meta.name);
            ("group", group_json);
            ("meta", keeper_brief_meta_json meta);             ("status", `String status); ("phase", `String phase);
            ("health", `String health);
            ("paused", `Bool meta.paused);
            ("next_action", next_action);
            ("last_failure", Option.value last_failure ~default:`Null);
            ("runtime_blocker_summary", Json_util.string_opt_to_json runtime_blocker_summary);
            ("runtime_blocker_signature", Json_util.string_opt_to_json runtime_blocker_signature);
            ("attention", Keeper_status_bridge_blocker.attention_to_yojson attention);
            ("runtime_lane_observation", runtime_lane_observation);
            ("runtime_path_rest", runtime_path_rest);
            ("operator_disposition", operator_disposition);
            ("operator_disposition_reason", operator_disposition_reason);
            ("failing_since", failing_since);
            ("turn_failure_streak", turn_failure_streak);
            ("recent_turns", recent_turns);
            ("keepalive_running", `Bool keepalive_running);
            ("activation_mode", Keeper_activation_mode.to_yojson meta.activation_mode);
            ("runtime_id", `String (Keeper_meta_contract.runtime_id_of_meta meta));
            ("created_at", `String meta.created_at); ("updated_at", `String meta.updated_at);
          ]
          @ context_obs_fields))

let keeper_list_row_json_of_shape ~shape ~runtime_class config name =
  keeper_row_json ~request:(List_row shape) ~runtime_class config name

(* The delegate source is an agent operation without a person caller.
   A direct turn of a person Keeper requires that caller. Do not materialize
   a person's runtime (including its account home) to compare targets.
   Resolve an operator's lane once, before the generic failure-wait
   fallback could show a missing route as serving. *)
let delegate_roster config keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Active_person_keeper _ | Owner_disabled _ | Unregistered_keeper | Authz_uncertain -> None
  | Registered_operator_keeper ->
    Option.bind (Keeper_meta_contract.runtime_route_of_keeper_name keeper_name)
      (fun assignment ->
         match Runtime.resolve_assignment_for_keeper ~keeper_name assignment with
         | `Missing | `Unavailable _ -> None
         | `Lane lane ->
           let rest =
             Keeper_turn_driver.resolved_lane_walk_rest ~keeper_name
               ~spill:Runtime.Operator_keeper_spill ~now:(Time_compat.now ()) lane
           in
           Option.bind rest (fun rest ->
             keeper_row_json ~request:(Delegate_candidate rest) ~runtime_class:"keeper"
               config keeper_name))

let keeper_delegate_targets_body ~config args =
  Keeper_delegate_targets.body ~config ~read_roster:(delegate_roster config) args

let keeper_list_row_json ~runtime_class config name =
  keeper_list_row_json_of_shape ~shape:Detail_row ~runtime_class config name

let with_keeper_name args name =
  match args with
  | `Assoc fields ->
      `Assoc (("name", `String name) :: List.remove_assoc "name" fields)
  | other -> other

(* ctx-free body for keeper_dispatch_ref path. *)
let prepare_passive_keeper_identity_config ~(config : Workspace.config) ~(agent_name : string) args =
  let requested_name =
    match String.trim (get_string args "name" "") with
    | "" -> String.trim agent_name
    | name -> name
  in
  if String.equal requested_name "" then
    Ok args
  else
    let* resolved =
      read_meta_resolved config requested_name
      |> Result.map_error (fun err -> Printf.sprintf "%s" err)
    in
    match resolved with
    | None -> Ok args
    | Some (_resolved_name, meta) -> Ok (with_keeper_name args meta.name)
let handle_keeper_up ?judged_keeper ctx args : tool_result =
  with_keeper_startup_gate (fun () -> execute_keeper_up ?judged_keeper ctx args)

(* Ctx-free body for [masc_keeper_up]: construct a fresh keeper context
   from threaded Eio resources and delegate to the existing
   [Turn.handle_keeper_up] (via execute_keeper_up). *)
let keeper_up_body
      ?judged_keeper
      ~(config : Workspace.config)
      ~(agent_name : string)
      ~(sw : Eio.Switch.t)
      ~(clock : float Eio.Time.clock_ty Eio.Resource.t)
      ~(publication_recovery_provider :
          Keeper_publication_recovery_availability.provider)
      ?proc_mgr
      ?net
      args : tool_result =
  let keeper_ctx : _ Keeper_types_profile.context =
    { config
    ; agent_name
    ; sw
    ; clock
    ; proc_mgr
    ; net
    ; publication_recovery_provider
    }
  in
  with_keeper_startup_gate (fun () -> execute_keeper_up ?judged_keeper keeper_ctx args)
;;
(* ctx-free body for keeper_dispatch_ref path. *)
let keeper_status_body ~(config : Workspace.config) ~(agent_name : string) args : tool_result =
  match
    let* prepared_args =
      prepare_passive_keeper_identity_config ~config ~agent_name args
    in
    let result =
      Keeper_status_detail.handle_keeper_status_config
        ~config
        ~agent_name
        prepared_args
    in
    if not (tool_result_success result) then
      Ok result
    else
      let json =
        Tool_result.data result |> annotate_keeper_json ~runtime_class:"keeper"
      in
      Ok (tool_result_ok_data json)
  with
  | Ok result -> result
  | Error err -> tool_result_error ~class_:Tool_result.Runtime_failure err

let handle_keeper_status ctx args : tool_result =
  keeper_status_body ~config:ctx.config ~agent_name:ctx.agent_name args
(* ctx-free body for keeper_dispatch_ref path. *)
let keeper_name_lookup_candidates raw_name =
  let trimmed = String.trim raw_name in
  if String.equal trimmed "" then [] else [ trimmed ]

(* Resolution carries the meta it read. The name-only shape
   below discarded it, which forced the preflight one call later to read the
   same keeper again from disk — two reads per submitted message for one
   question. Effective meta (TOML overlay) is read here because the only
   downstream consumer of the carried meta is the runtime-id preflight,
   which must see overlay-owned fields. *)
let resolve_keeper_config ~(config : Workspace.config) name =
  let name = String.trim name in
  let rec loop = function
    | [] -> Error (Keeper_turn_setup.keeper_absent_detail ~config name)
    | candidate :: rest ->
        let* resolved = read_effective_meta_resolved config candidate in
        (match resolved with
         | Some (resolved_name, meta) -> Ok (resolved_name, meta)
         | None -> loop rest)
  in
  loop (keeper_name_lookup_candidates name)

let resolve_keeper_name_string_config ~(config : Workspace.config) name =
  Result.map fst (resolve_keeper_config ~config name)

let resolve_keeper_name_config ?judged_keeper ~(config : Workspace.config) args =
  match judged_keeper with
  | Some k ->
    let name = Keeper_id.Keeper_name.to_string k in
    let* resolved = read_effective_meta_resolved config name in
    (match resolved with
     | Some (resolved_name, _meta) -> Ok resolved_name
     | None -> Error (Keeper_turn_setup.keeper_absent_detail ~config name))
  | None ->
    resolve_keeper_name_string_config
      ~config
      (get_string args "name" "")


let resolve_keeper ctx message =
  resolve_keeper_config
    ~config:ctx.config
    (Keeper_invocation_contract.direct_message_target_name message)

type direct_reply_decode_error =
  | Turn_outcome_decode_error of Keeper_turn_outcome.decode_error
  | Visible_reply_missing_reply

let direct_reply_decode_error_to_string = function
  | Turn_outcome_decode_error error ->
    Keeper_turn_outcome.decode_error_to_string error
  | Visible_reply_missing_reply ->
    "keeper reply payload is missing reply for visible_reply"
;;

let direct_reply_projection json =
  match Keeper_turn_outcome.of_reply_payload (Some json) with
  | Ok Keeper_turn_outcome.Visible_reply ->
    (match Json_util.get_string json "reply" with
     | Some reply ->
       Ok
         (Keeper_chat_blocks.connector_projection
            ~turn_outcome:Keeper_turn_outcome.Visible_reply
            ~reply:(Some reply))
     | None -> Error Visible_reply_missing_reply)
  | Ok
      (( Keeper_turn_outcome.Continuation_checkpoint
       | Keeper_turn_outcome.Input_restart
       | Keeper_turn_outcome.Terminal_effect_settled
       | Keeper_turn_outcome.Awaiting_gate_approval
       | Keeper_turn_outcome.No_visible_reply ) as turn_outcome) ->
    Ok
      (Keeper_chat_blocks.connector_projection
         ~turn_outcome
         ~reply:(Json_util.get_string json "reply"))
  | Error error -> Error (Turn_outcome_decode_error error)
;;

let owner_operation_error_code error =
  Keeper_chat_public_error.(code (of_command_error error))
;;

let operation_payload_error ~class_ code detail =
  Payload_error
    ( class_
    , `Assoc
        [ "error", `String code
        ; "message", `String detail
        ] )
;;

let operation_id_of_invocation_ref invocation_ref =
  let canonical =
    Tool_invocation_ref.to_yojson invocation_ref |> Yojson.Safe.to_string
  in
  let digest = Agent_core_sha256.(digest_string canonical |> to_hex) in
  "kmsg-" ^ String.sub digest 0 32
;;

(* Who submits a masc_keeper_msg or
   masc_keeper_delegate operation. It decides the sender the recipient's
   transcript and Librarian see, and whether the recipient's turn is Keeper
   work that runs without the tool approval gate (#55029).

   - [Own_turn]: a Keeper's own running turn, reaching these tools through
     [Keeper_dispatch_ref] with the caller the in-process tool runtime made
     from that turn's meta.
   - [Named_caller]: everyone else -- an MCP client, an HTTP route, the
     dashboard -- with the name it gave or its route resolved. It is never a
     sender Keeper, even when the name is a registered Keeper's. MCP takes
     the request's [_agent_name]; with auth off, with no
     token required, or with the internal Keeper token and the
     [x-masc-keeper-name] header its holder chooses, nothing binds that name
     to the caller. The recipient records the request as an agent session
     under that name, neither the operator's nor a Keeper's: the Agent
     surface without a sender Keeper says so
     ([Server_routes_http_keeper_stream.request_sender_of_source]). *)
type submitter =
  | Own_turn of Keeper_dispatch_ref.Turn_caller.t
  | Named_caller of string

let submitter_name = function
  | Own_turn caller -> Keeper_dispatch_ref.Turn_caller.keeper_name caller
  | Named_caller name -> name
;;

let sender_keeper_of_submitter = function
  | Own_turn caller -> Keeper_dispatch_ref.Turn_caller.sender caller
  | Named_caller _ -> None
;;

(* Where the answer goes. A Keeper that delegates or messages another Keeper is
   the reader of the reply and reads it from its own queue, so it names itself
   as the destination. Everyone else — an operator or an agent driving the tool
   over HTTP — keeps the dashboard thread, which is where they are watching. *)
let delegate_continuation_channel ~(config : Workspace.config) ~submitted_by =
  if String.equal (String.trim submitted_by) ""
  then None
  else if not (Keeper_registry.is_registered ~base_path:config.base_path submitted_by)
  then None
  else (
    match Keeper_continuation_channel.keeper ~keeper_name:submitted_by with
    | Ok channel -> Some channel
    | Error message ->
      invalid_arg
        (Printf.sprintf
           "keeper delegate: registered Keeper %S has no continuation channel: %s"
           submitted_by
           message))
;;

let submit_agent_operation
      ?continuation_channel
      ?operation_id_raw
      ~submitter
      ~keeper_name
      ~message
      ~user_blocks
      ~turn_instructions
      ~surface_context
      ~attachments
      ctx
  =
  let ( let* ) = Result.bind in
  let submitted_by = submitter_name submitter in
  let operation_id_raw =
    Option.value
      operation_id_raw
      ~default:(Random_id.prefixed ~prefix:"kmsg-" ~bytes:16)
  in
  let* operation_id =
    Keeper_owner.Chat_operation.Operation_id.of_string operation_id_raw
    |> Result.map_error (operation_payload_error ~class_:Tool_result.Policy_rejection "invalid_input")
  in
  let thread_id = Ag_ui.keeper_thread_id keeper_name in
  let* continuation_channel =
    match continuation_channel with
    | Some continuation_channel -> Ok continuation_channel
    | None ->
      let keeper_channel =
        if String.equal (String.trim submitted_by) (String.trim keeper_name)
        then None
        else delegate_continuation_channel ~config:ctx.config ~submitted_by
      in
      (match keeper_channel with
       | Some keeper_channel -> Ok keeper_channel
       | None ->
         Keeper_continuation_channel.dashboard ~thread_id
         |> Result.map_error
              (operation_payload_error ~class_:Tool_result.Policy_rejection "invalid_input"))
  in
  let* source =
    Keeper_chat_operation_payload.source_to_json
      ~submitted_by
      ~thread_id
      ~continuation_channel
      ~surface:Surface_ref.Agent
      ~channel:"agent"
      ~channel_user_id:""
      ~channel_user_name:""
      ~channel_workspace_id:""
      ~conversation_id:None
      ~external_message_id:None
      ~workspace_id:None
      ~extra_mentions:[]
      ~sender_keeper:(sender_keeper_of_submitter submitter)
      ~user_row_origin:Keeper_chat_store.Needs_append
    |> Result.map_error (operation_payload_error ~class_:Tool_result.Policy_rejection "invalid_input")
  in
  let input =
    Keeper_chat_operation_payload.input_to_json
      ~message
      ~user_blocks
      ~turn_instructions
      ~surface_context
      ~attachments
  in
  match
    Keeper_owner_registry.submit_operation
      ~base_path:ctx.config.base_path
      ~keeper_name
      ~operation_id
      ~source
      ~input
  with
  | Ok acceptance -> Ok acceptance
  | Error error ->
    Error
      (operation_payload_error ~class_:Tool_result.Runtime_failure
         (owner_operation_error_code error)
         (Keeper_owner_registry.command_error_to_string error))
;;

(* Whole seconds the target Keeper's live turn has run. A queued operation starts
   after that turn ends, so this is what the submitter can learn about the wait.
   The turn's age is a fact read from the registry, and the field only shows it:
   whether to wait, cancel or send the work to another Keeper stays with the caller.

   No field while the target is between turns or is not registered, so a result
   without it means the target is idle. *)
let target_turn_age_fields ~now ~base_path ~keeper_name =
  match Keeper_delegate_targets.presence ~now ~base_path keeper_name with
  | Keeper_delegate_targets.In_turn { age_s } -> [ "target_turn_age_s", `Int age_s ]
  | Keeper_delegate_targets.Not_registered | Keeper_delegate_targets.Between_turns -> []
;;

let tool_result_of_operation_acceptance
      ?(extra = [])
      (acceptance : Keeper_owner.operation_acceptance)
  =
  tool_result_ok_data
    (`Assoc
       ([ "operation_id",
          `String
            (Keeper_owner.Chat_operation.Operation_id.to_string
               acceptance.operation.operation_id)
        ; "state",
          `String
            (Keeper_owner.Chat_operation.state_to_string acceptance.operation.state)
        ; "queued_count", `Int acceptance.queued_count
        ; "existing", `Bool acceptance.existing
        ]
        @ extra))
;;

let submit_keeper_msg ?continuation_channel ~submitter ctx message =
  let* name, meta =
    (* The caller named a keeper that is not there. *)
    message_error ~class_:Tool_result.Workflow_rejection (resolve_keeper ctx message)
  in
  let* message =
    Keeper_invocation_contract.direct_message_with_keeper_name message name
    |> Result.map_error Keeper_invocation_contract.request_error_to_string
    |> message_error ~class_:Tool_result.Policy_rejection
  in
  let* message =
    message_error ~class_:Tool_result.Workflow_rejection
      (Turn.preflight_keeper_msg_resolved
         ~base_path:ctx.config.base_path
         ~meta
         message)
  in
  let* acceptance = submit_agent_operation
    ?continuation_channel
    ~submitter
    ~keeper_name:name
    ~message:(Keeper_invocation_contract.direct_message_prompt message)
    ~user_blocks:(Keeper_invocation_contract.direct_message_user_blocks message)
    ~turn_instructions:
      (Keeper_invocation_contract.direct_message_turn_instructions message)
    ~surface_context:
      (Keeper_invocation_contract.direct_message_surface_context message)
    ~attachments:(Keeper_invocation_contract.direct_message_attachments message)
    ctx
  in
  Ok (name, acceptance)
;;

let handle_keeper_msg ?continuation_channel ~submitter ctx message : tool_result =
  match submit_keeper_msg ?continuation_channel ~submitter ctx message
  with
  | Ok (_keeper_name, acceptance) -> tool_result_of_operation_acceptance acceptance
  | Error error -> tool_result_of_handler_error error
;;

let handle_keeper_delegate ?invocation_ref ?judged_keeper ~submitter ctx args =
  let args =
    match judged_keeper with
    | Some k -> Keeper_tool_access.with_judged_keeper_arg ~argument:"target" ~keeper_name:k args
    | None -> args
  in
  match
    let* request =
      Keeper_invocation_contract.request_of_json args
      |> Result.map_error Keeper_invocation_contract.request_error_to_string
      |> message_error ~class_:Tool_result.Policy_rejection
    in
    let* request =
      message_error ~class_:Tool_result.Policy_rejection
        (Turn.preflight_keeper_delegate ctx request)
    in
    let references = Keeper_invocation_contract.artifacts request in
    let* blobs = List.fold_left (fun result reference ->
      let* blobs = result in
      Keeper_peer_artifact.fetch ~config:ctx.config reference
      |> Result.map (fun (fetched : Keeper_peer_artifact.fetched) -> fetched.blob :: blobs)
      |> Result.map_error (fun error ->
        Message_error (Keeper_peer_artifact.fetch_error_class error,
                       Keeper_peer_artifact.fetch_error_to_string error))) (Ok []) references in
    let message = match references with
      | [] -> Keeper_invocation_contract.prompt request
      | _ -> Keeper_invocation_contract.prompt request ^ "\n\nExported peer artifacts (materialize with keeper_artifact_transfer into your own relative path):\n"
          ^ Yojson.Safe.to_string (`List (List.map Keeper_peer_artifact_ref.to_json references)) in
    let keeper_name = Keeper_invocation_contract.target_name request in
    (* Read before the submit. A target that is idle starts this operation at once,
       and that turn is not a wait the submitter needs to hear about. *)
    let target_turn_age =
      target_turn_age_fields
        ~now:(Time_compat.now ())
        ~base_path:ctx.config.base_path
        ~keeper_name
    in
    let* acceptance =
      submit_agent_operation
        ?operation_id_raw:(Option.map operation_id_of_invocation_ref invocation_ref)
        ?continuation_channel:
          (delegate_continuation_channel
             ~config:ctx.config
             ~submitted_by:(submitter_name submitter))
        ~submitter
        ~keeper_name
        ~message
        ~user_blocks:[]
        ~turn_instructions:None
        ~surface_context:None
        ~attachments:[]
        ctx
    in
    Ok (acceptance, target_turn_age, blobs)
  with
  | Ok (acceptance, target_turn_age, blobs) ->
    (* The message names each artifact by sha256 alone, which the blob GC does
       not count as a reference. This call's ledger row keeps the blobs alive
       for as long as the ledger keeps the row (the operator retention
       window), not until the receiver materializes them. *)
    tool_result_of_operation_acceptance ~extra:target_turn_age acceptance
    |> Tool_result.with_retained_artifacts blobs
  | Error error -> tool_result_of_handler_error error
;;

(* Raw-args boundary for masc_keeper_msg, mirroring [handle_keeper_delegate]'s
   args decode so both dispatch tables (Keeper_tool_surface.dispatch and
   Keeper_dispatch_ref.dispatch) can register it the same way. Target
   resolution, preflight, and submission stay inside [handle_keeper_msg]. *)
let handle_keeper_msg_from_args ?judged_keeper ~submitter ctx args : tool_result =
  let keeper_name =
    match judged_keeper with
    | Some k -> Keeper_id.Keeper_name.to_string k
    | None -> get_string args "name" ""
  in
  match
    Keeper_invocation_contract.direct_message
      ~media_store:(Tool_blob_media_store.of_base_path ~base_path:ctx.config.Workspace.base_path)
      ~keeper_name
      ~prompt:(get_string args "message" "")
      ~direct_reply:true
      ~channel:""
      ~user_blocks:[]
      ~attachments:[]
      ()
    |> Result.map_error Keeper_invocation_contract.request_error_to_string
    |> message_error ~class_:Tool_result.Policy_rejection
  with
  | Ok message -> handle_keeper_msg ~submitter ctx message
  | Error error -> tool_result_of_handler_error error
;;

let invalid_operation_input detail =
  `Assoc
    [ "error", `String Keeper_chat_public_error.(code Invalid_input)
    ; "message", `String detail
    ]
;;

(* The target name and operation id an operation lookup names, or the detail
   of what is wrong with it. *)
let operation_reference_of_json args =
  let invalid detail = Error detail in
  match args with
  | `Assoc fields ->
    let keys = List.map fst fields |> List.sort String.compare in
    if keys <> [ "operation_id"; "target" ]
    then invalid "operation lookup requires exactly operation_id and target"
    else
      (match
         Keeper_invocation_contract.target_of_json (List.assoc "target" fields),
         List.assoc "operation_id" fields
       with
       | Error error, _ ->
         invalid (Keeper_invocation_contract.request_error_to_string error)
       | Ok target, `String operation_id ->
         (match
            Keeper_owner.Chat_operation.Operation_id.of_string operation_id
          with
          | Ok operation_id ->
            Ok
              ( Keeper_invocation_contract.target_name_of_target target
              , operation_id )
          | Error detail -> invalid detail)
       | Ok _, _ -> invalid "operation_id must be a string")
  | _ -> invalid "operation lookup must be an object"
;;

let operation_reference_arg args =
  Result.map_error invalid_operation_input (operation_reference_of_json args)
;;

let operation_target_arg args =
  match args with
  | `Assoc [ ("target", target) ] ->
    Keeper_invocation_contract.target_of_json target
    |> Result.map Keeper_invocation_contract.target_name_of_target
    |> Result.map_error (fun error ->
      `Assoc
        [ "error", `String Keeper_chat_public_error.(code Invalid_input)
        ; "message",
          `String (Keeper_invocation_contract.request_error_to_string error)
        ])
  | _ ->
    Error
      (`Assoc
         [ "error", `String Keeper_chat_public_error.(code Invalid_input)
         ; "message", `String "operation list requires exactly target"
         ])
;;

let owner_command_error_data error =
  let class_ =
    match error with
    | Keeper_owner_registry.Command_rejected (Keeper_owner.Operation_rejected error) ->
      if Keeper_owner.operation_error_kind error = Keeper_owner.Operation_not_queued
      then Tool_result.Workflow_rejection
      else Tool_result.Runtime_failure
    | Command_rejected
        (Owner_stopping | Owner_closed | Store_unavailable _ | Store_fenced _ | Reducer_rejected _)
    | Command_lookup_failed _ | Command_lifecycle_reserved _ ->
      Tool_result.Runtime_failure
  in
  ( class_
  , `Assoc
      [ "error", `String (owner_operation_error_code error)
      ; "message",
        `String (Keeper_owner_registry.command_error_to_string error)
      ] )
;;

let owner_command_error_result error =
  let class_, data = owner_command_error_data error in
  tool_result_error_data ~class_ data
;;

let own_operation_error_data = function
  | Keeper_delegate_own_operation.Owner_command_failed error ->
    owner_command_error_data error
  | Keeper_delegate_own_operation.Source_unreadable detail ->
    ( Tool_result.Dependency_unavailable
    , `Assoc
        [ "error", `String Keeper_chat_public_error.(code Store_unreadable)
        ; "message", `String detail
        ] )
;;

(* The refusal of a reference that names no operation its caller submitted to
   the target. [beginning] counts the caller's operations only, so no field
   here depends on another caller's. The full id goes under [operation_id], the
   argument name the next call takes. *)
let not_own_operation_data
      ~keeper_name
      ~given
      (beginning : Keeper_chat_operation_store.id_prefix_match)
  =
  let given = Keeper_owner.Chat_operation.Operation_id.to_string given in
  let missed =
    Printf.sprintf "No operation you submitted to %s has the id %s." keeper_name given
  in
  let explanation, named_operation =
    match beginning with
    | Keeper_chat_operation_store.No_counted_operation ->
      ( "Only operations you submitted to that Keeper are found, each by its whole \
         operation_id as returned when it was submitted."
      , [] )
    | Keeper_chat_operation_store.One_counted_operation operation_id ->
      let operation_id =
        Keeper_owner.Chat_operation.Operation_id.to_string operation_id
      in
      ( Printf.sprintf
          "An operation you submitted to %s has an id that begins with it: %s. If \
           that is the operation you meant, send %s as operation_id."
          keeper_name
          operation_id
          operation_id
      , [ "operation_id", `String operation_id ] )
    | Keeper_chat_operation_store.Several_counted_operations ->
      ( Printf.sprintf
          "More than one operation you submitted to %s has an id that begins with it, \
           so it names no single operation. operation_id is read whole."
          keeper_name
      , [] )
  in
  let beginning_fields =
    match Keeper_delegate_own_operation.error_kind beginning with
    | None -> []
    | Some error_kind ->
      [ "error_kind", `String error_kind; "given", `String given ]
      @ named_operation
      @ [ "target", `String keeper_name ]
  in
  ( Tool_result.Workflow_rejection
  , `Assoc
      ([ "error", `String Keeper_chat_public_error.(code Unknown_operation)
       ; "message", `String (missed ^ " " ^ explanation)
       ]
       @ beginning_fields) )
;;

let completed_delegate_reply ~base_dir ~keeper_name ~delivery_key ~outcome_ref =
  Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
  let unavailable reason =
    `Assoc [ "status", `String "unavailable"; "reason", `String reason ]
  in
  match Ids.Turn_ref.of_string outcome_ref with
  | None -> unavailable "invalid_outcome_ref"
  | Some turn_ref ->
    let replies_of_messages messages =
      let transcript = Keeper_chat_store.transcript_of_messages messages ~turn_ref in
      List.filter_map
        (fun (message : Keeper_chat_store.chat_message) ->
          match message.role, message.delivery_provenance with
          | Keeper_chat_store.Role.Assistant,
            Some { Keeper_chat_delivery_identity.transcript_slot =
                     Keeper_chat_delivery_identity.Terminal_result; delivery_key = observed_key }
            when Keeper_chat_delivery_identity.delivery_key_equal delivery_key observed_key ->
            Some (`Assoc [ "message_id", `String message.id
                         ; "text", `String message.content
                         ; "blocks", (match message.blocks with
                             | None -> `Null
                             | Some blocks -> Keeper_chat_blocks.blocks_to_yojson blocks) ])
          | ( Keeper_chat_store.Role.User
            | Keeper_chat_store.Role.System
            | Keeper_chat_store.Role.Request_failure
            | Keeper_chat_store.Role.Tool ), _ -> None
          | Keeper_chat_store.Role.Assistant,
            ( None
            | Some
                { Keeper_chat_delivery_identity.transcript_slot =
                    ( Keeper_chat_delivery_identity.Accepted_user
                    | Keeper_chat_delivery_identity.Tool_call _
                    | Keeper_chat_delivery_identity.Tool_delivery _
                    | Keeper_chat_delivery_identity.Terminal_result
                    | Keeper_chat_delivery_identity.Settled_failure
                    | Keeper_chat_delivery_identity.Approval_request
                    | Keeper_chat_delivery_identity.Approval_resolution
                    | Keeper_chat_delivery_identity.Approval_replay
                    | Keeper_chat_delivery_identity.Approval_replay_correction
                    | Keeper_chat_delivery_identity.Approval_continuation
                    | Keeper_chat_delivery_identity.Autonomous_input_binding _ )
                ; _
                } ) -> None)
        transcript.assistant
    in
    (* Check the bounded recent tail window first to avoid scanning the entire
       multi-MB chat JSONL on every delegate completion lookup; only fall back
       to [load_all_result] when the delegate reply predates the tail window. *)
    let replies_result =
      match Keeper_chat_store.load_result ~base_dir ~keeper_name with
      | Ok tail_messages ->
        (match replies_of_messages tail_messages with
         | _ :: _ as replies -> Ok replies
         | [] ->
           Keeper_chat_store.load_all_result ~base_dir ~keeper_name
           |> Result.map replies_of_messages)
      | Error _ ->
        Keeper_chat_store.load_all_result ~base_dir ~keeper_name
        |> Result.map replies_of_messages
    in
    (match replies_result with
     | Error _ -> unavailable "chat_store_unavailable"
     | Ok replies ->
       match replies with
       | [] -> unavailable "reply_not_found"
       | _ ->
         `Assoc [ "status", `String "available"
                ; "turn_ref", `String (Ids.Turn_ref.to_string turn_ref)
                ; "replies", `List replies ]))
;;

let keeper_completion_wake_notice =
  "Its reply is put in your event queue and wakes you when it ends; asking again \
   returns only this state"
;;

(* A Keeper that delegated work gets the reply on its own event queue and is
   woken for it ([Keeper_delegate_completion_wake.deliver]), and the tool
   description says so. Over 2026-11-14..15 one Keeper still asked
   [masc_keeper_delegate_status_many] 2,354 times about 13 operations, 1,000
   times inside one 118-minute turn. A Keeper that is polling reads the answer
   and may not read the description, so a still-pending answer says it too.
   Only an operation whose reply is routed to a Keeper says it: for any other
   channel nothing is queued for the reader and the line would be false.
   [delegate_status_read] has already read this source to check ownership, so
   the [Error] arm is not reached from there. *)
let completion_wake_fields (operation : Keeper_owner.Chat_operation.t) =
  match Keeper_chat_operation_payload.source_of_json operation.source with
  | Error _ -> []
  | Ok { Keeper_chat_operation_payload.continuation_channel; _ } ->
    (match continuation_channel with
     | Keeper_continuation_channel.Keeper _ ->
       [ "on_completion", `String keeper_completion_wake_notice ]
     | Keeper_continuation_channel.Dashboard _
     | Keeper_continuation_channel.Discord _
     | Keeper_continuation_channel.Slack _
     | Keeper_continuation_channel.Telegram _
     | Keeper_continuation_channel.Imessage _
     | Keeper_continuation_channel.Gate _
     | Keeper_continuation_channel.Unrouted _ -> [])
;;

(* The read of one operation. The tool that reads one and the tool that reads
   several both return this, so an operation reads the same either way. A
   failure is the class and the error object the single-operation tool
   returns. *)
let delegate_status_read ~(config : Workspace.config) ~caller (keeper_name, operation_id) =
  match
    Keeper_delegate_own_operation.find
      ~base_path:config.base_path
      ~caller
      ~keeper_name
      operation_id
  with
  | Error error -> Error (own_operation_error_data error)
  | Ok (Keeper_delegate_own_operation.Not_own beginning) ->
    Error (not_own_operation_data ~keeper_name ~given:operation_id beginning)
  | Ok (Keeper_delegate_own_operation.Own operation) ->
       let operation_json = Keeper_owner.Chat_operation.to_status_json operation in
       let data =
         match operation.state, operation_json with
         | Keeper_owner.Chat_operation.Succeeded { outcome_ref; _ }, `Assoc fields ->
           let execution_id =
             match operation.batch_membership with
             | Some membership -> membership.execution_id
             | None -> operation.operation_id
           in
           let reply =
             match Keeper_chat_delivery_identity.Request_id.of_string
               (Keeper_owner.Chat_operation.Operation_id.to_string execution_id) with
             | Error _ ->
               `Assoc [ "status", `String "unavailable"
                      ; "reason", `String "invalid_delivery_identity" ]
             | Ok request_id ->
               let delivery_key = Keeper_chat_delivery_identity.Operation request_id in
               completed_delegate_reply ~base_dir:config.base_path
                 ~keeper_name ~delivery_key ~outcome_ref
           in
           `Assoc (fields @ [ "completed_reply", reply ])
         | Keeper_owner.Chat_operation.Queued, `Assoc fields ->
           `Assoc
             (fields
              @ target_turn_age_fields
                  ~now:(Time_compat.now ())
                  ~base_path:config.base_path
                  ~keeper_name
              @ completion_wake_fields operation)
         | Keeper_owner.Chat_operation.Running _, `Assoc fields ->
           `Assoc (fields @ completion_wake_fields operation)
         | ( Keeper_owner.Chat_operation.Queued
           | Keeper_owner.Chat_operation.Running _
           | Keeper_owner.Chat_operation.Failed _
           | Keeper_owner.Chat_operation.Cancelled _ ), _ -> operation_json
         | ( Keeper_owner.Chat_operation.Succeeded _ ),
           ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
           | `List _ ) -> operation_json
       in
       Ok data
;;

let keeper_delegate_status_body ?judged_keeper ~(config : Workspace.config) ~caller args =
  let args =
    match judged_keeper with
    | Some k -> Keeper_tool_access.with_judged_keeper_arg ~argument:"target" ~keeper_name:k args
    | None -> args
  in
  match operation_reference_arg args with
  | Error json -> tool_result_error_data ~class_:Tool_result.Policy_rejection json
  | Ok reference ->
    (match delegate_status_read ~config ~caller reference with
     | Ok data -> tool_result_ok_data data
     | Error (class_, data) -> tool_result_error_data ~class_ data)
;;

(* [operations] is every element's reference or none: the first element that is
   not a lookup rejects the call, naming its position. An element that parses
   and cannot be read gets its own error entry. *)
let keeper_delegate_status_many_body
      ?keeper_caller
      ~(config : Workspace.config)
      ~caller
      args
  =
  let rejected detail =
    tool_result_error_data
      ~class_:Tool_result.Policy_rejection
      (invalid_operation_input detail)
  in
  match args with
  | `Assoc [ ("operations", `List []) ] -> rejected "operations must name at least one operation"
  | `Assoc [ ("operations", `List elements) ] ->
    let rec parse index references = function
      | [] -> Ok (List.rev references)
      | element :: rest ->
        (match operation_reference_of_json element with
         | Ok reference -> parse (index + 1) (reference :: references) rest
         | Error detail -> Error (Printf.sprintf "operations[%d]: %s" index detail))
    in
    (match parse 0 [] elements with
     | Error detail -> rejected detail
     | Ok references ->
       let effective_caller = Keeper_access.default_in_process_caller keeper_caller in
       let entry index ((keeper_name, _operation_id) as reference) =
         if
           not
             (Keeper_access.check_in_process
                ~caller:effective_caller
                ~scope:Keeper_access_scope.Private_read
                ~keeper:keeper_name)
         then
           `Assoc
             [ "index", `Int index
             ; ( "error"
               , `Assoc
                   [ ( "error"
                     , `String Keeper_chat_public_error.(code Operation_forbidden) )
                   ; "message", `String "caller is not authorized for this Keeper"
                   ; "target", `String keeper_name
                   ] )
             ]
         else (
           match delegate_status_read ~config ~caller reference with
           | Ok data -> `Assoc [ "index", `Int index; "data", data ]
           | Error (_class, error) -> `Assoc [ "index", `Int index; "error", error ])
       in
       tool_result_ok_data
         (`Assoc [ "results", `List (List.mapi entry references) ]))
  | _ -> rejected "operations lookup requires exactly an operations list"
;;

let keeper_delegate_cancel_body ?judged_keeper ~(config : Workspace.config) ~caller args =
  let args =
    match judged_keeper with
    | Some k -> Keeper_tool_access.with_judged_keeper_arg ~argument:"target" ~keeper_name:k args
    | None -> args
  in
  match operation_reference_arg args with
  | Error json -> tool_result_error_data ~class_:Tool_result.Policy_rejection json
  | Ok (keeper_name, operation_id) ->
    (match
       Keeper_delegate_own_operation.find
         ~base_path:config.base_path
         ~caller
         ~keeper_name
         operation_id
     with
     | Error error ->
       let class_, data = own_operation_error_data error in
       tool_result_error_data ~class_ data
     | Ok (Keeper_delegate_own_operation.Not_own beginning) ->
       let class_, data =
         not_own_operation_data ~keeper_name ~given:operation_id beginning
       in
       tool_result_error_data ~class_ data
     | Ok (Keeper_delegate_own_operation.Own _) ->
       (match
          Keeper_owner_registry.cancel_queued_operation
            ~base_path:config.base_path
            ~keeper_name
            operation_id
        with
        | Error error -> owner_command_error_result error
        | Ok operation ->
          tool_result_ok_data (Keeper_owner.Chat_operation.to_json operation)))
;;

(* The list keeps each operation's input because it is how the caller tells its
   own queued operations apart. The status reply names one operation the caller
   already chose, so it leaves the input out. *)
let keeper_delegate_list_body ?judged_keeper ~(config : Workspace.config) ~caller args =
  let args =
    match judged_keeper with
    | Some k -> Keeper_tool_access.with_judged_keeper_arg ~argument:"target" ~keeper_name:k args
    | None -> args
  in
  match operation_target_arg args with
  | Error json -> tool_result_error_data ~class_:Tool_result.Policy_rejection json
  | Ok keeper_name ->
    (match
       Keeper_owner_registry.list_queued_operations
         ~base_path:config.base_path
         ~keeper_name
         ~after_sequence:None
         ~limit:100
     with
     | Error error -> owner_command_error_result error
     | Ok operations ->
       let rec owned acc = function
         | [] -> Ok (List.rev acc)
         | operation :: rest ->
           (match Keeper_delegate_own_operation.is_submitted_by ~caller operation with
            | Error detail -> Error detail
            | Ok false -> owned acc rest
            | Ok true ->
              owned
                (Keeper_owner.Chat_operation.to_json operation :: acc)
                rest)
       in
       (match owned [] operations with
        | Ok operations -> tool_result_ok_data (`List operations)
        | Error detail ->
          tool_result_error_data ~class_:Tool_result.Dependency_unavailable
            (`Assoc
               [ "error", `String Keeper_chat_public_error.(code Store_unreadable)
               ; "message", `String detail
               ])))
;;
let complete_keeper_msg_stream_result : Turn.dispatch -> Turn.dispatch = function
  | Turn.Turn_failed _ as dispatch -> dispatch
  | Turn.Turn_settled { result; _ } as dispatch when not (tool_result_success result) ->
    dispatch
  | Turn.Turn_settled { result; reply_capture } ->
    invalidate_keeper_list_cache ();
    let result =
      tool_result_ok_data
        (annotate_keeper_json ~runtime_class:"keeper" (Tool_result.data result))
    in
    Turn.Turn_settled { result; reply_capture }

let handle_keeper_msg_stream_admitted
      ~operation_id
      ~admission_token
      ~input_speaker
      ~input_writers
      ~input_marker
      ?on_text_delta
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?approval_gate
      ?continuation_channel
      ctx
      message
  =
  let raw_name =
    Keeper_invocation_contract.direct_message_target_name message
  in
  match
    Keeper_invocation_contract.direct_message_with_keeper_name message raw_name
  with
  | Error error ->
    let detail = Keeper_invocation_contract.request_error_to_string error in
    let failure =
      { Keeper_request_failure.cause =
          Keeper_request_failure.Invocation_rejected { detail }
      }
    in
    Turn.Turn_failed
      { result =
          tool_result_error
            ~class_:Tool_result.Policy_rejection
            (Keeper_request_failure.summary failure)
      ; failure
      ; turn_ref = None
      }
  | Ok message ->
    let event_bus = Event_bus_slots.get_keeper () in
    Turn.handle_keeper_msg_admitted
      ~operation_id
      ~admission_token
      ~input_speaker
      ~input_writers
      ~input_marker
      ?on_text_delta
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?approval_gate
      ?event_bus
      ?continuation_channel
      ctx
      message
    |> complete_keeper_msg_stream_result

(* ctx-free body for keeper_dispatch_ref path. *)
let resolve_keeper_meta_config ?judged_keeper ~(config : Workspace.config) args =
  let name =
    match judged_keeper with
    | Some k -> Keeper_id.Keeper_name.to_string k
    | None -> String.trim (get_string args "name" "")
  in
  let* resolved =
    read_effective_meta_resolved config name
    |> Result.map_error (fun err -> Printf.sprintf "%s" err)
  in
  match resolved with
  | Some (_resolved_name, meta) -> Ok meta
  | None -> Error (Printf.sprintf "keeper not found: %s" name)

let handle_keeper_down ?judged_keeper ctx args : tool_result =
  invalidate_keeper_list_cache ();
  Turn.handle_keeper_down ?judged_keeper ctx args
