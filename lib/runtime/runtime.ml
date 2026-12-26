open Runtime_config_projection
open Runtime_schema
open Runtime_config_error
open Runtime_instance
open Runtime_config_validation
open Result.Syntax
module Index = Runtime_declaration_index

(** Runtime = Provider + Model + Spec(binding).

    runtime→Runtime 전환. runtime 의 routes/runtime_id/tier/profile
    간접 레이어를 제거하고, binding(provider × model) 하나를 곧 하나의 Runtime
    으로 본다. 소비자는 Runtime 목록 + default Runtime 을 직접 소비한다.

    선언 스키마는 {!Runtime_schema}, materialized 값은 {!Runtime_instance}
    소유. parse 는 {!Runtime_toml}, provider 실행 해석은 {!Runtime_adapter}
    가 담당한다. *)
let skills_table = Runtime_toml_namespace.(key Skills)

(* Set by a config commit that keeps the registry, cleared by one that
   replaces it or leaves none published, and by a boot publication. *)
let exact_output_registry_stale_ref : Runtime_config_projection.exact_output_registry_stale option Atomic.t =
  Atomic.make None

let exact_output_registry_stale () = Atomic.get exact_output_registry_stale_ref

(* ---- Lazy default runtime singleton ---- *)

module Admission_accounts = Map.Make (String)

let index_runtimes runtimes = Index.make ~key:(fun (runtime : t) -> runtime.id) runtimes
let index_lanes lanes = Index.make ~key:Runtime_lane.id lanes
let index_assignments assignments = Index.make ~key:fst assignments
let assigned assignments name = Option.map snd (Index.find assignments name)

let host_admission_capacities runtimes =
  (* Materialization has already checked agreement between all capped
     bindings. Index the active host bindings retained in this publication. *)
  List.fold_left (fun acc (rt : Runtime_instance.t) ->
    match rt.execution with
    | Runtime_execution.Agent_core sealed when not (Runtime_account_access.is_person_api sealed) ->
        let config = Runtime_account_access.api_declaration sealed in
        (match config.admission_account, config.max_concurrent_requests with
         | Some account, Some limit ->
             Admission_accounts.add
               (Llm_provider.Provider_config.Admission_account.to_string account)
               limit acc
         | Some _, None | None, (Some _ | None) -> acc)
    | Agent_core _ | Codex_app_server _ | Claude_code _ | Acp _ -> acc)
    Admission_accounts.empty runtimes

module Person_bindings = Map.Make (struct
  type t = Authz_types.Provider_account_id.t * Authz_types.Runtime_id.t

  let compare (a, x) (b, y) =
    let by_account = Authz_types.Provider_account_id.compare a b in
    if by_account = 0 then Authz_types.Runtime_id.compare x y else by_account
  ;;
end)

type person_runtime_entry =
  { integration_id : Authz_types.Integration_id.t
  ; version : int
  ; runtime : t
  }

(** The loaded runtime cache is read from arbitrary call sites, including worker
    domains spawned by the executor pool. Keep all derived runtime.toml values in
    one immutable record behind one [Atomic.t] so readers never observe a torn
    refresh or test restore. *)
type loaded_state =
  { default_runtime : t option
  ; default_route : string option
        (* [\[runtime\].default] as the file writes it: the name of an order.
           It is the route a keeper with no assignment is resolved by, and
           [default_runtime] is the runtime that order enters on. *)
  ; spare_lane_id : string option
        (* [\[runtime\].spare] as the file writes it, checked to name an order.
           It is read through [lanes], so the spare walks the order as it is
           loaded. *)
  ; runtimes : t Index.t
  ; host_admission_caps : int Admission_accounts.t
  ; keeper_assignments : (string * string) Index.t
  ; media : Runtime_schema.media_overrides
  ; lanes : Runtime_lane.t Index.t
  ; browser : Browser_configuration.t option
  ; machines : Machine_configuration.t option
  ; media_readers : Runtime_schema.media_reader_decl list option
  ; lsp_servers : (string * (string * string list)) list
  ; config_path : string option
  ; source : (Runtime_config_projection.config_source_revision * Runtime_schema.config) option
        (* The configuration as the file writes it, with the revision of the
           text it was read from. *)
  ; source_config_version : int
  ; person_bindings : person_runtime_entry Person_bindings.t Atomic.t
    (* At most one published binding per personal account and runtime.
       Consecutive configurations share this index so even a first
       materialization finishing across reload can share its observation.
       Only an exact binding match can donate one. *)
  ; materialized : person_runtime_entry Person_bindings.t Atomic.t
    (* Only this generation writes this map. Late first lookups keep their
       materialized result even after a newer binding owns [person_bindings]. *)
  ; exact_slots : exact_slot_degradation
        (* Exact slots this file declares on a provider without
           [exact-body-timeout-s], and the lanes they empty. Boot keeps them
           here instead of refusing the file; the exact-output registry
           leaves them out and the startup report names them. *)
  ; turned_off_ids : string list
        (* [materialized_config.turned_off_ids] of the loaded text. *)
  ; order_refusals : order_refusal list
        (* [materialized_config.order_refusals] of the loaded text. *)
  ; account_faults : Runtime_account_admission.at_fault list
        (* [materialized_config.account_faults] of the loaded text. *)
  ; unread : t list
        (* [materialized_config.unread] of the loaded text. *)
  ; jobs : Runtime_schema.exact_output_lane_decl list
  }

let empty_loaded_state : loaded_state =
  { default_runtime = None
  ; default_route = None
  ; spare_lane_id = None
  ; runtimes = index_runtimes []
  ; host_admission_caps = Admission_accounts.empty
  ; keeper_assignments = index_assignments []
  ; media = Runtime_schema.empty_media_overrides
  ; lanes = index_lanes []
  ; browser = None
  ; machines = None
  ; media_readers = None
  ; lsp_servers = []
  ; config_path = None
  ; source = None
  ; source_config_version = 0
  ; person_bindings = Atomic.make Person_bindings.empty
  ; materialized = Atomic.make Person_bindings.empty
  ; exact_slots = { gaps = []; emptied_lane_ids = [] }
  ; turned_off_ids = []
  ; order_refusals = []
  ; account_faults = []
  ; unread = []
  ; jobs = []
  }

let loaded_state_ref : loaded_state Atomic.t = Atomic.make empty_loaded_state
let source_config_version_counter = Atomic.make 0
let catalogue_revision_ref = Atomic.make 0
let catalogue_changed = Eio.Condition.create ()
let catalogue_revision () = Atomic.get catalogue_revision_ref

let publish_loaded_state state =
  Atomic.set loaded_state_ref state;
  ignore (Atomic.fetch_and_add catalogue_revision_ref 1);
  Eio.Condition.broadcast catalogue_changed

let await_catalogue_change ~after =
  Eio.Condition.loop_no_mutex catalogue_changed (fun () ->
    let current = catalogue_revision () in
    if current > after then Some current else None)

(* Moves once each time a committed runtime.toml text becomes visible on disk,
   apart from catalogue publications that write no text (startup,
   setup-required). *)
let config_text_revision_ref = Atomic.make 0
let config_text_changed = Eio.Condition.create ()
let config_text_revision () = Atomic.get config_text_revision_ref

let note_config_text_visible () =
  ignore (Atomic.fetch_and_add config_text_revision_ref 1);
  Eio.Condition.broadcast config_text_changed

let await_config_text_change ~after =
  Eio.Condition.loop_no_mutex config_text_changed (fun () ->
    let current = config_text_revision () in
    if current > after then Some current else None)

let enter_setup_required ~reason () =
  publish_loaded_state empty_loaded_state;
  Runtime_startup_state.set (Setup_required reason)
;;

let runtime_ids runtimes = List.map (fun (rt : t) -> rt.id) runtimes

(* A model group says which usage report to consult. Changing it does
   not replace the target that received the request. A provider's own
   Retry-After therefore survives a change in that declaration. *)
let same_dispatch_binding left right =
  let target (binding : Runtime_schema.binding) =
    match binding.antigravity_quota_pool with
    | None -> binding
    | Some _ -> { binding with antigravity_quota_pool = None }
  in
  Runtime_schema.equal_binding (target left) (target right)
;;

(* Whom a provider refuses for a while is the account, and what it refuses is
   the model. The effort, the context and the values sent along are part of the
   id of a runtime, so a change of them makes a new runtime of the same two.
   One key can serve two organisations, which a header names, and the host of
   an official client finds its login in the folder that [strip-env] leaves. *)
let calls_the_same_model (old : t) (runtime : t) =
  match old.execution, runtime.execution with
  | Runtime_execution.Agent_core _, Runtime_execution.Agent_core _ ->
    Runtime_candidate_backpressure.same_candidate_binding
      old.candidate_backpressure runtime.candidate_backpressure
    && Option.equal (List.equal (Pair.equal String.equal String.equal))
         old.provider.headers runtime.provider.headers
  | ( Runtime_execution.Agent_core _
    | Runtime_execution.Codex_app_server _
    | Runtime_execution.Claude_code _
    | Runtime_execution.Acp _ )
    , _ ->
    String.equal old.model.api_name runtime.model.api_name
    && Runtime_execution.same_account_selection old.execution runtime.execution
    && Runtime_quota_window.scope_equal old.quota_scope runtime.quota_scope
;;

(* [same_id] are those of [previous] with the id of the runtime. *)
let preserve_candidate ~same_id ~previous (runtime : t) =
  match List.find_opt (fun (old : t) ->
    String.equal old.id runtime.id
    && Runtime_schema.equal_provider old.provider runtime.provider
    && Runtime_schema.equal_model_spec old.model runtime.model
    && same_dispatch_binding old.binding runtime.binding
    && Runtime_execution.same_account_selection old.execution runtime.execution) same_id with
  | None ->
    let from =
      List.filter_map
        (fun (old : t) ->
          if calls_the_same_model old runtime then Some old.candidate_backpressure else None)
        previous
    in
    Runtime_candidate_backpressure.carry_rest ~from runtime.candidate_backpressure;
    runtime
  | Some old ->
    let candidate_backpressure =
      Runtime_candidate_backpressure.preserve_observation
        ~previous:old.candidate_backpressure ~current:runtime.candidate_backpressure
    in
    { runtime with candidate_backpressure }
;;

let preserve_indexed previous (runtime : t) =
  preserve_candidate
    ~same_id:(Index.matching previous runtime.id) ~previous:(Index.rows previous) runtime
;;

let layout_client_of_provider (provider : Runtime_schema.provider) =
  match provider.api_format with
  | Runtime_schema.Codex_app_server_runtime -> Some Runtime_account_home_layout.Codex_home
  | Runtime_schema.Claude_code_runtime -> Some Runtime_account_home_layout.Claude_home
  | Runtime_schema.Acp_runtime
  | Runtime_schema.Messages_api
  | Runtime_schema.Chat_completions_api
  | Runtime_schema.Ollama_api
  | Runtime_schema.Gemini_api
  | Runtime_schema.Vertex_gemini_api -> None
;;

let run_blocking_fs fn =
  Fs_compat.Systhread_host.run ~label:"person-account-home" fn
;;

let ensure_private_dir path =
  (try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  Runtime_account_home_folder.directory ~private_:true path
;;

let ensure_person_account_home ~base_path ~namespace ~provider_account_id ~client =
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let person_root =
    Runtime_account_home_layout.person_runtime_root ~base_path ~namespace
  in
  let accounts_dir = Filename.dirname person_root in
  let account_id = Authz_types.Provider_account_id.to_string provider_account_id in
  try
    Fs_compat.mkdir_p masc_dir;
    run_blocking_fs (fun () ->
      let* () = ensure_private_dir accounts_dir in
      let* () = ensure_private_dir person_root in
      Runtime_account_home_folder.make ~runtime_root:person_root ~account_id ~client)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error (err, _, _) -> Error (Unix.error_message err)
  | Sys_error msg -> Error msg
;;

let current_person_runtime (state : loaded_state) ~integration_id = function
  | Some entry when entry.version = state.source_config_version
                    && Authz_types.Integration_id.equal entry.integration_id integration_id ->
    Some entry.runtime
  | Some _ | None -> None
;;

let rec publish_person_runtime (state : loaded_state) key ~integration_id index built =
  let entries = Atomic.get index in
  let previous = Person_bindings.find_opt key entries in
  match current_person_runtime state ~integration_id previous with
  | Some runtime -> runtime
  | None ->
    let runtime =
      match previous with
      | Some old when Authz_types.Integration_id.equal old.integration_id integration_id ->
        preserve_candidate ~same_id:[ old.runtime ] ~previous:[ old.runtime ] built
      | Some _ | None -> built
    in
    (* A still-live older turn may use its own declaration. It must not
       replace a newer materialization in the shared index. *)
    (match previous with
     | Some newer when newer.version > state.source_config_version -> runtime
     | Some _ | None ->
       let entry = { integration_id; version = state.source_config_version; runtime } in
       let updated = Person_bindings.add key entry entries in
       if Atomic.compare_and_set index entries updated then runtime
       else publish_person_runtime state key ~integration_id index built)
;;

let lookup_person_runtime_in_trusted ~base_path (state : loaded_state) (trusted : Authz_zone.trusted) (id : string)
  : t option
  =
  match state.source, Authz_types.Runtime_id.of_string id with
  | None, _ | _, Error _ -> None
  | Some (_, config), Ok rt_id ->
    let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
    match Authz_runtime_state.find authz.Authz_state.runtimes rt_id with
    | None -> None
    | Some rt_rec ->
      match
        Authz_provider_account_state.find
          authz.Authz_state.provider_accounts
          rt_rec.provider_account_id
      with
      | None -> None
      | Some account ->
        let integration_id =
          match account.kind with
          | Authz_provider_account_state.Login { integration_id } -> integration_id
          | Authz_provider_account_state.Key { integration_id; generation = _ } -> integration_id
        in
        match Authz_principal_state.find_membership authz.Authz_state.principals rt_rec.owner with
        | None -> None
        | Some membership ->
          let template = Authz_types.Integration_id.to_string integration_id in
          let home_plan =
            match Runtime_schema.provider_of_id config template with
            | None -> None
            | Some provider ->
              (match layout_client_of_provider provider with
               | Some client -> Some (`Cli_client client)
               | None ->
                 if Runtime_person_template.http_provider_takes_key provider
                 then
                   (match account.kind with
                    | Authz_provider_account_state.Key _ -> Some `Http_key_only
                    | Authz_provider_account_state.Login _ -> None)
                 else None)
          in
          match home_plan with
          | None -> None
          | Some plan ->
            let key = rt_rec.provider_account_id, rt_id in
            let cached =
              Person_bindings.find_opt key (Atomic.get state.materialized)
              |> current_person_runtime state ~integration_id
            in
            match cached with
            | Some rt -> Some rt
            | None ->
              let prepared_home =
                match plan with
                | `Http_key_only -> Ok None
                | `Cli_client client ->
                  ensure_person_account_home
                    ~base_path
                    ~namespace:membership.Authz_principal_state.account_home_namespace
                    ~provider_account_id:rt_rec.provider_account_id
                    ~client
                  |> Result.map Option.some
              in
              match prepared_home with
              | Error detail ->
                Log.Runtime.warn "person runtime dir preparation failed for %s: %s" id detail;
                None
              | Ok account_home ->
                match
                  Runtime_person_template.of_person_template
                    config
                    ~template
                    ~provider_account_id:rt_rec.provider_account_id
                    ~integration_id
                    ~account_home
                    ~runtime_id:rt_id
                    rt_rec.asked
                with
                | Error err ->
                  Log.Runtime.warn
                    "person runtime build failed for %s: %s"
                    id
                    (Runtime_person_template.error_to_string err);
                  None
                | Ok built ->
                  (* Concurrent builders in any generation agree on an
                     observation before this publication fixes its own
                     physical instance. Neither CAS retries the filesystem work. *)
                  let publish = publish_person_runtime state key ~integration_id in
                  Some (built |> publish state.person_bindings |> publish state.materialized)
;;

let is_registered_person_runtime (authz : Authz_state.t) (id : string) =
  match Authz_types.Runtime_id.of_string id with
  | Error (_ : Authz_id.error) -> false
  | Ok rt_id -> Option.is_some (Authz_runtime_state.find authz.Authz_state.runtimes rt_id)
;;

(* Said once, by the load that finds it: a save made after it does not say it
   again. *)
let warn_account_faults ~before account_faults =
  let said_before =
    List.map
      (fun (at_fault : Runtime_account_admission.at_fault) ->
         Runtime_account_admission.by_provider_id at_fault, at_fault.called)
      before
  in
  List.iter
    (fun (at_fault : Runtime_account_admission.at_fault) ->
       let found = Runtime_account_admission.by_provider_id at_fault in
       if not (List.mem (found, at_fault.called) said_before)
       then (
         let { path; message } : Runtime_toml.parse_error = error_of_account_fault found in
         Log.Server.warn
           "%s: %s. %s"
           path
           message
           (match at_fault.called, at_fault.fault with
            | false, (Unread _ | Address _) ->
              "No order, assignment, job or seat in use names the account"
            | true, Unread _ -> "This server goes past the account"
            | true, Address _ -> "They go past the account")))
    account_faults
;;

let set_loaded
    ~(observation : Runtime_config_projection.config_observation)
    ~(exact_output_lane_decls : Runtime_schema.exact_output_lane_decl list)
    (loaded : Runtime_config_load.materialized_config) =
  (* Reuse a cell only when the actual resolved binding is unchanged. A new
     runtime that calls the same model on the same account starts with its
     rate limits. Compare the identities frozen at materialization, never
     re-resolve old credentials/catalog facts after a reload. Removed/rebound
     rows retain no global registry entry; in-flight snapshots alone keep their
     old cells. *)
  let previous = Atomic.get loaded_state_ref in
  warn_account_faults ~before:previous.account_faults loaded.Runtime_config_load.account_faults;
  let preserve = preserve_indexed previous.runtimes in
  let runtimes = List.map preserve loaded.Runtime_config_load.runtimes in
  let rt = preserve loaded.Runtime_config_load.default_runtime in
  (* Before the runtimes are published, so a request on a new runtime is
     admitted under the account allowance it was configured with. *)
  Llm_provider.Provider_admission.publish loaded.Runtime_config_load.admission_allowances;
  let source_config_version = Atomic.fetch_and_add source_config_version_counter 1 + 1 in
  Runtime_official_client_seats.publish loaded.Runtime_config_load.official_client_seats;
  publish_loaded_state
    { default_runtime = Some rt
    ; default_route = Some loaded.Runtime_config_load.default_route
    ; spare_lane_id = loaded.Runtime_config_load.spare_lane_id
    ; runtimes = index_runtimes runtimes
    ; host_admission_caps = host_admission_capacities runtimes
    ; keeper_assignments = index_assignments loaded.Runtime_config_load.keeper_assignments
    ; media = loaded.Runtime_config_load.media
    ; lanes = index_lanes loaded.Runtime_config_load.lanes
    ; browser = Some loaded.Runtime_config_load.browser
    ; machines = Some loaded.Runtime_config_load.machines
    ; media_readers = Some loaded.Runtime_config_load.media_readers
    ; lsp_servers = loaded.Runtime_config_load.lsp_servers
    ; config_path = Some observation.path
    ; source = Some (observation.source_revision, loaded.Runtime_config_load.source_config)
    ; source_config_version
    ; person_bindings =
        (match previous.source with
         | Some _ -> previous.person_bindings
         | None -> Atomic.make Person_bindings.empty)
    ; materialized = Atomic.make Person_bindings.empty
    ; exact_slots =
        Runtime_config_load.exact_slot_degradation_of
          ~turned_off_ids:loaded.Runtime_config_load.turned_off_ids
          runtimes
          exact_output_lane_decls
    ; turned_off_ids = loaded.Runtime_config_load.turned_off_ids
    ; order_refusals = loaded.Runtime_config_load.order_refusals
    ; account_faults = loaded.Runtime_config_load.account_faults
    ; unread = loaded.Runtime_config_load.unread
    ; jobs = exact_output_lane_decls
    };
  Runtime_typesafeai_policy.publish loaded.Runtime_config_load.typesafeai;
  Runtime_startup_state.note_runtime_loaded ()

let publish_read ~config_path read =
  let* observation, (loaded, exact_output_lane_decls) =
    Result.map_error (to_diagnostic_text ~config_path) read
  in
  set_loaded ~observation ~exact_output_lane_decls loaded;
  List.iter (fun warning -> Log.Server.warn "%s" warning)
    (Runtime_config_load.ignored_acp_file_credential_warnings loaded);
  Ok ()
;;

let passed_over (state : loaded_state) =
  Runtime_config_load.gone_past ~jobs:state.jobs state.order_refusals
;;

(* The process that comes up on the file says it. One that only reads the file
   says it in its own words ({!Runtime_config_load.goes_past_text}). *)
let come_up ~config_path read =
  let+ () = publish_read ~config_path read in
  List.iter
    (fun refusal ->
       let { path; message } : Runtime_toml.parse_error = error_of_order_refusal refusal in
       Log.Server.warn "%s: %s. This server goes past it" path message)
    (passed_over (Atomic.get loaded_state_ref))
;;

let init_default ~config_path =
  Runtime_config_load.load_file ~config_path ~purpose:Runtime_config_load.Strict |> publish_read ~config_path
;;

let init_default_degraded_report ~config_path =
  Runtime_config_load.load_file ~config_path ~purpose:Runtime_config_load.Boot |> come_up ~config_path
;;

let init_default_degraded_observation (observation : Runtime_config_projection.config_observation) =
  Runtime_config_load.load_observation observation ~purpose:Runtime_config_load.Boot |> come_up ~config_path:observation.path
;;

let binding_observations ~include_http runtimes =
  let previous = (Atomic.get loaded_state_ref).runtimes in
  List.filter_map (fun (runtime : t) ->
    let observe window =
      let runtime = preserve_indexed previous runtime in
      Some (runtime.id, Runtime_exact_output_registry.{
        candidate = runtime.candidate_backpressure; quota_scope = runtime.quota_scope; window })
    in
    match runtime.execution with
    | Runtime_execution.Agent_core _ when not include_http -> None
    | Runtime_execution.Agent_core sealed ->
      (* An HTTP slot uses the input budget of its admitted target. *)
      let window =
        match
          Llm_provider.Input_budget.resolve_context_limit
            (Runtime_account_access.api_declaration sealed)
        with
        | Ok window -> Some window
        | Error (_ : Llm_provider.Input_budget.error) -> None
      in
      observe window
    | Codex_app_server _ | Claude_code _ | Acp _ ->
      (* A CLI slot always names a materialized runtime. *)
      observe (Option.map fst (Runtime_instance.resolve_max_context_of_runtime runtime)))
    runtimes
;;

let exact_output_runtime_observations runtimes =
  binding_observations ~include_http:true runtimes
;;

let publish_exact_output_registry ?runtime_observations ?required_lane_ids ?excused_lane_ids ~cli_runtime_ids ~lanes resolver_snapshot =
  match
    Runtime_exact_output_registry.publish
      ?runtime_observations
      ?required_lane_ids
      ?excused_lane_ids
      ~cli_runtime_ids
      ~lanes
      resolver_snapshot
  with
  | Ok registry ->
    Atomic.set exact_output_registry_stale_ref None;
    Ok registry
  | Error error ->
    Error (Runtime_exact_output_registry.publication_error_to_string error)
;;

let is_multi_account () = Runtime_account_access.is_multi_account ()
let runtime_state () = Atomic.get loaded_state_ref
let browser_configuration () = (runtime_state ()).browser
let machine_configuration () = (runtime_state ()).machines
let media_reader_declarations () = (runtime_state ()).media_readers
let source_config () = Option.map snd (runtime_state ()).source
let turned_off_ids () = (runtime_state ()).turned_off_ids

let operator_keeper_readers () =
  Option.map
    (fun (config : Runtime_schema.config) -> config.operator_keeper_readers)
    (source_config ())
;;

let get_default_runtime () = (runtime_state ()).default_runtime

let get_runtimes () = Index.rows (runtime_state ()).runtimes

let host_admission_capacity account =
  Admission_accounts.find_opt
    (Llm_provider.Provider_config.Admission_account.to_string account)
    (runtime_state ()).host_admission_caps

let get_default_route_and_runtimes () =
  let state = runtime_state () in
  let route =
    match state.default_route with
    | Some _ as route -> route
    | None -> Option.map (fun (runtime : t) -> runtime.id) state.default_runtime
  in
  route, state.default_runtime, Index.rows state.runtimes
;;

let get_runtime_ids () = runtime_ids (get_runtimes ())
let exact_slot_degradation () = (runtime_state ()).exact_slots
let exact_slot_body_deadline_gaps () = (exact_slot_degradation ()).gaps

let steps_passed_over () = passed_over (runtime_state ())

let accounts_passed_over () = (runtime_state ()).account_faults

let startup_report_to_yojson () =
  let state = runtime_state () in
  startup_degradation_to_yojson
    ~exact_slots:state.exact_slots
    ~exact_registry_stale:(exact_output_registry_stale ())
    ~passed_over:(passed_over state)
    ~accounts:state.account_faults
;;

let jobs () = (runtime_state ()).jobs

let default_runtime_id_or_fail () =
  match (runtime_state ()).default_runtime with
  | Some rt -> rt.id
  | None when Runtime_startup_state.requires_setup () ->
    let message =
      match Runtime_startup_state.get () with
      | Setup_required reason -> Runtime_startup_state.message reason
      | Not_initialized | Available -> "Model setup required"
    in
    failwith message
  | None ->
    failwith
      "Runtime.get_default_runtime_id: default runtime not initialized; \
       Runtime.init_default must run at startup (no silent fallback — RFC-0206 §2.1)"
;;

(* The order [\[runtime\].default] names, as the file writes it. This is what a
   keeper with no assignment is routed by, resolved through
   {!resolve_assignment} like any assignment. {!get_default_runtime_id} answers
   with the runtime that order enters on, which is what a reader naming a model
   wants. *)
let get_default_route () =
  match (runtime_state ()).default_route with
  | Some route -> route
  | None -> default_runtime_id_or_fail ()
;;

let runtimes_and_media () =
  let state = runtime_state () in
  Index.rows state.runtimes, state.media
;;

let declared_runtimes_and_media () =
  let state = runtime_state () in
  Index.rows state.runtimes @ state.unread, state.media
;;

(* Keeper-to-runtime assignment is sourced per-keeper in Multi_account (#55931):
   - Person Keeper -> explicit runtime from Authz_keeper_state (never host defaults).
   - Operator Keeper -> [[runtime.assignments]] in runtime.toml (falling back to
     default route at the caller).
   - Unregistered / uncertain zone -> None (fail closed). *)
let runtime_id_for_keeper (keeper_name : string) : string option =
  match Runtime_account_access.current () with
  | Some (Runtime_account_access.Multi_account { zone; base_path = _; now = _ }) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> None
     | Ok trusted ->
       let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       (match Authz_keeper_state.engine_owner authz.Authz_state.keepers keeper_name with
        | Some (Authz_keeper_state.Person (owner, keeper_id)) ->
          (match Authz_keeper_state.find authz.Authz_state.keepers ~owner keeper_id with
           | Some keeper ->
             Option.map Authz_types.Runtime_id.to_string keeper.Authz_keeper_state.runtime
           | None -> None)
        | Some Authz_keeper_state.Operator ->
          assigned (runtime_state ()).keeper_assignments keeper_name
        | None -> None))
  | Some (Runtime_account_access.Host_tool _) | None ->
    assigned (runtime_state ()).keeper_assignments keeper_name
;;

let keeper_assignments () =
  let reading = Runtime_account_access.read_once () in
  Index.rows (runtime_state ()).keeper_assignments
  |> List.filter (fun (keeper_name, (_ : string)) ->
    not (Runtime_account_access.names_persons_keeper reading keeper_name))
;;

let media_overrides () = (runtime_state ()).media

(* The orders of the file, each as the runtimes it calls. Reads the Atomic ref
   set by [init_default]. *)
let lanes () = Index.rows (runtime_state ()).lanes

(* [lsp.servers] per language: the operator's command where one was written,
   the client's own table otherwise. Reads the Atomic ref set by
   [init_default], so a reload is seen by the next language server started. *)
let lsp_servers () : Lsp_process_manager.language -> string * string list =
  let overrides = (runtime_state ()).lsp_servers in
  fun language ->
    match List.assoc_opt (Lsp_process_manager.lang_id_of_language language) overrides with
    | Some command -> command
    | None -> Lsp_process_manager.command_of_language language

(* Resolve a runtime by its binding-key id ["provider.model"].  The
   keeper turn driver dispatches to the requested runtime assignment (or the
   default) instead of unconditionally the default; an
   unknown id returns [None] so the driver fails fast (no silent substitution).
   In multi-account mode, reads the person side-table rather
   than operator runtime tables. *)
let get_runtime_by_id_in (state : loaded_state) (id : string) : t option =
  match Runtime_account_access.current () with
  | Some (Runtime_account_access.Multi_account { zone; base_path; now = _ }) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> None
     | Ok trusted ->
       let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       if is_registered_person_runtime authz id
       then lookup_person_runtime_in_trusted ~base_path state trusted id
       else Index.find state.runtimes id)
  | Some (Runtime_account_access.Host_tool _) | None ->
    Index.find state.runtimes id
;;

let get_runtime_by_id id = get_runtime_by_id_in (runtime_state ()) id

let resolve_host_assignment (state : loaded_state) (assigned_id : string) =
  match Index.find state.lanes assigned_id with
  | Some lane -> `Lane lane
  | None ->
    (match Index.find state.runtimes assigned_id with
     | Some runtime -> `Lane (Runtime_lane.make ~id:runtime.id [ runtime.id ])
     | None -> `Missing)
;;

(* Resolve the route of a turn to a lane. The file names orders alone; the turn
   driver also hands over the id of the runtime that answers a turn under way,
   and that comes to a lane holding that runtime alone. An order is looked up
   first.
   In multi-account mode, IDs registered in Authz_runtime_state resolve ONLY via
   the person side-table (never falling back to host lanes); non-person IDs
   resolve via host lanes/runtimes. *)
let resolve_assignment_in (state : loaded_state) (assigned_id : string) =
  match Runtime_account_access.current () with
  | Some (Runtime_account_access.Multi_account { zone; base_path; now = _ }) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> `Missing
     | Ok trusted ->
       let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       if is_registered_person_runtime authz assigned_id
       then
         (match lookup_person_runtime_in_trusted ~base_path state trusted assigned_id with
          | Some runtime -> `Lane (Runtime_lane.make ~id:runtime.id [ runtime.id ])
          | None -> `Missing)
       else resolve_host_assignment state assigned_id)
  | Some (Runtime_account_access.Host_tool _) | None ->
    resolve_host_assignment state assigned_id
;;

let resolve_assignment (assigned_id : string) =
  resolve_assignment_in (runtime_state ()) assigned_id
;;

module Routing = struct
  type snapshot = loaded_state
  let capture = runtime_state
  let resolve_assignment = resolve_assignment_in
  let get_runtime_by_id = get_runtime_by_id_in
end

let resolve_assignment_for_keeper ~keeper_name (assigned_id : string) =
  let state = runtime_state () in
  match Runtime_account_access.current () with
  | Some (Runtime_account_access.Multi_account { zone; base_path; now = _ }) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> `Missing
     | Ok trusted ->
       let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       (match Authz_keeper_state.engine_owner authz.Authz_state.keepers keeper_name with
        | Some (Authz_keeper_state.Person _) ->
          (match lookup_person_runtime_in_trusted ~base_path state trusted assigned_id with
           | Some runtime -> `Lane (Runtime_lane.make ~id:runtime.id [ runtime.id ])
           | None -> `Missing)
        | Some Authz_keeper_state.Operator ->
          if is_registered_person_runtime authz assigned_id
          then `Missing
          else resolve_host_assignment state assigned_id
        | None -> `Missing))
  | Some (Runtime_account_access.Host_tool _) | None ->
    resolve_host_assignment state assigned_id
;;

type spill =
  | Own_assignment_only
  | Operator_keeper_spill
[@@deriving eq]

(* The same admission [Keeper_turn_opening.owner] reads: a
   registered operator Keeper's turns walk as operator turns, so they are the
   turns that go on into the spare lane. *)
let spill_of_keeper ~keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Registered_operator_keeper -> Operator_keeper_spill
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper
  | Runtime_account_access.Authz_uncertain -> Own_assignment_only
;;

(* Which ids a person registered as a runtime, or [None] while the
   authorization zone cannot say; then no spare candidate joins a walk. Outside
   the multi-account server no person registers one. *)
let person_runtime_test () =
  match Runtime_account_access.current () with
  | Some (Runtime_account_access.Multi_account { zone; base_path = _; now = _ }) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> None
     | Ok trusted ->
       let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       Some (is_registered_person_runtime authz))
  | Some (Runtime_account_access.Host_tool _) | None -> Some (fun (_ : string) -> false)
;;

(* A spare candidate joins only when the host table binds it, its context
   window is known, and that window is at least the smallest the lane's own
   candidates know: the turn's budget is shaped from the own candidates alone,
   so a spare candidate never receives a prompt larger than its window. The
   raw window is compared, so Keepers with different context overrides get the
   same spare candidates. *)
let lane_walk_in (state : loaded_state) ~person_runtime ?keeper_name ~spill lane =
  match spill, Option.bind state.spare_lane_id (Index.find state.lanes) with
  | Own_assignment_only, (Some _ | None) | Operator_keeper_spill, None ->
    Runtime_lane.own_walk ?keeper_name lane
  | Operator_keeper_spill, Some spare ->
    let window runtime_id =
      Option.bind
        (Index.find state.runtimes runtime_id)
        (fun runtime -> Option.map fst (Runtime_instance.resolve_max_context_of_runtime runtime))
    in
    let own_floor =
      List.fold_left
        (fun floor runtime_id ->
           match window runtime_id, floor with
           | None, (Some _ | None) -> floor
           | Some size, None -> Some size
           | Some size, Some smallest -> Some (Runtime_context_laws.tighter Fun.id smallest size))
        None
        (Runtime_lane.ordered_candidates lane)
    in
    (match own_floor, person_runtime () with
     | None, (Some _ | None) | Some _, None -> Runtime_lane.own_walk ?keeper_name lane
     | Some floor, Some is_person_runtime ->
       Runtime_lane.with_spare ?keeper_name lane ~spare ~admit:(fun runtime_id ->
         Runtime_context_laws.admits_spare floor (window runtime_id)
         && not (is_person_runtime runtime_id)))
;;

let lane_walk ?keeper_name ~spill lane =
  lane_walk_in (runtime_state ()) ~person_runtime:person_runtime_test ?keeper_name ~spill lane
;;

type dashboard_runtime_resolved_snapshot =
  { rs_default_route : string option
  ; rs_default_runtime : t option
  ; rs_runtimes : t list
  ; rs_assignments : (string * string) list
  ; rs_lanes : Runtime_lane.t list
  ; rs_config_path : string option
  ; rs_source : (Runtime_config_projection.config_source_revision * Runtime_schema.config) option
  ; rs_order_refusals : order_refusal list
  ; rs_resolve_assignment : string -> [ `Lane of Runtime_lane.t | `Missing ]
  }

let dashboard_runtime_resolved_snapshot () =
  let state = runtime_state () in
  { rs_default_route = state.default_route
  ; rs_default_runtime = state.default_runtime
  ; rs_runtimes = Index.rows state.runtimes
  ; rs_assignments = Index.rows state.keeper_assignments
  ; rs_lanes = Index.rows state.lanes
  ; rs_config_path = state.config_path
  ; rs_source = state.source
  ; rs_order_refusals = state.order_refusals
  ; rs_resolve_assignment = resolve_assignment_in state
  }
;;

type keeper_dispatch_snapshot =
  { route : string option
  ; candidates : (string * Runtime_candidate_backpressure.candidate option) list
  }

(* The candidates are those the Keeper's walk calls, spare ones included for
   an operator Keeper, so an edit of the spare lane or of [\[runtime\].spare]
   changes the snapshot and wakes a Keeper waiting on it. *)
let host_keeper_dispatch_snapshot (state : loaded_state) ~keeper_name ~spill ~person_runtime =
  let route =
    match assigned state.keeper_assignments keeper_name with
    | Some route -> Some route
    | None -> state.default_route
  in
  let candidates =
    match Option.map (resolve_host_assignment state) route with
    | Some (`Lane lane) ->
      Runtime_lane.walk_ids (lane_walk_in state ~person_runtime ~keeper_name ~spill lane)
      |> List.map (fun id ->
        ( id
        , Option.map
            (fun (runtime : t) -> runtime.candidate_backpressure)
            (Index.find state.runtimes id) ))
    | Some `Missing | None -> []
  in
  { route; candidates }
;;

let keeper_dispatch_snapshot ~keeper_name =
  let state = runtime_state () in
  match Runtime_account_access.current () with
  | Some (Runtime_account_access.Multi_account { zone; base_path; now = _ }) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> { route = None; candidates = [] }
     | Ok trusted ->
       let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       (match Authz_keeper_state.engine_owner authz.Authz_state.keepers keeper_name with
        | Some (Authz_keeper_state.Person (owner, keeper_id)) ->
          let route =
            match Authz_keeper_state.find authz.Authz_state.keepers ~owner keeper_id with
            | Some keeper ->
              Option.map Authz_types.Runtime_id.to_string keeper.Authz_keeper_state.runtime
            | None -> None
          in
          let candidates =
            match Option.bind route (lookup_person_runtime_in_trusted ~base_path state trusted) with
            | Some runtime -> [ runtime.id, Some runtime.candidate_backpressure ]
            | None -> []
          in
          { route; candidates }
        | Some Authz_keeper_state.Operator ->
          host_keeper_dispatch_snapshot state ~keeper_name ~spill:Operator_keeper_spill
            ~person_runtime:(fun () -> Some (is_registered_person_runtime authz))
        | None -> { route = None; candidates = [] }))
  | Some (Runtime_account_access.Host_tool _) | None ->
    host_keeper_dispatch_snapshot state ~keeper_name ~spill:(spill_of_keeper ~keeper_name)
      ~person_runtime:person_runtime_test
;;

let same_keeper_dispatch left right =
  Option.equal String.equal left.route right.route
  && List.equal
       (fun (left_id, left_cell) (right_id, right_cell) ->
         String.equal left_id right_id
         (* Catalog publication preserves this cell only for an unchanged
            resolved dispatch binding, including its credential identity. *)
         && Option.equal Runtime_candidate_backpressure.same_published_candidate
              left_cell right_cell)
       left.candidates right.candidates
;;

(* A keeper assignment is a routing label: it names an order. The binding a turn actually opens is the lane's first
   candidate for this Keeper (which rotates deterministically when the lane
   declares [order = "spread_by_keeper"]) — the rule
   [Keeper_unified_turn_pre_dispatch.build_runtime_execution] already applies to
   pick its entry runtime. A caller that needs a concrete binding (a provider
   posture, a declared byte ceiling, a catalog row) resolves the label here;
   [get_runtime_by_id] knows nothing about lanes and answers [None] for a lane
   name. *)
let entry_runtime_id_of_route ?keeper_name (route : string) : string option =
  match resolve_assignment route with
  | `Lane lane ->
    (match Runtime_lane.ordered_candidates_for ?keeper_name lane with
     | entry :: _ -> Some entry
     (* A lane with no candidates is refused while loading the configuration. *)
     | [] -> None)
  | `Missing -> None
;;

let temperature_of_runtime_id (id : string) : float option =
  Option.bind (get_runtime_by_id id) temperature_of_runtime
;;

let top_p_of_runtime_id (id : string) : float option =
  match get_runtime_by_id id with
  | Some rt -> rt.model.top_p
  | None -> None
;;

let reasoning_effort_of_runtime_id (id : string)
  : Llm_provider.Reasoning_effort.t option
  =
  match get_runtime_by_id id with
  | Some rt -> rt.model.reasoning_effort
  | None -> None
;;

let context_rollover_threshold_of_runtime_id (id : string) : float option =
  match get_runtime_by_id id with
  | Some rt -> rt.model.context_rollover_threshold
  | None -> None
;;

let tail_window_messages_of_runtime_id (id : string) : int option =
  match get_runtime_by_id id with
  | Some rt -> rt.model.tail_window_messages
  | None -> None
;;

let compaction_keep_ratio_of_runtime_id (id : string) : float option =
  match get_runtime_by_id id with
  | Some rt -> rt.model.compaction_keep_ratio
  | None -> None
;;

let agent_compaction_threshold_of_runtime_id (id : string) : float option =
  match get_runtime_by_id id with
  | Some rt -> rt.model.agent_compaction_threshold
  | None -> None
;;




let quota_scope_of_runtime_id (id : string) : Runtime_quota_window.scope option =
  match get_runtime_by_id id with
  | Some rt -> Some (quota_scope_of_runtime rt)
  | None -> None
;;

(* per-million-token pricing declared on the [id] binding's
   runtime.toml table. Projects straight off the retained [rt.binding]
   (price_input/price_output are [Runtime_schema.binding] option fields),
   same shape as [Runtime_instance.max_context_of_runtime]. Returns (None, None) when the
   runtime is unknown OR the operator left the rates unset — the turn-record
   writer stores those Nones so the dashboard renders cost absence ("미상")
   rather than fabricating Claude $3/$15 defaults. Partial config (only one
   rate set) is preserved field-by-field; the cost view then cannot compute
   and also renders absence. *)
let pricing_of_runtime_id (id : string) : float option * float option =
  match get_runtime_by_id id with
  | Some rt -> (rt.binding.price_input, rt.binding.price_output)
  | None -> (None, None)
;;

(* A model-less owner server reports explicit setup-required. Other missing
   initialization remains a programming error; neither invents a runtime ID. *)
let get_default_runtime_id () =
  default_runtime_id_or_fail ()
;;

let called_by_jobs (config : Runtime_schema.config) =
  let runtimes, dropped = partition_bindings config config.bindings in
  (* A job goes past an account at fault whether or not anything calls it. *)
  let at_fault =
    Runtime_config_load.runtime_ids_of_accounts (Runtime_account_admission.faults config runtimes) runtimes
  in
  let (passed : Runtime_order_admission.passed) =
    Runtime_order_admission.pass_over ~dropped config runtimes
    |> Result.value ~default:(Runtime_order_admission.nothing_passed config runtimes)
  in
  let called =
    runtime_ids (Runtime_config_load.still_called passed runtimes)
    |> List.filter (fun id -> not (List.mem id at_fault))
  in
  List.map
    (fun (job : Runtime_schema.exact_output_lane_decl) ->
       ( Runtime_schema.exact_lane_key job.owner
       , List.filter (fun id -> List.mem id called) job.slot_ids ))
    passed.jobs
;;
