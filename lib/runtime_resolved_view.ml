type transport =
  | Http
  | Cli
[@@deriving enumerate]

type exact_slot_kind = Runtime_schema.exact_slot_kind =
  | Exact_http
  | Exact_cli
[@@deriving enumerate]

type review_model_status =
  | Review_eligible
  | Review_model_unspecified
  | Review_model_unsupported
  | Review_effort_invalid
[@@deriving enumerate]

type review_model =
  { model_identity : string
  ; display_label : string
  ; effective_effort : string option
  ; is_antigravity : bool
  ; status : review_model_status
  }

type review_model_family =
  { family_model_identity : string
  ; family_variant_model_ids : string list
  }

type review_model_catalog =
  { families : review_model_family list
  ; unspecified_models : string list
  }

type runtime =
  { runtime_id : string
  ; provider : string
  ; provider_id : string
  ; model : string
  ; model_table_id : string
  ; binding_table_key : string option
  ; declared_reasoning_effort : string option
  ; transport : transport
  ; exact_slot_kind : exact_slot_kind
  ; is_local : bool
  ; credential_state : Runtime_credential_state.t
  ; credential_ready : bool
  ; review_model : review_model
  ; supports_image_input : bool
  ; supports_image_output : bool
  ; exact_body_deadline_missing : bool
  ; standing : Runtime_standing.standing
  ; last_answered : Runtime_candidate_backpressure.answered option
  ; admission : Runtime_admission.t option
  ; effective_max_context : int
  ; max_context_source : Runtime_instance.max_context_source
  ; max_output_tokens : int option
  ; is_default : bool
  ; quota_rest : Runtime_quota_window.spent option
  ; account_fact_noted_at : float option
  ; failed_attempt : Runtime_candidate_backpressure.failed_attempt option
  }

type lane_order = Runtime_lane.order =
  | Fixed
  | Spread_by_keeper
[@@deriving enumerate]

type lane =
  { lane_id : string
  ; runtime_ids : string list
  ; order : lane_order
  ; origin : Runtime_dispatch_lanes.origin
  }

type exact_lane =
  { exact_lane_id : string
  ; exact_runtime_ids : string list
  }

type exact_lanes =
  | Exact_lanes_read of exact_lane list
  | Exact_lanes_unavailable of string

type assignment_resolution =
  | Assignment_lane of string
  | Assignment_unavailable of Runtime.missing_catalog_model
  | Assignment_missing

type assignment =
  { keeper : string
  ; assignment_source : Runtime_dispatch_lanes.assignment_source
  ; resolved : assignment_resolution
  }

type 'registry projection =
  { config_path : string option
  ; default_route : string option
  ; spare_lane : string option
  ; default_runtime : runtime option
  ; runtimes : runtime list
  ; lanes : lane list
  ; media : Runtime_schema.media_overrides
  ; exact_lanes : 'registry
  ; assignments : assignment list
  ; review_model_catalog : review_model_catalog
  }

type t = exact_lanes projection

module Catalog = Llm_provider.Model_catalog
module Effort = Llm_provider.Reasoning_effort

let unspecified_model_names =
  [ Runtime_acp_client.model_selection_to_string Runtime_acp_client.keep_cli_default; "auto" ]
;;

let is_unspecified_model (raw : string) : bool =
  let lower = String.lowercase_ascii (String.trim raw) in
  lower = "" || List.exists (String.equal lower) unspecified_model_names
;;

let catalog_entry_opt ~catalog (id : string) : Catalog.model_entry option =
  match catalog with
  | None -> None
  | Some cat ->
    (match Llm_provider.Model_identifiers.Model_id.of_string id with
     | Error _ -> None
     | Ok model_id -> Catalog.lookup cat model_id)
;;

let catalog_entry_for_provider ~catalog ~provider_id (id : string) : Catalog.model_entry option =
  match catalog with
  | None -> None
  | Some cat ->
    (match Llm_provider.Model_identifiers.Model_id.of_string id with
     | Error _ -> None
     | Ok model_id ->
       (match
          Catalog.lookup_for_provider_reference
            cat
            ~provider:(Catalog.Declared_provider provider_id)
            ~model_id
        with
        | Some _ as hit -> hit
        | None -> Catalog.lookup cat model_id))
;;

let split_catalog_effort_suffix ~catalog (raw_lower : string)
    : (string * Effort.t option * Catalog.model_entry) option =
  match catalog_entry_opt ~catalog raw_lower with
  | Some entry -> Some (raw_lower, None, entry)
  | None ->
    let rlen = String.length raw_lower in
    List.find_map
      (fun effort ->
         let suffix = "-" ^ Effort.to_string effort in
         let slen = String.length suffix in
         if rlen > slen && String.ends_with ~suffix raw_lower
         then (
           let base = String.sub raw_lower 0 (rlen - slen) in
           Option.map (fun entry -> base, Some effort, entry) (catalog_entry_opt ~catalog base))
         else None)
      Effort.all
;;

let antigravity_catalog_rows ~catalog : (string * Catalog.model_entry) list =
  let client_models =
    match Runtime_model_services.find (Runtime_service.Acp Runtime_acp_client.Antigravity) with
    | None -> []
    | Some service -> service.Runtime_model_services.models
  in
  let add acc (cm : Runtime_model_services.client_model) =
    let raw_lower = String.lowercase_ascii (String.trim cm.Runtime_model_services.id) in
    match split_catalog_effort_suffix ~catalog raw_lower with
    | None -> acc
    | Some (base, _suffix, entry) ->
      if List.exists (fun (seen, _) -> String.equal seen base) acc
      then acc
      else (base, entry) :: acc
  in
  List.rev (List.fold_left add [] client_models)
;;

let review_model_catalog_of_rows (rows : (string * Catalog.model_entry) list)
    : review_model_catalog =
  let families =
    List.map
      (fun (base, (_ : Catalog.model_entry)) ->
         let variants =
           List.map (fun effort -> base ^ "-" ^ Effort.to_string effort) Effort.all
         in
         { family_model_identity = base; family_variant_model_ids = variants })
      rows
  in
  { families; unspecified_models = unspecified_model_names }
;;

let format_display_label ~base ~effort : string =
  match effort with
  | Some eff -> base ^ " " ^ Effort.to_string eff
  | None -> base
;;

let effort_accepted_by_entry (entry : Catalog.model_entry) (effort : Effort.t option) : bool =
  match effort, entry.Catalog.accepted_reasoning_efforts with
  | None, _ -> true
  | Some eff, Some allowed ->
    let wire = Effort.to_string eff in
    List.exists (fun a -> String.equal (String.lowercase_ascii a) wire) allowed
  | Some _, None -> true
;;

let review_model_of_runtime
      ~catalog
      ~antigravity_rows
      (rt : Runtime_instance.t)
    : review_model =
  let is_antigravity, provider_effort =
    match rt.provider.acp with
    | Some { Runtime_schema.driver = Runtime_acp_client.Antigravity; effort; _ } ->
      true, effort
    | Some
        { Runtime_schema.driver =
            Runtime_acp_client.Kimi_code
            | Runtime_acp_client.Mistral_vibe
            | Runtime_acp_client.Muse_code
            | Runtime_acp_client.Grok_build
        ; effort
        ; _
        } -> false, effort
    | None -> false, None
  in
  let declared_effort =
    Runtime_acp_client.resolve_effective_effort
      ?model_effort:rt.model.reasoning_effort
      ?provider_effort
      ()
  in
  let trimmed = String.trim rt.model.api_name in
  let lower = String.lowercase_ascii trimmed in
  if is_unspecified_model rt.model.api_name
  then
    { model_identity = lower
    ; display_label = format_display_label ~base:trimmed ~effort:declared_effort
    ; effective_effort = Option.map Effort.to_string declared_effort
    ; is_antigravity
    ; status = Review_model_unspecified
    }
  else if is_antigravity
  then (
    match split_catalog_effort_suffix ~catalog lower with
    | Some (base, suffix_effort, _entry) ->
      let effective =
        match suffix_effort with
        | Some _ as eff -> eff
        | None -> declared_effort
      in
      (match List.assoc_opt base antigravity_rows with
       | None ->
         { model_identity = base
         ; display_label = format_display_label ~base ~effort:effective
         ; effective_effort = Option.map Effort.to_string effective
         ; is_antigravity = true
         ; status = Review_model_unsupported
         }
       | Some entry ->
         let conflict =
           match suffix_effort, declared_effort with
           | Some a, Some b -> not (Effort.equal a b)
           | Some _, None | None, Some _ | None, None -> false
         in
         let status =
           if conflict || not (effort_accepted_by_entry entry effective)
           then Review_effort_invalid
           else Review_eligible
         in
         { model_identity = base
         ; display_label = format_display_label ~base ~effort:effective
         ; effective_effort = Option.map Effort.to_string effective
         ; is_antigravity = true
         ; status
         })
    | None ->
      { model_identity = lower
      ; display_label = format_display_label ~base:trimmed ~effort:declared_effort
      ; effective_effort = Option.map Effort.to_string declared_effort
      ; is_antigravity = true
      ; status = Review_model_unsupported
      })
  else (
    let provider_id = Runtime_schema.catalog_provider_id rt.provider in
    let model_identity, base_label, effective =
      match split_catalog_effort_suffix ~catalog lower with
      | Some (base, suffix_effort, _entry) ->
        let effective =
          match suffix_effort with
          | Some _ as eff -> eff
          | None -> declared_effort
        in
        base, base, effective
      | None ->
        (match catalog_entry_for_provider ~catalog ~provider_id lower with
         | Some _ -> lower, lower, declared_effort
         | None -> lower, trimmed, declared_effort)
    in
    { model_identity
    ; display_label = format_display_label ~base:base_label ~effort:effective
    ; effective_effort = Option.map Effort.to_string effective
    ; is_antigravity = false
    ; status = Review_eligible
    })
;;

let read_runtime ~read_standing ~finds_program ~admission_of ~catalog ~antigravity_rows (rt : Runtime_instance.t) : runtime =
  let effective_max_context, max_context_source =
    match Runtime_instance.resolve_max_context_of_runtime rt with
    | Some resolution -> resolution
    | None ->
        invalid_arg
          (Printf.sprintf
             "runtime resolved projection invariant violated: runtime %S has no max-context resolution"
             rt.id)
  in
  let media_caps = Runtime_instance.effective_media_capabilities rt in
  let credential_state = Runtime_credential_state.of_runtime rt in
  let evidence : Runtime_standing.runtime_reading =
    read_standing
      ~credential:(Runtime_credential_state.for_standing ~finds_program credential_state [ rt ])
      ~scope:(Runtime_instance.quota_scope_of_runtime rt) rt.candidate_backpressure
  in
  { runtime_id = rt.id
  ; provider = rt.provider.display_name
  ; provider_id = rt.provider.id
  ; model = rt.model.api_name
  ; model_table_id = rt.model.table_id
  ; binding_table_key = rt.binding.table_key
  ; declared_reasoning_effort =
      Option.map Llm_provider.Reasoning_effort.to_string rt.model.reasoning_effort
  ; transport =
      (match rt.provider.transport with
       | Runtime_schema.Http _ -> Http
       | Runtime_schema.Cli _ -> Cli)
  ; exact_slot_kind = Runtime_schema.exact_slot_kind_of_api_format rt.provider.api_format
  ; is_local = Runtime_instance.is_local_runtime rt
  ; credential_state
  ; credential_ready = Runtime_credential_state.is_operator_ready credential_state
  ; review_model = review_model_of_runtime ~catalog ~antigravity_rows rt
  ; supports_image_input =
      Llm_provider.Capabilities.supports_image_input_of_media media_caps
  ; supports_image_output =
      Llm_provider.Capabilities.supports_image_output_of_media media_caps
  ; exact_body_deadline_missing = Runtime.exact_slot_lacks_body_deadline rt
  ; standing = evidence.standing
  ; last_answered = evidence.last_answered
  ; admission = admission_of rt
  ; effective_max_context
  ; max_context_source
  ; max_output_tokens = Runtime_instance.max_output_tokens_of_runtime rt
  ; is_default = rt.binding.is_default
  ; quota_rest = evidence.quota_rest
  ; account_fact_noted_at = evidence.account_fact_noted_at
  ; failed_attempt = evidence.failed_attempt
  }
;;

let runtime_reader ~now ~admission_of ~catalog ~antigravity_rows =
  let read_standing = Runtime_standing.reader ~now ~rest_sec:Keeper_turn_driver.rate_limit_rest_sec in
  let finds_program = Runtime_credential_state.look_for_programs () in
  read_runtime ~read_standing ~finds_program ~admission_of ~catalog ~antigravity_rows
;;

let runtime_of ~now rt =
  let catalog = Llm_provider.Catalog_snapshot.models (Llm_provider.Catalog_snapshot.current ()) in
  let antigravity_rows = antigravity_catalog_rows ~catalog in
  runtime_reader ~now ~admission_of:Runtime_admission.of_runtime ~catalog ~antigravity_rows rt
;;

let lane_of ((lane : Runtime_lane.t), origin) : lane =
  { lane_id = Runtime_lane.id lane
  ; runtime_ids = Runtime_lane.ordered_candidates lane
  ; order = Runtime_lane.order lane
  ; origin
  }
;;

let assignment_of (snapshot : Runtime.dashboard_runtime_resolved_snapshot) keeper
    : assignment =
  let assignment_source, runtime_id =
    Runtime_dispatch_lanes.assignment_target snapshot keeper
  in
  let resolved =
    match runtime_id with
    | Some id ->
        (match snapshot.rs_resolve_assignment id with
         | `Lane lane -> Assignment_lane (Runtime_lane.id lane)
         | `Unavailable missing -> Assignment_unavailable missing
         | `Missing -> Assignment_missing)
    | None -> Assignment_missing
  in
  { keeper; assignment_source; resolved }
;;

let read_exact_lanes () =
  match Resolved_exact_lanes.runtime_ids () with
  | Ok rows ->
    Exact_lanes_read
      (List.map
         (fun (exact_lane_id, exact_runtime_ids) -> { exact_lane_id; exact_runtime_ids })
         rows)
  | Error reason -> Exact_lanes_unavailable reason
;;

let project ~now ~(config : Workspace.config) ~admission_of ~registry =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let keeper_names =
    Runtime_dispatch_lanes.operator_keeper_names ~assignments:snapshot.rs_assignments ~config
  in
  let catalog = Llm_provider.Catalog_snapshot.models (Llm_provider.Catalog_snapshot.current ()) in
  let antigravity_rows = antigravity_catalog_rows ~catalog in
  let read = runtime_reader ~now ~admission_of ~catalog ~antigravity_rows in
  let runtimes = List.map read snapshot.rs_runtimes in
  (* The configured route may be a lane. Match its materialized entry
     runtime inside this same catalog snapshot. *)
  let default_runtime =
    Option.map (fun (entry : Runtime_instance.t) ->
      match List.find_opt (fun row -> String.equal row.runtime_id entry.id) runtimes with
      | Some row -> row
      | None -> read entry)
      snapshot.rs_default_runtime
  in
  { config_path = snapshot.rs_config_path
  ; default_route = snapshot.rs_default_route
  ; spare_lane = Option.map Runtime_lane.id snapshot.rs_spare_lane
  ; default_runtime
  ; runtimes
  ; lanes =
      List.map lane_of (Runtime_dispatch_lanes.dispatchable_lanes ~keeper_names snapshot)
  ; media = snapshot.rs_media
  ; exact_lanes = registry ()
  ; assignments = List.map (assignment_of snapshot) keeper_names
  ; review_model_catalog = review_model_catalog_of_rows antigravity_rows
  }
;;

let load ~now ~config =
  project ~now ~config ~admission_of:Runtime_admission.of_runtime ~registry:read_exact_lanes

let load_standings ~now ~config =
  let without_evidence row = { row with last_answered = None; account_fact_noted_at = None } in
  let view = project ~now ~config ~admission_of:(fun _ -> None) ~registry:ignore in
  { view with
    runtimes = List.map without_evidence view.runtimes
  ; default_runtime = Option.map without_evidence view.default_runtime
  }
;;

let next_standing_change_at ~now =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let visit earliest (rt : Runtime_instance.t) =
    match
      Runtime_standing.next_change ~now ~rest_sec:Keeper_turn_driver.rate_limit_rest_sec
        ~scope:(Runtime_instance.quota_scope_of_runtime rt) rt.candidate_backpressure
    with
    | None -> earliest
    | Some at -> Some (Option.fold earliest ~none:at ~some:(Float.min at))
  in
  let earliest = List.fold_left visit None snapshot.rs_runtimes in
  match snapshot.rs_default_runtime with
  | Some entry
    when not
           (List.exists
              (fun (rt : Runtime_instance.t) -> String.equal rt.id entry.id)
              snapshot.rs_runtimes) -> visit earliest entry
  | Some _ | None -> earliest
;;
