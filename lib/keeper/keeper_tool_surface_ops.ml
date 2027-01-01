(** Runtime operations used by the keeper MCP tool surface. *)
open Tool_args
open Keeper_meta_contract
open Keeper_meta_store
open Keeper_types_profile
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

type 'a cache_entry = {
  value : 'a;
  expires_at : float;
}

type 'a cache_slot =
  | Cache_computing of unit ref
  | Cache_value of 'a cache_entry

type 'a cache = {
  generation : int;
  entries : 'a cache_slot Cache_map.t;
}
(* Only explicit invalidation changes this identity. Publishing another
   reader's key must not make a completed roster read start over, and
   distinct query keys (e.g. default names-only vs detailed TUI roster)
   coexist within the same generation instead of evicting one another. *)
let cache_generation = Atomic.make 0
let empty_cache () =
  { generation = Atomic.fetch_and_add cache_generation 1
  ; entries = Cache_map.empty
  }
(* One cache per page type: a short and a detailed read never share a
   slot, and a named read is never cached. *)
let short_list_cache : Keeper_roster_row.short_body Keeper_roster_row.page cache Atomic.t =
  Atomic.make (empty_cache ())
let detailed_list_cache : Keeper_roster_row.detailed cache Atomic.t =
  Atomic.make (empty_cache ())
let keeper_list_cache_ttl_s () =
  Env_config_runtime_services.Operator.keeper_list_cache_ttl_sec ()
let invalidate_cache cache_ref =
  Atomic.set cache_ref (empty_cache ())
let invalidate_keeper_list_cache () =
  invalidate_cache short_list_cache;
  invalidate_cache detailed_list_cache
type cache_publication = Cache_published | Cache_superseded | Cache_invalidated

let rec remove_pending_cache_entry cache_ref ~generation ~key ~ticket =
  let cache = Atomic.get cache_ref in
  if Int.equal cache.generation generation then
    match Cache_map.find_opt key cache.entries with
    | Some (Cache_computing pending) when pending == ticket ->
        let next = { cache with entries = Cache_map.remove key cache.entries } in
        if not (Atomic.compare_and_set cache_ref cache next) then
          remove_pending_cache_entry cache_ref ~generation ~key ~ticket
    | Some (Cache_computing _ | Cache_value _) | None -> ()

let rec publish_cache_entry cache_ref ~generation ~key ~ticket ~entry =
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
          publish_cache_entry cache_ref ~generation ~key ~ticket ~entry
        end
    | Some (Cache_computing _ | Cache_value _) | None -> Cache_superseded

let rec cached_by_key cache_ref ~key ~ttl_s compute =
  let now = Time_compat.now () in
  let cache = Atomic.get cache_ref in
  let compute_for_ticket ticket =
    let generation = cache.generation in
    let value, publication =
      Fun.protect
        ~finally:(fun () ->
          remove_pending_cache_entry cache_ref ~generation ~key ~ticket)
        (fun () ->
          let value = compute () in
          let entry = { value; expires_at = Time_compat.now () +. ttl_s } in
          value, publish_cache_entry cache_ref ~generation ~key ~ticket ~entry)
    in
    match publication with
    | Cache_published | Cache_superseded -> value
    | Cache_invalidated -> cached_by_key cache_ref ~key ~ttl_s compute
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
      else cached_by_key cache_ref ~key ~ttl_s compute

module For_testing = struct
  let reset_keeper_list_cache () =
    Atomic.set short_list_cache (empty_cache ());
    Atomic.set detailed_list_cache (empty_cache ())
  let invalidate_keeper_list_cache = invalidate_keeper_list_cache
  let cached_keeper_list_data ~key ~ttl_s compute =
    cached_by_key short_list_cache ~key ~ttl_s compute
  let keeper_list_cache_entry_count () =
    Cache_map.cardinal (Atomic.get short_list_cache).entries
    + Cache_map.cardinal (Atomic.get detailed_list_cache).entries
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
let keeper_unreadable_row ?persisted_meta ?profile_group ~runtime_class config name cause
  : Keeper_roster_row.unreadable =
  let persisted =
    match persisted_meta with
    | Some meta -> meta
    | None ->
        (match read_meta config (Keeper_id.Keeper_name.to_string name) with
         | Ok (Some meta) -> Some (Keeper_roster_row.persisted_of_snapshot meta)
         | Ok None | Error _ -> None)
  in
  (* The listed name's registry phase: stored metadata naming another Keeper
     must not lend this row that Keeper's keepalive. *)
  let keepalive_running =
    match persisted with
    | Some (_ : Keeper_roster_row.persisted) ->
        Keeper_status_runtime.keepalive_running_of_phase
          (Keeper_registry.get_phase ~base_path:config.Workspace.base_path (Keeper_id.Keeper_name.to_string name))
    | None -> false
  in
  let group : Keeper_declared_roster.group =
    match profile_group with
    | Some group -> Group_declared group
    | None -> Group_unread
  in
  { runtime_class; name; keepalive_running; cause; group; persisted }

let keeper_list_error_row_json ?persisted_meta ?profile_group ~runtime_class config name err =
  Keeper_roster_row.row_to_json
    (Unreadable
       (keeper_unreadable_row ?persisted_meta ?profile_group ~runtime_class config name
          (Keeper_roster_row.Meta_unreadable err)))

let keeper_failure_cause reason = fst (Keeper_status_bridge.failure_observation reason)

(* Whether the Keeper's next dispatch would wait on a resting runtime path (a
   provider quota window or a rate limit). It reads the walk the heartbeat
   reads after a failed turn, so the list and the loop answer one question.
   It is a reading beside [status], not part of it: a resting path is an
   expected state, not a fault. A rest the provider gave no end ends at
   MASC's own floor or cap, fixed when the rest was noted, so the time does
   not move between reads. *)
let runtime_path_rest ~keeper_name ~now assignment_id =
  Keeper_walk_rest.assignment_walk_rest ~keeper_name
    ~spill:(Runtime.spill_of_keeper ~keeper_name) ~now assignment_id

let runtime_path_rest_json ~keeper_name ~now assignment_id =
  Keeper_roster_row.walk_rest_to_json (runtime_path_rest ~keeper_name ~now assignment_id)

(* What one row of the Keeper list carries. A roster row answers which Keepers
   exist and whether each can take work: name, status, phase, health, paused
   and runtime_path_rest. A detail row adds everything a Keeper pane shows:
   meta, last failure, runtime blocker and lane, recent turns. A roster row
   also skips the receipt, turn pulse and blocker reads the detail row needs;
   the path rest reads in-memory rest records, not disk. *)
type keeper_list_row_shape =
  | Roster_row
  | Detail_row

(* The list also publishes a diagnostic row on bad metadata. A delegation
   decision only needs the short reading for the exact owner the caller
   selected. Neither an error row with persisted meta nor a resolved alias
   is that owner's reading. *)
type keeper_row_request =
  | List_row of keeper_list_row_shape
  | Delegate_candidate of Keeper_walk_rest.walk_rest

type effective_reading =
  | Effective_absent
  | Effective_unreadable of
      { cause : Keeper_roster_row.unreadable_cause
      ; persisted : Keeper_roster_row.persisted option
      ; group : string option option
      }
  | Effective_ready of { meta : keeper_meta; group : string option option }

let read_effective config name =
  let load_declaration keeper =
    Keeper_types_profile.load_keeper_declaration_for_base_path
      ~base_path:config.Workspace.base_path keeper
  in
  let group_of_declaration declaration = declaration.Keeper_types_profile.declared_group in
  match
    Keeper_stored_meta.read config name ~read_file:(fun () ->
      read_meta_resolved config name
      |> Result.map (Option.map (fun (_resolved_name, persisted) -> persisted)))
  with
  | Error error ->
      let group =
        Result.to_option (load_declaration name) |> Option.map group_of_declaration
      in
      Effective_unreadable { cause = Keeper_roster_row.Meta_unreadable error; persisted = None; group }
  | Ok None -> Effective_absent
  | Ok (Some persisted) when not (String.equal persisted.name name) ->
      (* Rejected at read, as the delegate path does: this metadata is not
         the listed Keeper's reading, whatever name it holds. *)
      let group =
        Result.to_option (load_declaration name) |> Option.map group_of_declaration
      in
      Effective_unreadable
        { cause = Keeper_roster_row.Stored_name_differs persisted.name
        ; persisted = Some (Keeper_roster_row.persisted_of_snapshot persisted)
        ; group
        }
  | Ok (Some persisted) ->
      let declaration = load_declaration persisted.name in
      let group = Result.to_option declaration |> Option.map group_of_declaration in
      (match Result.bind declaration (fun declaration -> declaration.profile_defaults) with
       | Error error ->
           Effective_unreadable
             { cause =
                 Keeper_roster_row.Meta_unreadable
                   (Printf.sprintf
                      "invalid keeper profile for keeper %s: %s"
                      persisted.name
                      (Keeper_types_profile.keeper_toml_load_error_to_string error))
             ; persisted = Some (Keeper_roster_row.persisted_of_snapshot persisted)
             ; group
             }
       | Ok defaults ->
           (match Keeper_meta_contract.effective_meta_of_profile_defaults defaults persisted with
            | Ok meta -> Effective_ready { meta; group }
            | Error error ->
                Effective_unreadable
                  { cause = Keeper_roster_row.Meta_unreadable error
                  ; persisted =
                      Some (Keeper_roster_row.persisted_of_snapshot ~declaration:defaults persisted)
                  ; group
                  }))

(* Phase, health, liveness and the current failure share one registry
   reading. The last recorded error is a different observation. *)
type runtime_reading = {
  registry_entry : Keeper_registry.registry_entry option;
  lifecycle : Keeper_registry.Lifecycle_reading.t option;
  diagnostic : Yojson.Safe.t;
  short : Keeper_roster_row.short;
}

let read_runtime ~now config ~name (meta : keeper_meta) ~path_rest =
  let registry_entry = Keeper_registry.get ~base_path:config.Workspace.base_path meta.name in
  if not (Keeper_status_bridge.matches_trace
            ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id) registry_entry)
  then None
  else
  let registry_phase = Option.map (fun entry -> entry.Keeper_registry.phase) registry_entry in
  let lifecycle = Option.map Keeper_registry.Lifecycle_reading.of_entry registry_entry in
  let diagnostic =
    Keeper_status_runtime.keeper_diagnostic_json ~meta ~lifecycle ~reply:Reply_not_read ~now_ts:now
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
     reading, not the word. *)
  let health = Keeper_status_runtime.keeper_health_state ~meta ~lifecycle in
  let status = Keeper_status_runtime.keeper_surface_status health in
  let health = Keeper_status_runtime.keeper_health_to_string health in
  let phase =
    match registry_phase with
    | Some p -> Keeper_state_machine.phase_to_string p
    | None -> "offline"
  in
  let path_rest = path_rest () in
  Some { registry_entry
  ; lifecycle
  ; diagnostic
  ; short = { name; status; phase; health; paused = meta.paused; path_rest }
  }

let listed_path_rest ~now ~route (meta : keeper_meta) () =
  match route with
  | Ok runtime_id ->
    Keeper_roster_row.path_rest_of_walk
      (runtime_path_rest ~keeper_name:meta.name ~now runtime_id)
  | Error missing -> Keeper_roster_row.Path_missing missing

let ready_row ~runtime_class ~now config ~name (meta : keeper_meta) ~group
  : Keeper_roster_row.ready option =
  let open Option.Syntax in
  let route = Keeper_meta_contract.runtime_route ~keeper_name:meta.name in
  let decision = Keeper_runtime_trust_turn.observe_decision ~config ~keeper_name:meta.name in
  let receipt = Keeper_execution_receipt.observe_latest config meta.name in
  let* { registry_entry; lifecycle; diagnostic; short } =
    read_runtime ~now config ~name meta ~path_rest:(listed_path_rest ~now ~route meta)
  in
  let ({ Keeper_status_bridge.registry_entry; blocker; keepalive_running; actions; _ } as reading) =
    Keeper_status_bridge.read_runtime ~decision ~receipt config meta ~registry_entry
  in
  let last_failure =
    match registry_entry with
    | Some { Keeper_registry.last_failure_reason = Some reason; last_failure_at; _ } ->
      let cause = keeper_failure_cause reason in
      let at_unix = Option.bind last_failure_at Finite_float.of_float in
      Some { Keeper_roster_row.cause; at_unix }
    | Some { Keeper_registry.heartbeat_failure = Some heartbeat; _ } ->
      let at_unix = Finite_float.of_float heartbeat.last_failed_at in
      Some { Keeper_roster_row.cause = "heartbeat"; at_unix }
    | Some { Keeper_registry.last_failure_reason = None; heartbeat_failure = None; _ }
    | None -> None
  in
  (* Shown exactly while health reads failing: the Running phase and a
     failure observation. *)
  let failing_since =
    match lifecycle with
    | Some
        { Keeper_registry.Lifecycle_reading.phase = Running
        ; failure = Keeper_registry.Failure_observed { since = Some at }
        } -> Finite_float.of_float at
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
    | None -> None
  in
  (* The run of failed turns behind a failing row: how many, and when it
     began. [failing_since] cannot say that: it also takes a heartbeat
     failure's start, so it can carry a time while this streak's start is
     not known. Sent while the phase is Running, when health reads
     failing. *)
  let turn_failure_streak : Keeper_roster_row.failure_streak option =
    match registry_entry with
    | Some
        { Keeper_registry.phase = Running
        ; turn_failure_streak = Some { count; since }
        ; _
        } ->
      Some { Keeper_roster_row.count; since = Option.bind since Finite_float.of_float }
    | Some { Keeper_registry.phase = Running; turn_failure_streak = None; _ }
    | Some
        { Keeper_registry.phase =
            Offline | Draining | Paused | Stopped | Crashed | Restarting
        ; turn_failure_streak = Some _ | None
        ; _
        }
    | None -> None
  in
  let recent_turns =
    Option.bind
      (Keeper_turn_pulse.get ~base_path:config.Workspace.base_path ~keeper_name:meta.name)
      Keeper_roster_row.turn_pulse_of_pulse
  in
  let runtime_blocker =
    Option.map
      (fun { Keeper_status_bridge.surface; _ } ->
         { Keeper_roster_row.headline = surface.Keeper_status_bridge.headline
         ; summary = Lazy.force surface.Keeper_status_bridge.summary
         ; (* The machine wire a human-sentence summary replaced. The TUI draws
              it dimmed under the sentence, so the row carries it beside the
              summary. *)
           signature = Keeper_status_bridge.runtime_blocker_signature surface
         })
      blocker
  in
  let runtime_lane =
    Option.map (fun row -> Lazy.force row.Keeper_execution_receipt.lane) receipt.row
  in
  let attention, _ = Keeper_status_bridge.runtime_attention ~meta reading in
  let context =
    Keeper_context_observation_projection.context_reading
      ~config
      ~keeper_name:meta.name
      ~current_trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
  in
  Some ({ runtime_class
  ; name
  ; meta
  ; runtime_id = Result.to_option route
  ; group = Option.join group
  ; status = short.status
  ; phase = short.phase
  ; health = short.health
  ; next_action = Json_util.get_string diagnostic "next_action_path"
  ; last_failure
  ; runtime_blocker
  ; attention
  ; runtime_lane
  ; path_rest = short.path_rest
  ; actions
  ; failing_since
  ; turn_failure_streak
  ; recent_turns
  ; keepalive_running
  ; context
  } : Keeper_roster_row.ready)

let changed_trace_row ~runtime_class config name =
  keeper_unreadable_row ~persisted_meta:None ~runtime_class config name
    Keeper_roster_row.Trace_changed

let keeper_short_list_row ~runtime_class config name : Keeper_roster_row.short_row option =
  match read_effective config (Keeper_id.Keeper_name.to_string name) with
  | Effective_absent -> None
  | Effective_unreadable { cause; persisted; group } ->
      Some
        (Short_unreadable
           (keeper_unreadable_row ~persisted_meta:persisted ?profile_group:group
              ~runtime_class config name cause))
  | Effective_ready { meta; group = _ } ->
      let now = Time_compat.now () in
      let route = Keeper_meta_contract.runtime_route ~keeper_name:meta.name in
      (match read_runtime ~now config ~name meta ~path_rest:(listed_path_rest ~now ~route meta) with
       | Some reading -> Some (Short_ready reading.short)
       | None -> Some (Short_unreadable (changed_trace_row ~runtime_class config name)))

let keeper_detail_list_row ~runtime_class config name : Keeper_roster_row.row option =
  match read_effective config (Keeper_id.Keeper_name.to_string name) with
  | Effective_absent -> None
  | Effective_unreadable { cause; persisted; group } ->
      Some
        (Unreadable
           (keeper_unreadable_row ~persisted_meta:persisted ?profile_group:group
              ~runtime_class config name cause))
  | Effective_ready { meta; group } ->
      (match ready_row ~runtime_class ~now:(Time_compat.now ()) config ~name meta ~group with
       | Some ready -> Some (Ready ready)
       | None -> Some (Unreadable (changed_trace_row ~runtime_class config name)))

(* Registration can end after the queue was sampled for this name. *)
let keeper_delegate_row config name rest : Keeper_roster_row.short option =
  match read_effective config (Keeper_id.Keeper_name.to_string name) with
  | Effective_absent | Effective_unreadable _ -> None
  | Effective_ready { meta; group = _ } ->
      (match
         read_runtime ~now:(Time_compat.now ()) config ~name meta
           ~path_rest:(fun () -> Keeper_roster_row.path_rest_of_walk rest)
       with
       | Some { registry_entry = Some _; short; _ } -> Some short
       | Some { registry_entry = None; _ } | None -> None)

(* A name that is not a Keeper name has no row. *)
let keeper_row_json ~request ~runtime_class config name =
  Option.bind (Result.to_option (Keeper_id.Keeper_name.of_string name)) @@ fun name ->
  match request with
  | List_row Roster_row ->
      Option.map Keeper_roster_row.short_row_to_json
        (keeper_short_list_row ~runtime_class config name)
  | List_row Detail_row ->
      Option.map Keeper_roster_row.row_to_json
        (keeper_detail_list_row ~runtime_class config name)
  | Delegate_candidate rest ->
      Option.map Keeper_roster_row.short_to_json (keeper_delegate_row config name rest)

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
         | `Missing -> None
         | `Lane lane ->
           let rest =
             Keeper_walk_rest.resolved_lane_walk_rest ~keeper_name
               ~spill:Runtime.Operator_keeper_spill ~now:(Time_compat.now ()) lane
           in
           Option.bind rest (fun rest ->
             keeper_row_json ~request:(Delegate_candidate rest) ~runtime_class:"keeper"
               config keeper_name))

let keeper_delegate_targets_body ~config args =
  Keeper_delegate_targets.body ~config ~read_roster:(delegate_roster config) args

let keeper_list_row_json ~runtime_class config name =
  keeper_list_row_json_of_shape ~shape:Detail_row ~runtime_class config name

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
let keeper_status_body ~keeper_caller ~(config : Workspace.config) ~(agent_name : string) args : tool_result =
  let result =
    Keeper_status_detail.handle_keeper_status_config
      ~keeper_caller
      ~config
      ~agent_name
      args
  in
  if not (tool_result_success result) then
    result
  else
    tool_result_ok_data
      (annotate_keeper_json ~runtime_class:"keeper" (Tool_result.data result))

let handle_keeper_status ~keeper_caller ctx args : tool_result =
  keeper_status_body ~keeper_caller ~config:ctx.config ~agent_name:ctx.agent_name args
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
  let digest = Agent_core_sha256.hex canonical in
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
     ([Keeper_request_speaker.sender_of_source]). *)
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

let origin_turn_ref_of_submitter = function
  | Own_turn caller -> Keeper_dispatch_ref.Turn_caller.origin_turn_ref caller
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
  let open Result.Syntax in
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
  let* source =
    match origin_turn_ref_of_submitter submitter with
    | None -> Ok source
    | Some origin_turn_ref ->
      Keeper_chat_operation_payload.with_origin_turn_ref ~source origin_turn_ref
      |> Result.map_error
           (operation_payload_error ~class_:Tool_result.Policy_rejection "invalid_input")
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
      (acceptance : Keeper_operation_inventory.operation_acceptance)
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
  (* The delegation ends at queue acceptance. The recipient's turn has
     its own lifetime and trace. *)
  Otel_spans.with_span ~name:"keeper.delegation" @@ fun _ ->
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
    let receipt_fields = ("target_keeper", `String keeper_name) :: target_turn_age in
    Ok (acceptance, receipt_fields, blobs)
  with
  | Ok (acceptance, receipt_fields, blobs) ->
    Otel_spans.add_attrs ~attrs:[ "masc.delegation.existing", `Bool acceptance.existing ] ();
    (* The message names each artifact by sha256 alone, which the blob GC does
       not count as a reference. This call's ledger row keeps the blobs alive
       for as long as the ledger keeps the row (the operator retention
       window), not until the receiver materializes them. *)
    tool_result_of_operation_acceptance ~extra:receipt_fields acceptance
    |> Tool_result.with_retained_artifacts blobs
  | Error error ->
    Otel_spans.mark_error ~error_type:"delegation_failed";
    tool_result_of_handler_error error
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

let owner_command_error_data ?(on_not_queued = fun () -> []) error =
  let class_, detail =
    match error with
    | Keeper_owner_registry.Command_rejected (Keeper_owner_error.Operation_rejected error) ->
      if Keeper_owner_error.operation_error_kind error = Keeper_owner_error.Operation_not_queued
      then Tool_result.Workflow_rejection, on_not_queued ()
      else Tool_result.Runtime_failure, []
    | Command_rejected
        (Owner_stopping | Owner_closed | Store_unavailable _ | Store_fenced _ | Reducer_rejected _)
    | Command_lookup_failed _ | Command_lifecycle_reserved _ ->
      Tool_result.Runtime_failure, []
  in
  ( class_
  , `Assoc
      ([ "error", `String (owner_operation_error_code error)
       ; "message", `String (Keeper_owner_registry.command_error_to_string error) ]
       @ detail) )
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

(* The rows of one turn that [select] keeps. The bounded recent tail window is
   checked first, to avoid scanning the entire multi-MB chat JSONL on every
   delegate completion lookup; [load_all_result] is read only when the rows
   predate the tail window. *)
let rows_of_turn ~base_dir ~keeper_name ~turn_ref ~select =
  let selected messages =
    select (Keeper_chat_store.transcript_of_messages messages ~turn_ref).assistant
  in
  let whole () =
    Keeper_chat_store.load_all_result ~base_dir ~keeper_name |> Result.map selected
  in
  match Keeper_chat_store.load_result ~base_dir ~keeper_name with
  | Error _ -> whole ()
  | Ok tail_messages ->
    (match selected tail_messages with
     | [] -> whole ()
     | _ :: _ as rows -> Ok rows)
;;

(* Why the turn answered nothing, as its failure row records it. The operation
   keeps only [Turn_exception] for every such turn. [None] when the row is
   missing, names no kind or cannot be read; only the last is logged. *)
let request_failure_kind ~base_dir ~keeper_name ~delivery_key ~outcome_ref =
  Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
    match Ids.Turn_ref.of_string outcome_ref with
    | None -> None
    | Some turn_ref ->
      (match
         rows_of_turn ~base_dir ~keeper_name ~turn_ref
           ~select:(Keeper_delegate_own_operation.request_failures ~delivery_key)
       with
       | Error error ->
         Log.Keeper.warn ~keeper_name
           "delegate status omits request_failure_kind for turn %s: the chat transcript could not be read: %s"
           outcome_ref
           (Keeper_chat_store.strict_decode_error_to_string error);
         None
       | Ok rows ->
         List.find_map (fun (row : Keeper_chat_store.chat_message) -> row.failure_kind) rows))
;;

let completed_delegate_reply ~base_dir ~keeper_name ~delivery_key ~outcome_ref =
  Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
  let unavailable reason =
    `Assoc [ "status", `String "unavailable"; "reason", `String reason ]
  in
  match Ids.Turn_ref.of_string outcome_ref with
  | None -> unavailable "invalid_outcome_ref"
  | Some turn_ref ->
    let reply_json (message : Keeper_chat_store.chat_message) =
      `Assoc [ "message_id", `String message.id
             ; "text", `String message.content
             ; "blocks", (match message.blocks with
                 | None -> `Null
                 | Some blocks -> Keeper_chat_blocks.blocks_to_yojson blocks) ]
    in
    (match
       rows_of_turn ~base_dir ~keeper_name ~turn_ref
         ~select:(Keeper_delegate_own_operation.terminal_replies ~delivery_key)
     with
     | Error _ -> unavailable "chat_store_unavailable"
     | Ok [] -> unavailable "reply_not_found"
     | Ok (_ :: _ as replies) ->
       `Assoc [ "status", `String "available"
              ; "turn_ref", `String (Ids.Turn_ref.to_string turn_ref)
              ; "replies", `List (List.map reply_json replies) ]))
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
       let record_delegate_writers ~outcome_ref =
         (* A polled completed reply carries the same delegate session text as
            an asynchronous [Delegate_completed] stimulus
            ({!Keeper_delegate_completion_wake.deliver}). Transfer the
            delegate's handed writers onto the asking Keeper's session record
            before returning the reply, failing closed if the record cannot be
            updated. The reply outlives a clear of the delegate's history, so
            the turn that wrote it decides whether the writers of earlier
            conversations come with it. Non-Keeper callers have no Keeper folder and pass through. *)
         let trace_id =
           match read_meta_resolved config keeper_name with
           | Ok (Some ((_ : string), meta)) -> Some meta.runtime.trace_id
           | Ok None | Error (_ : string) -> None
         in
         let handed =
           Outside_text_writer.handed
             (Outside_text_writer.read_facts
                (Runtime_account_access.keeper_access_environment ())
                ~keeper:keeper_name)
             (Keeper_session_record.record_with_row
                (Keeper_session_record.place ~base_path:config.base_path ~keeper_name)
                ~trace_id
                { Keeper_session_record.turn = Ids.Turn_ref.of_string outcome_ref
                ; chat_at = None
                })
         in
         Keeper_session_record.enter
           (Keeper_session_record.place ~base_path:config.base_path ~keeper_name:caller)
           handed
       in
       match operation.state, operation_json with
       | Keeper_owner.Chat_operation.Succeeded { outcome_ref; _ }, `Assoc fields ->
         (match record_delegate_writers ~outcome_ref with
          | Error detail ->
            Error
              ( Tool_result.Runtime_failure
              , `Assoc
                  [ "error", `String "session_record_unwritten"
                  ; "message", `String (Keeper_tool_entry.withheld detail)
                  ] )
          | Ok () ->
            let reply =
              match Keeper_delegate_own_operation.reply_delivery_key operation with
              | None ->
                `Assoc [ "status", `String "unavailable"
                       ; "reason", `String "invalid_delivery_identity" ]
              | Some delivery_key ->
                completed_delegate_reply ~base_dir:config.base_path
                  ~keeper_name ~delivery_key ~outcome_ref
            in
            Ok (`Assoc (fields @ [ "completed_reply", reply ])))
       | Keeper_owner.Chat_operation.Queued, `Assoc fields ->
         Ok
           (`Assoc
              (fields
               @ target_turn_age_fields
                   ~now:(Time_compat.now ())
                   ~base_path:config.base_path
                   ~keeper_name
               @ completion_wake_fields operation))
       | Keeper_owner.Chat_operation.Running _, `Assoc fields ->
         Ok (`Assoc (fields @ completion_wake_fields operation))
       | Keeper_owner.Chat_operation.Failed { failure; _ }, `Assoc fields ->
         (* A failed reply and a failed effect are different facts. The
            notice comes only from the recorded issue. In particular, a
            provider diagnostic cannot create or suppress this warning. *)
         let notice =
           match failure.issue with
           | Some ((Connector_laws.Check_effect | Already_done) as issue) ->
             [ "effect_notice", `String (Connector_notice.message issue) ]
           | Some (Explain _) | None -> []
         in
         let request_failure =
           match
             failure.outcome_ref, Keeper_delegate_own_operation.reply_delivery_key operation
           with
           | Some outcome_ref, Some delivery_key ->
             request_failure_kind ~base_dir:config.base_path ~keeper_name ~delivery_key
               ~outcome_ref
             |> Option.map (fun kind ->
               ( "request_failure_kind"
               , `String (Keeper_request_failure.Failure_kind.to_wire kind) ))
             |> Option.to_list
           | None, _ | _, None -> []
         in
         Ok (`Assoc (notice @ fields @ request_failure))
       | ( Keeper_owner.Chat_operation.Queued
         | Keeper_owner.Chat_operation.Running _
         | Keeper_owner.Chat_operation.Cancelled _ ), _ -> Ok operation_json
       | ( Keeper_owner.Chat_operation.Succeeded _ | Keeper_owner.Chat_operation.Failed _ ),
         ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
         | `List _ ) -> Ok operation_json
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
      ~keeper_caller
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
       let entry index ((keeper_name, _operation_id) as reference) =
         match
           Keeper_access.judge_named_keeper
             ~caller:keeper_caller
             ~scope:Keeper_access_scope.Private_read
             ~allow_unregistered_for_admin:false
             ~keeper:keeper_name
         with
         | Error refusal ->
           let code =
             match refusal with
             | Keeper_access.Denied (_ : Keeper_access.denial) ->
               Keeper_chat_public_error.(code Operation_forbidden)
             | Keeper_access.Unjudged (_ : Authz_zone.uncertain) ->
               Keeper_chat_public_error.(code Access_unreadable)
           in
           `Assoc
             [ "index", `Int index
             ; ( "error"
               , `Assoc
                   [ "error", `String code
                   ; "message", `String (Keeper_access.refusal_to_string refusal)
                   ; "target", `String keeper_name
                   ] )
             ]
         | Ok () ->
           (match delegate_status_read ~config ~caller reference with
            | Ok data -> `Assoc [ "index", `Int index; "data", data ]
            | Error (_class, error) -> `Assoc [ "index", `Int index; "error", error ])
       in
       tool_result_ok_data
         (`Assoc [ "results", `List (List.mapi entry references) ]))
  | _ -> rejected "operations lookup requires exactly an operations list"
;;

(* A target can claim a queued operation between the ownership check and
   cancellation. Read the state after the refusal, under the status tool's
   own access rule. The exact reference is still useful if that read fails. *)
let cancel_refusal_fields ~keeper_caller ~base_path ~caller ~keeper_name operation_id () =
  let module Operation = Keeper_owner.Chat_operation in
  let lookup =
    `Assoc
      [ "target", `String keeper_name
      ; "operation_id", `String (Operation.Operation_id.to_string operation_id) ]
  in
  let observed =
    match
      Keeper_access.judge_named_keeper
        ~caller:keeper_caller ~scope:Keeper_access_scope.Private_read
        ~allow_unregistered_for_admin:false ~keeper:keeper_name
    with
    | Error _ -> []
    | Ok () ->
      (match Keeper_delegate_own_operation.find ~base_path ~caller ~keeper_name operation_id with
       | Ok (Keeper_delegate_own_operation.Own operation) ->
         let state = Operation.(State_name.to_wire (state_name operation.state)) in
         [ "state_after_refusal", `String state ]
       | Ok (Keeper_delegate_own_operation.Not_own _) | Error _ -> [])
  in
  [ "status_lookup", lookup
  ; "next", `String
      "Use masc_keeper_delegate_status with status_lookup before handing the work to \
       another Keeper. The original request may have taken effect." ]
  @ observed
;;

let keeper_delegate_cancel_body ?judged_keeper ~keeper_caller ~(config : Workspace.config) ~caller args =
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
        | Error error ->
          let class_, data =
            owner_command_error_data
              ~on_not_queued:
                (cancel_refusal_fields ~keeper_caller ~base_path:config.base_path
                   ~caller ~keeper_name operation_id)
              error
          in
          tool_result_error_data ~class_ data
        | Ok operation ->
          tool_result_ok_data (Keeper_owner.Chat_operation.to_json operation)))
;;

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
