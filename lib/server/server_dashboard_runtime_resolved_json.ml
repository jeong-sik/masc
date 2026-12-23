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

module View = Runtime_resolved_view

let string_opt_json = Json_util.string_opt_to_json
let int_opt_json = Json_util.int_opt_to_json

(* What a projection is for. A read carries everything a person reads; the
   standing comparison that decides a broadcast leaves out what changes
   without the standing changing: admission counters, the time of the last
   answer and the time the account last said what blocks it (RFC quotas
   D4). *)
type purpose =
  | Read
  | Standing_comparison

(* Timed limits in the view have already passed the active-wait test.
   Keep their original provider deadline even if a later floor wins. *)
let runtime_rate_limit = function
  | Some (Runtime_candidate_backpressure.Unknown_scope_rate_limit { noted_at; retry_after }) ->
    true, Option.map (( +. ) noted_at) retry_after
  | None -> false, None
;;

let runtime_failed_attempt_json : Runtime_candidate_backpressure.failed_attempt option -> Yojson.Safe.t =
  function
  | Some (Runtime_candidate_backpressure.Failed_attempt { noted_at; failure; recorded_by }) ->
    `Assoc
      [ "noted_at", `Float noted_at
      ; "failure", `String (Runtime_candidate_backpressure.attempt_failure_to_wire_name failure)
      ; "recorded_by", `String (Runtime_candidate_backpressure.recorder_keeper_name recorded_by)
      ]
  | None -> `Null
;;

let review_model_json (rm : View.review_model) : Yojson.Safe.t =
  `Assoc
    [ "model_identity", `String rm.model_identity
    ; "display_label", `String rm.display_label
    ; "effective_effort", string_opt_json rm.effective_effort
    ; "is_antigravity", `Bool rm.is_antigravity
    ; "status", `String (View.review_model_status_to_wire rm.status)
    ]
;;

let review_model_catalog_json (cat : View.review_model_catalog) : Yojson.Safe.t =
  `Assoc
    [ ( "families"
      , `List
          (List.map
             (fun (f : View.review_model_family) ->
                `Assoc
                  [ "model_identity", `String f.family_model_identity
                  ; "variant_model_ids", Json_util.json_string_list f.family_variant_model_ids
                  ])
             cat.families) )
    ; "unspecified_models", Json_util.json_string_list cat.unspecified_models
    ]
;;

let runtime_resolution_json ~purpose (view : View.runtime) : Yojson.Safe.t =
  let exact_slot_kind = Runtime_schema.exact_slot_kind_key view.exact_slot_kind in
  (* Life state: the quota window says whether the
     provider side of this runtime is currently refusing work (2026-09-12
     operator ask: the runtime list shows what exists, not what is alive).
     The row carries the window's own entry: who set it (a 402, the
     provider's hard quota, or a usage read) and when it ends. A stated reset
     is the provider's deadline; without one the scope rests until the
     fallback cap after it was noted, and the next success on the scope
     clears it sooner. A numeric "remaining" is not honest: providers do not
     expose it. *)
  let quota_rest =
    match view.quota_rest with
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
  let rate_limited, rate_limit_resets_at = runtime_rate_limit view.rate_limit in
  let evidence_fields =
    match purpose with
    | Read ->
      [ ( "last_success"
        , Runtime_standing.answered_to_json view.last_answered )
      ; "account_fact_noted_at", Json_util.float_opt_to_json view.account_fact_noted_at
      ]
    | Standing_comparison -> []
  in
  let supports_image_input = view.supports_image_input in
  let supports_image_output = view.supports_image_output in
  let capabilities_json =
    `Assoc
      [ "supports_image_input", `Bool supports_image_input
      ; "supports_image_output", `Bool supports_image_output
      ; "vision_input", `Bool supports_image_input
      ; "image_output", `Bool supports_image_output
      ; ( "image_output_contract"
        , `String
            (Llm_provider.Capabilities.image_output_contract_to_string
               view.image_output_contract) )
      ]
  in
  `Assoc
    ([ "id", `String view.runtime_id
    ; "provider", `String view.provider
      (* The [providers.<id>] table this binding belongs to. The display name
         above is prose; an editor that opens the provider's table needs the
         key. *)
    ; "provider_id", `String view.provider_id
    ; "model", `String view.model
    ; "supports_image_input", `Bool supports_image_input
    ; "supports_image_output", `Bool supports_image_output
    ; "vision_input", `Bool supports_image_input
    ; "image_output", `Bool supports_image_output
    ; "capabilities", capabilities_json
    ; "declared_image_input", Json_util.bool_opt_to_json view.declared_image_input
    ; "declared_image_output", Json_util.bool_opt_to_json view.declared_image_output
    ; "api_max_concurrent", int_opt_json view.api_max_concurrent
    ; "exact_slot_kind", `String exact_slot_kind
    ; "exact_body_deadline_missing", `Bool view.exact_body_deadline_missing
    ; "effective_max_context", `Int view.effective_max_context
    ; ( "max_context_source"
      , `String
          (Runtime_instance.max_context_source_to_string
             view.max_context_source) )
    ; "max_output_tokens", int_opt_json view.max_output_tokens
      (* The effort this binding declares. Bindings of one model that differ
         only in effort share provider, model and context, so without it the
         picker draws them as identical rows. [null] is an unset effort, not
         an unknown one.

         This is declared intent. The native transport owns admission:
         Claude Code maps minimal/ultra to low/max in its CLI vocabulary,
         while Codex consults the client's model/effort advertisement.
         Actual client results remain the execution evidence. Surfacing
         admitted effort belongs to the detail view. *)
    ; "model_table_id", `String view.model_table_id
    ; ( "binding_table_key"
      , match view.binding_table_key with Some key -> `String key | None -> `Null )
    ; ( "declared_reasoning_effort"
      , match view.declared_reasoning_effort with
        | Some effort -> `String effort
        | None -> `Null )
    ; "is_local", `Bool view.is_local
    ; "is_default", `Bool view.is_default
    ; ( "credential_state"
      , `String (Runtime_credential_state.to_wire view.credential_state) )
    ; "credential_ready", `Bool view.credential_ready
    ; "review_model", review_model_json view.review_model
    ; "quota_rest", quota_rest
    ; "rate_limited", `Bool rate_limited
    ; ( "rate_limit_resets_at"
      , match rate_limit_resets_at with Some t -> `Float t | None -> `Null )
    ; "failed_attempt", runtime_failed_attempt_json view.failed_attempt
    ; "standing", Runtime_standing.to_json view.standing
    ]
    @ evidence_fields)
;;

let lane_json (lane : View.lane) : Yojson.Safe.t =
  `Assoc
    [ "id", `String lane.lane_id
    ; "runtime_ids", Json_util.json_string_list lane.runtime_ids
    ; "order", `String (Runtime_lane.order_to_string lane.order)
    ; ( "declared"
      , `Bool (match lane.origin with Runtime_dispatch_lanes.Declared -> true | From_assignment -> false) )
    ]
;;

let resolved_assignment_json : View.assignment_resolution -> Yojson.Safe.t = function
  | View.Assignment_lane id -> `Assoc [ "kind", `String "lane"; "id", `String id ]
  | View.Assignment_unavailable missing ->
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
  | View.Assignment_missing -> `Assoc [ "kind", `String "missing"; "id", `Null ]
;;

let assignment_json (assignment : View.assignment) : Yojson.Safe.t =
  `Assoc
    [ "keeper", `String assignment.keeper
    ; "assignment_source",
      `String (Runtime_dispatch_lanes.assignment_source_to_wire assignment.assignment_source)
    ; "resolved", resolved_assignment_json assignment.resolved
    ]
;;

(* The Exact lanes and the runtimes each walks (RFC quotas D12). A Librarian
   or Verifier call moves a runtime's standing like a Keeper call does, so a
   reader that knows only [lanes] would put an account only an Exact lane
   uses in no lane. A registry that cannot be read is said, never shown as no
   lanes. *)
let exact_lanes_json : View.exact_lanes -> Yojson.Safe.t = function
  | View.Exact_lanes_read lanes ->
    `Assoc
      [ "state", `String "read"
      ; ( "lanes"
        , `List
            (List.map
               (fun { View.exact_lane_id; exact_runtime_ids } ->
                  `Assoc
                    [ "id", `String exact_lane_id
                    ; "runtime_ids", Json_util.json_string_list exact_runtime_ids
                    ])
               lanes) )
      ]
  | View.Exact_lanes_unavailable reason -> `Assoc [ "state", `String "unavailable"; "reason", `String reason ]
;;

(* Provider-reported usage windows ([Runtime_provider_usage_window]), served
   only by the admin account read [GET /api/v1/runtime/accounts] (RFC
   operator-quota-under-accounts §4.2). Nothing here says whether a provider is
   available: codex-cli 0.156.0's schema tells clients not to infer recovery
   from percentages or reset times, so the numbers are shown as reported.

   The table lives in this process and is not persisted, so a scope that has
   not reported since [provider_usage_windows_since] is shown as exactly that,
   never as an empty or healthy window. Every configured quota scope gets a
   row, plus any scope that reported and is no longer configured
   ([Runtime_accounts_view] groups them; this module writes the JSON). *)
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
  let group : Yojson.Safe.t =
    match window.model_group with
    | None -> `Null
    | Some { index; count } -> `Assoc [ "index", `Int index; "count", `Int count ]
  in
  `Assoc
    [ "limit_id", string_opt_json window.limit_id
    ; "model_group", group
    ; "window", usage_window_kind_json window.kind
    ; "utilization", `Assoc (Usage.utilization_fields window.utilization)
    ; "resets_at", int_opt_json window.resets_at
    ; "observed_at", `Float observed_at
    ; "source", `String (Usage.source_to_string source)
    ; "role", `String (Usage.window_role_to_string window.role)
    ]
;;

let credential_source_json (source : Runtime_quota_window.source) : Yojson.Safe.t =
  match source with
  | Source_provider_row provider -> `Assoc [ "kind", `String "provider_row"; "provider", `String provider ]
  | Source_env name -> `Assoc [ "kind", `String "env"; "name", `String name ]
  | Source_file path -> `Assoc [ "kind", `String "file"; "path", `String path ]
  | Source_official_client_home { client; home } ->
    `Assoc [ "kind", `String "official_client_home"; "client", `String client; "home", `String home ]
;;

let provider_ref_json ({ id; display_name } : Runtime_accounts_view.provider_ref) : Yojson.Safe.t =
  `Assoc [ "id", `String id; "display_name", `String display_name ]
;;

let account_json (account : Runtime_accounts_view.account) : Yojson.Safe.t =
  let state, windows, report_fields =
    match account.usage with
    | Not_reported_since_start -> "not_reported_since_start", [], []
    | Reported_no_windows { source; observed_at } ->
        "reported_no_windows", [],
        [ "source", `String (Usage.source_to_string source); "observed_at", `Float observed_at ]
    | Reported (first, rest) -> "reported", List.map usage_window_json (first :: rest), []
  in
  `Assoc
    ([ "scope", `String account.label
    ; "scope_id", `String account.scope_id
    ; "credential_source", credential_source_json account.credential_source
    ; "runtime_ids", `List (List.map (fun id -> `String id) account.runtime_ids)
    ; "credential_state", `String (Runtime_credential_state.to_wire account.credential_state)
    ; "providers", `List (List.map provider_ref_json account.providers)
    ; "state", `String state
    ; "windows", `List windows
    ; ( "standing"
      , match account.standing with
        | Some standing -> Runtime_standing.to_json standing
        | None -> `Null )
    ; "account_fact_noted_at", Json_util.float_opt_to_json account.account_fact_noted_at
    ] @ report_fields)
;;

let admission_rows runtimes =
  List.filter_map
    (fun (rt : View.runtime) ->
       Option.map
         (fun admission ->
            `Assoc
              [ "runtime_id", `String rt.runtime_id
              ; "admission", Server_dashboard_http_runtime_info.admission_json admission
              ])
         rt.admission)
    runtimes
;;

let projection_json ~purpose ~generated_at_iso ~additional (view : _ View.projection) : Yojson.Safe.t =
  let render = runtime_resolution_json ~purpose in
  `Assoc
    ([ "generated_at_iso", `String generated_at_iso
     ; "source", `String "/api/v1/runtime/resolved"
     ; "config_path", string_opt_json view.config_path
     ; "default_route", string_opt_json view.default_route
     ; "spare_lane", string_opt_json view.spare_lane
     ; "default_runtime", Option.fold ~none:`Null ~some:render view.default_runtime
     ; "runtimes", `List (List.map render view.runtimes)
     ; ( "media"
       , `Assoc
           [ "vision_reader", string_opt_json view.media.vision_reader
           ; "image_generator", string_opt_json view.media.image_generator
           ] )
     ; "lanes", `List (List.map lane_json view.lanes)
     ; "assignments", `List (List.map assignment_json view.assignments)
     ; "review_model_catalog", review_model_catalog_json view.review_model_catalog
     ] @ additional)
;;

(* The admin account read (RFC operator-quota-under-accounts §4.2), written
   from [Runtime_accounts_view.load]. *)
let build_accounts ~generated_at_iso : Yojson.Safe.t =
  let view = Runtime_accounts_view.load ~now:(Time_compat.now ()) in
  `Assoc
    [ "generated_at_iso", `String generated_at_iso
    ; "source", `String "/api/v1/runtime/accounts"
    ; "provider_usage_windows_since", `Float view.since
    ; "provider_usage_windows", `List (List.map account_json view.accounts)
    ]
;;

let of_view ~generated_at_iso (view : View.t) =
  projection_json ~purpose:Read ~generated_at_iso
    ~additional:
      [ "exact_lanes", exact_lanes_json view.exact_lanes
      ; "provider_admission", `List (admission_rows view.runtimes)
      ]
    view

let build_at ~now ~generated_at_iso ~config =
  of_view ~generated_at_iso (View.load ~now ~config)

let build ~generated_at_iso ~config =
  build_at ~now:(Time_compat.now ()) ~generated_at_iso ~config

(* Sampled admission counters and a newer answer do not constitute a
   standing change. *)
let standing ~now ~config =
  projection_json ~purpose:Standing_comparison ~generated_at_iso:"" ~additional:[]
    (View.load_for_comparison ~now ~config)

let next_standing_change_at ~now =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let visit earliest (rt : Runtime_instance.t) =
    match Runtime_standing.next_change ~now ~rest_sec:Keeper_turn_driver.rate_limit_rest_sec
            ~scope:(Runtime_instance.quota_scope_of_runtime rt) rt.candidate_backpressure with
    | None -> earliest
    | Some at -> Some (Option.fold earliest ~none:at ~some:(Float.min at))
  in
  let earliest = List.fold_left visit None snapshot.rs_runtimes in
  match snapshot.rs_default_runtime with
  | Some entry when not (List.exists (fun (rt : Runtime_instance.t) -> String.equal rt.id entry.id)
                          snapshot.rs_runtimes) -> visit earliest entry
  | Some _ | None -> earliest
;;
