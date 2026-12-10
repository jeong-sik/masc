(* GET /api/v1/runtime/resolved — single source of truth for "what runtime,
   model, and max-context is actually applied" (bugs #14/#15/#36):

   - #15: max-context previously diverged across three sources (runtime.toml
     override, AGENT_CORE hardcoded defaults, AGENT_CORE capability catalog cap). This
     document reports the one value [Runtime_instance.max_context_of_runtime] resolves,
     plus the binding/provider/model declaration or capability that
     produced it ([Runtime_instance.resolve_max_context_of_runtime]).
   - #14: the settings panel previously rendered only explicit
     [\[runtime.assignments\]] entries. [assignments] here joins every
     configured keeper — including ones riding [\[runtime\].default] with no
     explicit entry — so the frontend never has to reconstruct that join.
   - #36: this is the one place an operator can see the resolved
     runtime/model actually in effect. *)

let string_opt_json = Json_util.string_opt_to_json
let int_opt_json = Json_util.int_opt_to_json

type credential_state =
  | Credential_configured
  | Credential_not_required
  | Credential_client_managed
  | Credential_person_scoped
  | Credential_missing
  | Credential_unconfigured

let credential_state_to_wire = function
  | Credential_configured -> "configured"
  | Credential_not_required -> "not_required"
  | Credential_client_managed -> "client_managed"
  | Credential_person_scoped -> "person_scoped"
  | Credential_missing -> "missing"
  | Credential_unconfigured -> "unconfigured"
;;

let credential_state_rank = function
  | Credential_configured -> 0
  | Credential_person_scoped -> 1
  | Credential_client_managed -> 2
  | Credential_not_required -> 3
  | Credential_missing -> 4
  | Credential_unconfigured -> 5
;;

let runtime_credential_state (rt : Runtime_instance.t) : credential_state =
  match rt.execution with
  | Runtime_execution.Agent_core sealed ->
    if Runtime_account_access.is_person_api sealed
    then Credential_person_scoped
    else (
      match Runtime_account_access.api_credential_kind sealed with
      | Runtime_account_access.Person_scoped -> Credential_person_scoped
      | Runtime_account_access.External_refreshable -> Credential_client_managed
      | Runtime_account_access.Static_present -> Credential_configured
      | Runtime_account_access.Static_absent ->
        (match rt.credential_admission with
         | None -> Credential_missing
         | Some admission ->
           (match Runtime_credential_selection.requirement admission with
            | Runtime_credential_selection.Not_required -> Credential_not_required
            | Runtime_credential_selection.Unknown_provider
            | Runtime_credential_selection.Required_undeclared
            | Runtime_credential_selection.Required_env _
            | Runtime_credential_selection.Required_inline
            | Runtime_credential_selection.Required_file -> Credential_missing)))
  | Runtime_execution.Claude_code _ ->
    if Runtime_execution.is_person_execution rt.execution
    then Credential_person_scoped
    else (
      (* [Runtime_adapter.claude_code_execution] already validated and captured
         [File] keys at load time via [Runtime_official_account.capture_on_key];
         avoid re-statting the live file on every read. *)
      match rt.provider.credentials with
      | Some (Runtime_schema.File _) -> Credential_configured
      | Some (Runtime_schema.Env env_key) ->
        if Option.fold ~none:false ~some:(fun v -> String.trim v <> "") (Sys.getenv_opt env_key)
        then Credential_configured
        else Credential_missing
      | Some (Runtime_schema.Inline raw) ->
        if String.trim raw <> "" then Credential_configured else Credential_missing
      | None -> Credential_client_managed)
  | Runtime_execution.Acp _ ->
    if Runtime_execution.is_person_execution rt.execution
    then Credential_person_scoped
    else Credential_client_managed
  | Runtime_execution.Codex_app_server _ ->
    if Runtime_execution.is_person_execution rt.execution
    then Credential_person_scoped
    else (
      match rt.provider.credentials with
      | Some (Runtime_schema.File path) ->
        if Result.is_ok (Runtime_api_key_file.read_file path)
        then Credential_configured
        else Credential_missing
      | Some (Runtime_schema.Env env_key) ->
        if Option.fold ~none:false ~some:(fun v -> String.trim v <> "") (Sys.getenv_opt env_key)
        then Credential_configured
        else Credential_missing
      | Some (Runtime_schema.Inline raw) ->
        if String.trim raw <> "" then Credential_configured else Credential_missing
      | None -> Credential_client_managed)
;;

let best_credential_state (states : credential_state list) : credential_state =
  List.fold_left
    (fun best cur ->
      if credential_state_rank cur < credential_state_rank best then cur else best)
    Credential_unconfigured
    states
;;

(* RFC quotas D4, order 1: no key, or no credential declared at all. *)
let key_missing = function
  | Credential_missing | Credential_unconfigured -> true
  | Credential_configured
  | Credential_not_required
  | Credential_client_managed
  | Credential_person_scoped -> false
;;

(* What a projection is for. A read carries everything a person reads; the
   standing comparison that decides a broadcast leaves out what changes
   without the standing changing: admission counters and the time of the
   last answer (RFC quotas D4). *)
type purpose =
  | Read
  | Standing_comparison

(* The rate limit this process holds for a runtime, and the moment the
   provider's own Retry-After ends it when that is still ahead of [now]. *)
let runtime_rate_limit ~now observed : bool * float option =
  match observed with
  | Some
      { Runtime_candidate_backpressure.rate_limit =
          Some (Runtime_candidate_backpressure.Unknown_scope_rate_limit { noted_at; retry_after })
      ; failed_attempt = _
      } ->
    let resets_at =
      match Keeper_runtime_failure_route.usable_retry_after retry_after with
      | Some wait when Float.compare (noted_at +. wait) now > 0 -> Some (noted_at +. wait)
      | Some _ | None -> None
    in
    true, resets_at
  | Some { Runtime_candidate_backpressure.rate_limit = None; failed_attempt = _ } | None ->
    false, None
;;

(* The last attempt on a runtime that failed without answering. The lane walk
   reads it to try this runtime after the candidates that answered, except in
   the walk of the Keeper that recorded it; only an answer
   clears it. *)
let runtime_failed_attempt_json observed : Yojson.Safe.t =
  match observed with
  | Some
      { Runtime_candidate_backpressure.failed_attempt =
          Some
            (Runtime_candidate_backpressure.Failed_attempt
               { noted_at; failure; recorded_by })
      ; rate_limit = _
      } ->
    `Assoc
      [ "noted_at", `Float noted_at
      ; "failure", `String (Runtime_candidate_backpressure.attempt_failure_to_wire_name failure)
      ; "recorded_by", `String (Runtime_candidate_backpressure.recorder_keeper_name recorded_by)
      ]
  | Some { Runtime_candidate_backpressure.failed_attempt = None; rate_limit = _ } | None -> `Null
;;

let runtime_resolution_json ~purpose ~now (rt : Runtime_instance.t) : Yojson.Safe.t =
  let exact_slot_group =
    Runtime.exact_slot_list_key_of_api_format rt.provider.api_format
  in
  let effective_max_context, source =
    match Runtime_instance.resolve_max_context_of_runtime rt with
    | Some resolution -> resolution
    | None ->
      failwith
        (Printf.sprintf
           "runtime resolved projection invariant violated: runtime %S has no max-context resolution"
           rt.id)
  in
  (* Life state: the quota window says whether the
     provider side of this runtime is currently refusing work (2026-09-12
     operator ask: the runtime list shows what exists, not what is alive).
     The row carries the window's own entry: who set it (a 402, the
     provider's hard quota, or a usage read) and when it ends. A stated reset
     is the provider's deadline; without one the scope rests until the
     fallback cap after it was noted, and the next success on the scope
     clears it sooner. A numeric "remaining" is not honest: providers do not
     expose it. *)
  let quota_scope = Runtime_instance.quota_scope_of_runtime rt in
  let quota_rest =
    match Runtime_quota_window.spent ~scope:quota_scope ~now with
    | None -> `Null
    | Some { Runtime_quota_window.cause; rest } ->
      let reset_stated, until =
        match rest with
        | Runtime_quota_window.Reset_stated at -> true, at
        | Runtime_quota_window.Observed_until at -> false, at
      in
      `Assoc
        [ "cause", `String (Runtime_quota_window.cause_to_wire_name cause)
        ; "reset_stated", `Bool reset_stated
        ; "until", `Float until
        ]
  in
  (* The provider refused this runtime's credential and no call on it has
     been answered since. It is not a rest: nothing waits on it. It stays
     until a call on the same credential is answered, so a replaced
     credential that nothing has called yet still shows. The other refusals
     of the scope are not a refused credential; the standing of the Quotas
     RFC shows them (A1), so this field leaves them out. *)
  let credential_refused_at =
    match Runtime_credential_refusal.refused ~scope:quota_scope with
    | Some (Runtime_credential_refusal.Credential_rejected, at) -> Some at
    | Some
        ( ( Runtime_credential_refusal.Refused_without_reason
          | Runtime_credential_refusal.Every_request_refused )
        , (_ : float) )
    | None -> None
  in
  (* A rate limit is a separate fact from the quota window: it is this
     process's own observation of a 429 on this runtime. The provider's stated
     Retry-After deadline or a successful answer clears it. A limit without a
     stated wait stays until success and has no [rate_limit_resets_at]. *)
  let observed =
    Runtime_candidate_backpressure.candidate_backpressure ~now
      ~candidate:rt.candidate_backpressure
  in
  let rate_limited, rate_limit_resets_at = runtime_rate_limit ~now observed in
  (* The standing the Quotas now tab draws, decided by the proved function.
     It reads the cell, window and refusal table again, so a write between
     the two reads can leave the fields above one observation behind it.
     Those fields move out in a later layer of the RFC (A1). *)
  let standing, last_answered =
    Runtime_standing.runtime ~now ~rest_sec:Keeper_turn_driver.rate_limit_rest_sec
      (Runtime_standing.read_scope ~now
         ~key_missing:(key_missing (runtime_credential_state rt))
         ~scope:quota_scope)
      rt.candidate_backpressure
  in
  let evidence_fields =
    match purpose with
    | Read -> [ "last_success", Runtime_standing.answered_to_json last_answered ]
    | Standing_comparison -> []
  in
  let media_caps = Runtime_instance.effective_media_capabilities rt in
  let supports_image_input =
    Llm_provider.Capabilities.supports_image_input_of_media media_caps
  in
  let supports_image_output =
    Llm_provider.Capabilities.supports_image_output_of_media media_caps
  in
  let capabilities_json =
    `Assoc
      [ "supports_image_input", `Bool supports_image_input
      ; "supports_image_output", `Bool supports_image_output
      ; "vision_input", `Bool supports_image_input
      ; "image_output", `Bool supports_image_output
      ; ( "image_output_contract"
        , `String
            (Llm_provider.Capabilities.image_output_contract_to_string
               media_caps.image_output) )
      ]
  in
  `Assoc
    ([ "id", `String rt.id
    ; "provider", `String rt.provider.display_name
      (* The [providers.<id>] table this binding belongs to. The display name
         above is prose; an editor that opens the provider's table needs the
         key. *)
    ; "provider_id", `String rt.provider.id
    ; "model", `String rt.model.api_name
    ; "supports_image_input", `Bool supports_image_input
    ; "supports_image_output", `Bool supports_image_output
    ; "vision_input", `Bool supports_image_input
    ; "image_output", `Bool supports_image_output
    ; "capabilities", capabilities_json
    ; ( "declared_image_input"
      , Json_util.bool_opt_to_json
          (Option.bind rt.model.capabilities (fun caps -> caps.Runtime_schema.supports_image_input)) )
    ; ( "declared_image_output"
      , Json_util.bool_opt_to_json
          (Option.bind rt.model.capabilities (fun caps -> caps.Runtime_schema.supports_image_output)) )
    ; ( "api_max_concurrent"
      , Json_util.int_opt_to_json
          (match rt.execution with
           | Runtime_execution.Agent_core _ -> rt.binding.max_concurrent
           | Codex_app_server _ | Claude_code _ | Acp _ -> None) )
    ; "exact_slot_group", `String exact_slot_group
      (* An exact HTTP slot on this runtime would be refused on save: its
         provider declares no exact-body-timeout-s (rule 3, #38779). The
         lane pickers read this instead of discovering it from the 400. *)
    ; ( "exact_body_deadline_missing"
      , `Bool
          (Runtime.exact_slot_lacks_body_deadline
             ~target_source:(Runtime.exact_output_target_source ())
             rt) )
    ; "effective_max_context", `Int effective_max_context
    ; "max_context_source", `String (Runtime_instance.max_context_source_to_string source)
    ; "max_output_tokens", int_opt_json (Runtime_instance.max_output_tokens_of_runtime rt)
      (* The effort this binding declares. Bindings of one model that differ
         only in effort share provider, model and context, so without it the
         picker draws them as identical rows. [null] is an unset effort, not
         an unknown one.

         This is declared intent. The native transport owns admission:
         Claude Code maps minimal/ultra to low/max in its CLI vocabulary,
         while Codex consults the client's model/effort advertisement.
         Actual client results remain the execution evidence. Surfacing
         admitted effort belongs to the detail view. *)
    ; ( "declared_reasoning_effort"
      , match rt.model.reasoning_effort with
        | Some effort -> `String (Llm_provider.Reasoning_effort.to_string effort)
        | None -> `Null )
    ; "is_local", `Bool (Runtime_instance.is_local_runtime rt)
    ; "is_default", `Bool rt.binding.is_default
    ; "credential_state", `String (credential_state_to_wire (runtime_credential_state rt))
    ; "quota_rest", quota_rest
    ; ( "credential_refused_at"
      , match credential_refused_at with Some t -> `Float t | None -> `Null )
    ; "rate_limited", `Bool rate_limited
    ; ( "rate_limit_resets_at"
      , match rate_limit_resets_at with Some t -> `Float t | None -> `Null )
    ; "failed_attempt", runtime_failed_attempt_json observed
    ; "standing", Runtime_standing.to_json standing
    ]
    @ evidence_fields)
;;

(* Where a lane on this surface comes from. [Declared] is a
   [runtime.lanes.<id>] table: the routing endpoint edits it, and a keeper
   assigned to it walks every candidate. [From_assignment] is the
   one-candidate lane [Runtime.resolve_assignment] makes on the spot for an
   assignment that names a runtime rather than a lane -- no table declares it,
   so it has no failover to walk and [remove] has nothing to delete. The two
   used to reach the surface as the same row, which left the reader no way to
   tell a lane that walks from one that cannot. *)
type lane_origin =
  | Declared
  | From_assignment

let lane_json ((lane : Runtime_lane.t), origin) : Yojson.Safe.t =
  `Assoc
    [ "id", `String (Runtime_lane.id lane)
    ; "runtime_ids", Json_util.json_string_list (Runtime_lane.ordered_candidates lane)
    ; "order", `String (Runtime_lane.order_to_string (Runtime_lane.order lane))
    ; ( "declared"
      , `Bool (match origin with Declared -> true | From_assignment -> false) )
    ]
;;

let resolved_assignment_json
    (resolution : [ `Lane of Runtime_lane.t | `Unavailable of Runtime.missing_catalog_model | `Missing ])
  : Yojson.Safe.t
  =
  match resolution with
  | `Lane lane -> `Assoc [ "kind", `String "lane"; "id", `String (Runtime_lane.id lane) ]
  | `Unavailable missing ->
      `Assoc
        [ "kind", `String "unavailable"
        ; "id", `String missing.runtime_id
        ; "reason", `Assoc
            [ "kind", `String "missing_catalog_model"
            ; "message", `String ("Capability catalog entry unavailable: " ^ Runtime.missing_catalog_model_to_string missing)
            ; "provider_id", `String missing.provider_id
            ; "provider_label", `String missing.provider_label
            ; "model_id", `String missing.model_id
            ]
        ]
  | `Missing -> `Assoc [ "kind", `String "missing"; "id", `Null ]
;;

(* Mirrors [Keeper_meta_contract.runtime_id_of_meta]: a keeper with no
   [\[runtime.assignments\]] entry (or a blank one) runs on [\[runtime\].default].
   Duplicating that exact fallback here (rather than only reporting explicit
   assignments) is bug #14's fix — the resolved document must match what a
   turn actually dispatches to. *)
let assignment_target (snapshot : Runtime.dashboard_runtime_resolved_snapshot) (keeper_name : string)
  : string * string option
  =
  match List.assoc_opt keeper_name snapshot.rs_assignments with
  | Some id when String.trim id <> "" -> "explicit", Some (String.trim id)
  | Some _ | None ->
    (* The route the default names, which is what [resolve_assignment] is given
       for a keeper with no assignment; [default] is only the runtime it enters
       on. *)
    "default", Option.bind snapshot.rs_default_runtime (fun _ -> snapshot.rs_default_route)
;;

let assignment_json (snapshot : Runtime.dashboard_runtime_resolved_snapshot) (keeper_name : string) : Yojson.Safe.t =
  let assignment_source, runtime_id = assignment_target snapshot keeper_name in
  let resolved =
    match runtime_id with
    | Some id -> resolved_assignment_json (snapshot.rs_resolve_assignment id)
    | None -> `Assoc [ "kind", `String "missing"; "id", `Null ]
  in
  `Assoc
    [ "keeper", `String keeper_name
    ; "assignment_source", `String assignment_source
    ; "resolved", resolved
    ]
;;

(* Union of explicit [\[runtime.assignments\]] keys and the keeper registry:
   an assignment can name a keeper whose directory has not materialized yet,
   and the registry can list keepers with no assignment at all (the default
   riders bug #14 is about). *)
let all_keeper_names ~snapshot ~(config : Workspace.config) : string list =
  let assigned = List.map fst snapshot.Runtime.rs_assignments in
  let registered =
    (match Keeper_meta_store.keeper_names_result config with
     | Ok names -> names
     | Error detail ->
       Log.Keeper.warn "all_keeper_names: keeper names unread: %s" detail;
       [])
  in
  assigned @ registered |> List.sort_uniq String.compare
;;

(* Declared lanes plus the lanes an assignment resolves to on its own. A keeper
   assigned to a bare runtime id dispatches through a lane that no
   [\[runtime.lanes\]] table declares, and reporting only declared lanes would
   hide that lane's candidates from the document that is supposed to say what
   dispatch will do. *)
let dispatchable_lanes ~keeper_names (snapshot : Runtime.dashboard_runtime_resolved_snapshot)
  : (Runtime_lane.t * lane_origin) list
  =
  let declared = snapshot.rs_lanes in
  let seen = List.map Runtime_lane.id declared in
  let implicit =
    keeper_names
    |> List.filter_map (fun keeper -> snd (assignment_target snapshot keeper))
    |> List.filter_map (fun id ->
      match snapshot.rs_resolve_assignment id with
      | `Lane lane when not (List.mem (Runtime_lane.id lane) seen) -> Some lane
      | `Lane _ | `Missing | `Unavailable _ -> None)
    |> List.sort_uniq (fun a b ->
      String.compare (Runtime_lane.id a) (Runtime_lane.id b))
  in
  List.map (fun lane -> lane, Declared) declared
  @ List.map (fun lane -> lane, From_assignment) implicit
;;

(* The Exact lanes and the runtimes each walks (RFC quotas D12). A Librarian
   or Verifier call moves a runtime's standing like a Keeper call does, so a
   reader that knows only [lanes] would put an account only an Exact lane
   uses in no lane. A registry that cannot be read is said, never shown as no
   lanes. *)
let exact_lanes_json : ((string * string list) list, string) result -> Yojson.Safe.t =
  function
  | Ok lanes ->
    `Assoc
      [ "state", `String "read"
      ; ( "lanes"
        , `List
            (List.map
               (fun (id, runtime_ids) ->
                  `Assoc
                    [ "id", `String id
                    ; "runtime_ids", Json_util.json_string_list runtime_ids
                    ])
               lanes) )
      ]
  | Error reason -> `Assoc [ "state", `String "unavailable"; "reason", `String reason ]
;;

(* Provider-reported usage windows ([Runtime_provider_usage_window]), served
   only by the admin account read [GET /api/v1/runtime/accounts] (RFC
   operator-quota-under-accounts §4.2). Nothing here says whether a provider is
   available: codex-cli 0.156.0's schema tells clients not to infer recovery
   from percentages or reset times, so the numbers are shown as reported.

   The table lives in this process and is not persisted, so a scope that has
   not reported since [provider_usage_windows_since] is shown as exactly that,
   never as an empty or healthy window. Every configured quota scope gets a
   row, plus any scope that reported and is no longer configured. *)
module Usage = Runtime_provider_usage_window

let usage_window_kind_json : Usage.window_kind -> Yojson.Safe.t = function
  | Five_hour -> `Assoc [ "kind", `String "five_hour" ]
  | Seven_day -> `Assoc [ "kind", `String "seven_day" ]
  | Duration_minutes minutes ->
    `Assoc
      [ "kind", `String "duration_minutes"
      ; "minutes", `Int (Usage.Positive_minutes.to_int minutes)
      ]
  | Provider_label label -> `Assoc [ "kind", `String "provider_label"; "label", `String label ]
;;

let usage_window_json ({ window; source; observed_at } : Usage.recorded) : Yojson.Safe.t =
  `Assoc
    [ "limit_id", string_opt_json window.limit_id
    ; "window", usage_window_kind_json window.kind
    ; "utilization", `Assoc (Usage.utilization_fields window.utilization)
    ; "resets_at", int_opt_json window.resets_at
    ; "observed_at", `Float observed_at
    ; "source", `String (Usage.source_to_string source)
    ; "role", `String (Usage.window_role_to_string window.role)
    ]
;;

(* Configured runtimes grouped by quota scope, in first-appearance order: rows
   sharing a credential share one account and so one set of windows. Each
   provider keeps its [display-name] beside its id: the id is the table key a
   join needs, the name is what the operator wrote to read. The runtime ids
   are the join a reader makes to the runtime document: the account labels
   are numbered per response and two documents are two responses. *)
type usage_scope = {
  scope : Runtime_quota_window.scope;
  credential_source : Runtime_quota_window.source;
  providers : (string * string) list;
  credential_states : credential_state list;
  runtime_ids : string list;
}

(* The accounts read lists the operator's accounts, each with where its
   credential lives. A person's scope (a key in the person's account store,
   or a file or home under the person root) is not one of them, whether it
   came with a runtime or from the table. *)
let operator_source scope =
  if Usage.is_person_scope scope
  then None
  else
    match Runtime_quota_window.owner scope with
    | Credential_at source -> Some source
    | Person_api_key_of (_ : Authz_types.Provider_account_id.t) -> None
;;

let usage_scopes (runtimes : Runtime_instance.t list) =
  let add groups (rt : Runtime_instance.t) =
    let scope = Runtime_instance.quota_scope_of_runtime rt in
    match operator_source scope with
    | None -> groups
    | Some credential_source ->
      let provider : Runtime_schema.provider = rt.provider in
      let cred_state = runtime_credential_state rt in
      let named (id, _) = String.equal id provider.id in
      let entry = provider.id, provider.display_name in
      (match List.find_opt (fun known -> Runtime_quota_window.scope_equal known.scope scope) groups with
       | Some _ ->
         List.map
           (fun known ->
              if Runtime_quota_window.scope_equal known.scope scope
              then
                { known with
                  providers =
                    (if List.exists named known.providers then known.providers
                     else known.providers @ [ entry ])
                ; credential_states = cred_state :: known.credential_states
                ; runtime_ids =
                    (if List.mem rt.id known.runtime_ids then known.runtime_ids
                     else known.runtime_ids @ [ rt.id ])
                }
              else known)
           groups
       | None ->
         groups
         @ [ { scope
             ; credential_source
             ; providers = [ entry ]
             ; credential_states = [ cred_state ]
             ; runtime_ids = [ rt.id ]
             } ])
  in
  let configured = List.fold_left add [] runtimes in
  let unconfigured =
    List.filter
      (fun scope ->
         not (List.exists (fun known -> Runtime_quota_window.scope_equal known.scope scope) configured))
      (Usage.recorded_scopes ())
    |> List.sort (fun a b ->
      String.compare (Runtime_quota_window.scope_to_string a) (Runtime_quota_window.scope_to_string b))
  in
  configured
  @ List.filter_map
      (fun scope ->
         Option.map
           (fun credential_source ->
              { scope; credential_source; providers = []; credential_states = []; runtime_ids = [] })
           (operator_source scope))
      unconfigured
;;

let credential_source_json (source : Runtime_quota_window.source) : Yojson.Safe.t =
  match source with
  | Source_provider_row provider -> `Assoc [ "kind", `String "provider_row"; "provider", `String provider ]
  | Source_env name -> `Assoc [ "kind", `String "env"; "name", `String name ]
  | Source_file path -> `Assoc [ "kind", `String "file"; "path", `String path ]
  | Source_official_client_home { client; home } ->
    `Assoc [ "kind", `String "official_client_home"; "client", `String client; "home", `String home ]
;;

let usage_scope_json ~label ~standing
    { scope; credential_source; providers; credential_states; runtime_ids }
  : Yojson.Safe.t
  =
  let state, windows, report_fields =
    match Usage.state ~scope with
    | Not_reported_since_start -> "not_reported_since_start", [], []
    | Reported_no_windows { source; observed_at } ->
        "reported_no_windows", [],
        [ "source", `String (Usage.source_to_string source); "observed_at", `Float observed_at ]
    | Reported (first, rest) -> "reported", List.map usage_window_json (first :: rest), []
  in
  `Assoc
    ([ "scope", `String label
    ; "scope_id", `String (Server_provider_usage_history.scope_id scope)
    ; "credential_source", credential_source_json credential_source
    ; "runtime_ids", `List (List.map (fun id -> `String id) runtime_ids)
    ; "credential_state", `String (credential_state_to_wire (best_credential_state credential_states))
    ; ( "providers"
      , `List
          (List.map
             (fun (id, display_name) ->
                `Assoc [ "id", `String id; "display_name", `String display_name ])
             providers) )
    ; "state", `String state
    ; "windows", `List windows
    ; "standing", standing
    ] @ report_fields)
;;

(* The account's standing from its runtimes' standings in this read, all
   read against the same account facts and rest. A scope with no runtime
   left (only recorded windows) has none. *)
let account_standing_json ~now ~(runtimes : Runtime_instance.t list)
    { scope; credential_source = _; providers = _; credential_states; runtime_ids }
  : Yojson.Safe.t
  =
  let reading =
    Runtime_standing.read_scope ~now
      ~key_missing:(key_missing (best_credential_state credential_states))
      ~scope
  in
  let standings =
    List.filter_map
      (fun id ->
         Option.map
           (fun (rt : Runtime_instance.t) ->
              fst
                (Runtime_standing.runtime ~now
                   ~rest_sec:Keeper_turn_driver.rate_limit_rest_sec reading
                   rt.candidate_backpressure))
           (List.find_opt (fun (rt : Runtime_instance.t) -> String.equal rt.id id) runtimes))
      runtime_ids
  in
  match Runtime_standing.account ~now reading standings with
  | Some standing -> Runtime_standing.to_json standing
  | None -> `Null
;;

let build_projection ~purpose ~now ~generated_at_iso ~(config : Workspace.config) : Yojson.Safe.t =
  (* One read of the loaded state: a reload between two reads could pair a
     default runtime with a list that no longer holds it. *)
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let default_route = snapshot.rs_default_route in
  let default = snapshot.rs_default_runtime in
  let runtimes = snapshot.rs_runtimes in
  (* The keeper directory is listed once too: the lanes an assignment
     implies and the assignment rows then name the same fleet. *)
  let keeper_names = all_keeper_names ~snapshot ~config in
  let admission_fields =
    match purpose with
    | Read ->
      let rows =
        List.filter_map
          (fun (rt : Runtime_instance.t) ->
             match Server_dashboard_http_runtime_info.runtime_admission_json rt with
             | `Null -> None
             | observation ->
               Some (`Assoc ["runtime_id", `String rt.id; "admission", observation]))
          runtimes
      in
      [ "provider_admission", `List rows
      ; "provider_admission_pools", Server_dashboard_admission_pools.json runtimes
      ]
    | Standing_comparison -> []
  in
  (* The Exact lanes' makeup is not a standing, and the registry reads as
     unavailable while a replacement holds its fence: in the comparison it
     would announce a standing change that did not happen. A config commit
     re-reads this document through the [Runtime_config] event. *)
  let exact_lane_fields =
    match purpose with
    | Read ->
      [ "exact_lanes", exact_lanes_json (Server_standalone_lane_projection.lane_runtime_ids ()) ]
    | Standing_comparison -> []
  in
  `Assoc
    ([ "generated_at_iso", `String generated_at_iso
    ; "source", `String "/api/v1/runtime/resolved"
    ; "config_path", string_opt_json snapshot.rs_config_path
    ; "default_route", string_opt_json default_route
    ; ( "default_runtime"
      , match default with
        | Some rt -> runtime_resolution_json ~purpose ~now rt
        | None -> `Null )
    ; "runtimes", `List (List.map (runtime_resolution_json ~purpose ~now) runtimes)
    ; ( "media"
      , `Assoc
          [ "vision_reader", string_opt_json snapshot.rs_media.vision_reader
          ; "image_generator", string_opt_json snapshot.rs_media.image_generator
          ] )
    ; "lanes", `List (List.map lane_json (dispatchable_lanes ~keeper_names snapshot))
    ; "assignments", `List (List.map (assignment_json snapshot) keeper_names)
    ] @ exact_lane_fields @ admission_fields)
;;

(* The admin account read (RFC operator-quota-under-accounts §4.2). The
   default runtime is grouped too; [usage_scopes] adds a provider and a
   runtime id to a scope once, so neither is counted twice. *)
let build_accounts ~generated_at_iso : Yojson.Safe.t =
  let now = Time_compat.now () in
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let runtimes = Option.to_list snapshot.rs_default_runtime @ snapshot.rs_runtimes in
  let scopes = usage_scopes runtimes in
  `Assoc
    [ "generated_at_iso", `String generated_at_iso
    ; "source", `String "/api/v1/runtime/accounts"
    ; "provider_usage_windows_since", `Float Usage.recording_since
    ; ( "provider_usage_windows"
      , `List
          (List.mapi
             (fun index scope ->
                usage_scope_json
                  ~label:(Printf.sprintf "account:%d" (index + 1))
                  ~standing:(account_standing_json ~now ~runtimes scope)
                  scope)
             scopes) )
    ]
;;

let build_at ~now ~generated_at_iso ~config =
  build_projection ~purpose:Read ~now ~generated_at_iso ~config

let build ~generated_at_iso ~config =
  build_at ~now:(Time_compat.now ()) ~generated_at_iso ~config

(* Sampled admission counters and a newer answer do not constitute a
   standing change. *)
let standing ~now ~config =
  build_projection ~purpose:Standing_comparison ~now ~generated_at_iso:"" ~config

let next_standing_change_at ~now =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  Option.to_list snapshot.rs_default_runtime @ snapshot.rs_runtimes
  |> List.filter_map (fun (rt : Runtime_instance.t) ->
       Runtime_standing.next_change ~now ~rest_sec:Keeper_turn_driver.rate_limit_rest_sec
         ~scope:(Runtime_instance.quota_scope_of_runtime rt)
         rt.candidate_backpressure)
  |> List.fold_left (fun earliest at -> Some (Option.fold earliest ~none:at ~some:(Float.min at))) None
;;
