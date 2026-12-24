(** Runtime = Provider + Model + Spec(binding).

    runtime→Runtime 전환. runtime 의 routes/runtime_id/tier/profile
    간접 레이어를 제거하고, binding(provider × model) 하나를 곧 하나의 Runtime
    으로 본다. 소비자는 Runtime 목록 + default Runtime 을 직접 소비한다.

    선언 스키마는 {!Runtime_schema}, materialized 값은 {!Runtime_instance}
    소유. parse 는 {!Runtime_toml}, provider 실행 해석은 {!Runtime_adapter}
    가 담당한다. *)

open Runtime_schema
open Runtime_config_error
open Runtime_instance
open Runtime_config_validation
open Runtime_config_text
open Result.Syntax

module Lane_edit = Runtime_lane_edit

(* runtime.toml tables this module reads or edits, spelled once (#39539). *)
let runtime_table = Runtime_toml_namespace.(key Runtime)
let fusion_table = Runtime_toml_namespace.(key Fusion)
let providers_table = Runtime_toml_namespace.(key Providers)
let assignments_table = Runtime_toml_namespace.(path Runtime) "assignments"
let lanes_table = Runtime_toml_namespace.(path Runtime) "lanes"

include Runtime_config_projection

(* Set by a config commit that keeps the registry, cleared by one that
   replaces it or leaves none published, and by a boot publication. *)
let exact_output_registry_stale_ref : exact_output_registry_stale option Atomic.t =
  Atomic.make None

let exact_output_registry_stale () = Atomic.get exact_output_registry_stale_ref

(* The lanes and their ids are [Standalone_lane]'s. The Verifier lane
   is the single selector for completion-authority judgement
   calls: admitted slots in frozen declaration order, fail over in that
   order. *)
type exact_lane = Standalone_lane.t =
  | Librarian
  | Hitl_auto_judge
  | Board_attention
  | Verifier
  | Candle_appraiser
  | Librarian_memory
  | Workspace_memory_curator

(* One [runtime.exact_output_lanes.<lane>].<key> reference, named the way
   every reference-list builder in this file names one. *)
let exact_lane_reference ~owner ~key id =
  { site = Printf.sprintf "[%s].%s" (Runtime_schema.exact_lane_table_name owner) key
  ; shape = List_entry
  ; id
  ; domain = Runtime_only
  }
;;

(* An exact-output lane writes every slot in one [slots] list, and each
   slot's kind comes from the runtime its id names
   ({!Runtime_schema.exact_slot_kind_of_api_format}): an Agent Core runtime is
   an HTTP slot, an official client a CLI slot. The registry's targets are the
   runtime bindings, so an id that names no runtime would be admitted nowhere:
   it is refused here by name instead of vanishing as a dropped slot (RFC
   exact-lane-walks-one-slot-list Q4).

   A slot whose binding or provider the operator turned off is left out and
   shown as dropped, whatever its kind (Q5): turning one provider off must
   not refuse the whole file. *)
let exact_lane_slot_references
    ~dropped_bindings
    (decls : Runtime_schema.exact_output_lane_decl list)
  =
  List.concat_map
    (fun (lane : Runtime_schema.exact_output_lane_decl) ->
       lane.slot_ids
       |> List.filter (fun id -> not (walked_past ~dropped_bindings id))
       |> List.map
            (exact_lane_reference ~owner:lane.owner ~key:Runtime_schema.exact_lane_slots_key))
    decls
;;

let exact_slot_kind_of_runtime (r : t) =
  Runtime_schema.exact_slot_kind_of_api_format r.provider.Runtime_schema.api_format
;;

(* The account of a CLI slot must declare [max-concurrent]: every call starts
   a client process here and no provider stops an overflow, so the lane counts
   its seats (RFC exact-request-waits-only-for-a-seat §3.2). An HTTP slot
   without one is always free, as before. An id that names no runtime is
   [Reference_unresolved] above, never this. *)
let exact_lane_cli_slot_seat_gaps
      ~(runtimes : t list)
      (decls : Runtime_schema.exact_output_lane_decl list)
  : exact_lane_cli_slot_seats_undeclared list
  =
  List.concat_map
    (fun (lane : Runtime_schema.exact_output_lane_decl) ->
       List.filter_map
         (fun slot_id ->
            match List.find_opt (fun (r : t) -> String.equal r.id slot_id) runtimes with
            | None -> None
            | Some r ->
              (match exact_slot_kind_of_runtime r, r.binding.Runtime_schema.max_concurrent with
               | Runtime_schema.Exact_cli, None ->
                 Some
                   ({ owner = lane.owner; slot_id; provider_id = r.provider.Runtime_schema.id }
                    : exact_lane_cli_slot_seats_undeclared)
               | Runtime_schema.Exact_cli, Some (_ : int)
               | Runtime_schema.Exact_http, (Some _ | None) -> None))
         lane.slot_ids)
    decls
;;

let validate_exact_lane_cli_slot_seats ~runtimes decls : (unit, load_failure) result =
  match exact_lane_cli_slot_seat_gaps ~runtimes decls with
  | [] -> Ok ()
  | gap :: _ -> Error (Exact_lane_cli_slot_seats_undeclared gap)
;;

(* Whether [r], named as an HTTP slot of an exact-output lane, is a rule-3
   gap. This one predicate decides both the save refusal below and the
   runtime listing editors read, so a picker can refuse the candidate before
   anything is sent instead of learning it from the write's 400. *)
let exact_slot_lacks_body_deadline (r : t) =
  match r.execution, r.provider.Runtime_schema.exact_body_timeout_s with
  | Runtime_execution.Agent_core _, None -> true
  | Runtime_execution.Agent_core _, Some (_ : float) -> false
  | ( Runtime_execution.Codex_app_server _
    | Runtime_execution.Claude_code _
    | Runtime_execution.Acp _ ), (Some _ | None) -> false
;;

(* An HTTP slot of an exact-output lane is
   built from its binding, and its whole-request deadline is the provider's
   [exact-body-timeout-s]. Without it plan admission refuses every request on
   that slot ([Missing_deadline]) and the lane falls to its next slot with one
   WARN line per request, while this file loaded as valid: 1,002 such
   refusals in one restart log on 2026-09-24 (#38779). The provider's
   [connect-timeout-s] does not stand in for it, because that deadline ends
   at the response headers.

   Only a slot that names a configured HTTP runtime carries the rule. A slot
   naming no runtime is refused by [exact_lane_slot_references].
   An official-client runtime is a CLI slot, not an HTTP target, so it never
   carries the rule.

   Every offending slot is returned, not the first: an operator fixing one
   provider per save or per restart is the round trip this report exists to
   remove. A save refuses the gaps it adds, all of them
   ([validate_exact_slot_body_deadline_change]); a boot keeps every gap as
   degraded state ([set_loaded]) and the exact-output registry leaves those
   slots out. *)
let exact_slot_body_deadline_gaps_of
    (runtimes : t list)
    (decls : Runtime_schema.exact_output_lane_decl list)
  : exact_slot_body_deadline_gap list
  =
  let gap_of (lane : Runtime_schema.exact_output_lane_decl) slot_id =
    match List.find_opt (fun (r : t) -> String.equal r.id slot_id) runtimes with
    | Some r when exact_slot_lacks_body_deadline r ->
      Some
        ({ owner = lane.owner; slot_id; provider_id = r.provider.Runtime_schema.id }
         : exact_slot_body_deadline_gap)
    | Some _ | None -> None
  in
  List.concat_map
    (fun (lane : Runtime_schema.exact_output_lane_decl) ->
       if lane.enabled then List.filter_map (gap_of lane) lane.slot_ids else [])
    decls
;;

let same_exact_slot_body_deadline_gap
    (left : exact_slot_body_deadline_gap)
    (right : exact_slot_body_deadline_gap)
  =
  Runtime_schema.equal_exact_lane_owner left.owner right.owner
  && String.equal left.slot_id right.slot_id
  && String.equal left.provider_id right.provider_id
;;

(* A lane left empty: it is on, declares slots, and every one of them is a
   gap or is in [turned_off_ids]. One that lists steps no account answers has no
   slot and is empty as well. A CLI slot is never a gap, so a lane holding one
   that is not turned off keeps it to walk. The registry would have
   nothing to admit for the lane, so boot publishes without requiring it and
   the startup report names it, while every other lane keeps working.
   Turning a provider off must not stop the file from loading (RFC
   exact-lane-walks-one-slot-list Q5), so a required lane it empties is
   excused the way a lane the gaps empty is. *)
let exact_lanes_left_empty
    ~(turned_off_ids : string list)
    (decls : Runtime_schema.exact_output_lane_decl list)
    (gaps : exact_slot_body_deadline_gap list)
  =
  let left_out (lane : Runtime_schema.exact_output_lane_decl) slot_id =
    List.mem slot_id turned_off_ids
    || List.exists
         (fun (gap : exact_slot_body_deadline_gap) ->
            Runtime_schema.equal_exact_lane_owner gap.owner lane.owner
            && String.equal gap.slot_id slot_id)
         gaps
  in
  let names_a_model lane =
    match Runtime_schema.models_of_job lane with
    | Steps _ | Runtime_ids _ -> true
    | No_model -> false
  in
  List.filter
    (fun (lane : Runtime_schema.exact_output_lane_decl) ->
       lane.enabled
       && names_a_model lane
       && List.for_all (left_out lane) lane.slot_ids)
    decls
  |> List.map (fun (lane : Runtime_schema.exact_output_lane_decl) ->
    Runtime_schema.exact_lane_key lane.owner)
;;

(* What rule 3 leaves out of [runtimes] and [decls]: the gaps, and the lanes
   they empty, alone or with the slots [turned_off_ids] names. [set_loaded] records it for the startup report and
   [exact_output_resolver_catalog] builds the registry's targets and excused
   lanes from it, so what health reports and what the registry leaves out
   are one answer. *)
let exact_slot_degradation_of ~turned_off_ids runtimes decls =
  let gaps = exact_slot_body_deadline_gaps_of runtimes decls in
  { gaps; emptied_lane_ids = exact_lanes_left_empty ~turned_off_ids decls gaps }
;;

(* Every runtime binding's provider/model pair must be known to the AGENT_CORE
   capability catalog. Use the materialized [Provider_config.t] so
   provider-qualified catalog rows are considered before bare model rows; this
   keeps overlapping ids such as native Kimi vs Ollama Cloud Kimi from requiring
   bare-id manifest workarounds. *)
let missing_runtime_model_capabilities ~(config_path : string) (runtimes : t list)
  : missing_catalog_report option
  =
  let missing_models =
    List.filter_map
      (fun (r : t) ->
         match r.execution, capabilities_for_runtime r with
         | ( Runtime_execution.Codex_app_server _
           | Runtime_execution.Claude_code _
           | Runtime_execution.Acp _ ), _ -> None
         | Runtime_execution.Agent_core _, Some _ -> None
         | Runtime_execution.Agent_core sealed, None ->
           let provider_config = Runtime_account_access.api_declaration sealed in
           let provider_label =
             Llm_provider.Provider_config.capability_provider_label provider_config
           in
           let model_id = provider_config.model_id in
           Some
             { runtime_id = r.id
             ; provider_id = r.provider.id
             ; provider_label
             ; model_id
             })
      runtimes
  in
  match missing_models with
  | [] -> None
  | first :: rest -> Some { config_path; missing_models = first :: rest }
;;

let runtime_missing_from_report (report : missing_catalog_report) runtime_id =
  List.exists
    (fun (missing : missing_catalog_model) -> String.equal missing.runtime_id runtime_id)
    report.missing_models
;;

let runtime_default_route_name = "[" ^ runtime_table ^ "].default"

let unavailable_assignment_label (entry : unavailable_runtime_assignment) =
  Printf.sprintf "[%s].%s=%S" assignments_table entry.keeper_name entry.runtime_id
;;

let dropped_route_label (entry : dropped_runtime_route) =
  Printf.sprintf "%s=%S" entry.route_name entry.runtime_id
;;

let dropped_lane_label (prefix : string) (entry : dropped_runtime_lane) =
  Printf.sprintf
    "%s.%s=[%s]"
    prefix
    entry.lane_id
    (String.concat ", " (List.map (Printf.sprintf "%S") entry.runtime_ids))
;;

let missing_reference_error
    ~(config_path : string)
    ~(configured_default_runtime_id : string)
    ~(default_drop : dropped_runtime_route option)
    ~(unavailable_assignments : unavailable_runtime_assignment list)
    ~(dropped_routes : dropped_runtime_route list)
    ~(dropped_media_overrides : (string * string) list)
    ~(dropped_lane_candidates : dropped_runtime_lane list)
    ~(dropped_lanes : dropped_runtime_lane list)
  =
  let references =
    List.concat
      [ List.map unavailable_assignment_label unavailable_assignments
      ; List.map dropped_route_label dropped_routes
      ; List.map
          (fun (key, runtime_id) ->
             Printf.sprintf "[runtime.media].%s=%S" key runtime_id)
          dropped_media_overrides
      ; List.map
          (dropped_lane_label ("[" ^ lanes_table ^ "].candidates"))
          dropped_lane_candidates
      ; List.map (dropped_lane_label ("[" ^ lanes_table ^ "].dropped")) dropped_lanes
      ]
  in
  let default_fallback_explanation =
    match default_drop with
    | Some _ ->
      Printf.sprintf
        "Configured %s=%S is absent from the AGENT_CORE capability catalog; degraded \
         boot will not select a different default runtime."
        runtime_default_route_name
        configured_default_runtime_id
    | None ->
      Printf.sprintf
        "Configured %s=%S remains catalog-known, but degraded boot would erase \
         the missing references above into that default fallback."
        runtime_default_route_name
        configured_default_runtime_id
  in
  Printf.sprintf
    "%s: cannot use degraded runtime boot because catalog-missing runtime ids \
     are referenced by routing config: %s. %s A model AGENT_CORE ships no row \
     for is declared by the deployment that runs it: give its [models.<id>] a \
     [models.<id>.capabilities] table, which is how a deployment vouches for a \
     model of its own. A connection the install wizard wrote before this became \
     the contract has no such table, and re-running the wizard writes one. \
     Otherwise remove those routing references; MASC will not erase explicit \
     runtime intent into [runtime].default fallback."
    config_path
    (String.concat "; " references)
    default_fallback_explanation
;;

(** Resolved runtime.toml values carried from validation to publication. *)
type materialized_config =
  { runtimes : t list
  ; default_runtime : t
  ; default_route : string
  ; spare_lane_id : string option
        (* [\[runtime\].spare], checked to name a declared lane. *)
  ; keeper_assignments : (string * string) list
  ; media : Runtime_schema.media_overrides
  ; lanes : Runtime_lane.t list
  ; lsp_servers : (string * (string * string list)) list
  ; typesafeai : Runtime_schema.typesafeai
  ; browser : Browser_configuration.t
  ; machines : Machine_configuration.t
  ; media_readers : Runtime_schema.media_reader_decl list
  ; admission_allowances : Llm_provider.Provider_admission.published_allowances
      (** One agreed allowance per provider account, published to provider
          admission by [set_loaded]. *)
  ; official_client_seats : Runtime_official_client_seats.published
      (** One agreed number per official client account, published by
          [set_loaded]. *)
  ; source_config : Runtime_schema.config
  ; turned_off_ids : string list
      (** The bindings the file declares and turns off ([enabled = false] on
          the binding or its provider), the ones of the steps this server came
          up past, and the ones of [account_faults]. An exact-lane slot naming
          one is dropped, not refused (RFC exact-lane-walks-one-slot-list §3.2
          Q5). *)
  ; order_refusals : order_refusal list
      (** What the file says of models that this server cannot do. *)
  ; account_faults : Runtime_account_admission.at_fault list
      (** The accounts something is wrong with. The runtimes of one that is
          called are in [runtimes], so an order made of it alone still loads and
          every screen says what is wrong with it; no job calls them. *)
  ; unread : t list
      (** The runtimes [runtimes] goes without because nothing can call their
          account ([Account_unread]). The file declares them all the same. *)
  }

let degrade_loaded_for_missing_catalog
    ~called
    (loaded : materialized_config)
    (report : missing_catalog_report)
  : (materialized_config * startup_degradation, string) result
  =
  let { runtimes
      ; default_runtime = configured_default
      ; keeper_assignments = assignments
      ; media
      ; lanes
      ; _
      } = loaded in
  let is_missing = runtime_missing_from_report report in
  let active_runtimes = List.filter (fun (rt : t) -> not (is_missing rt.id)) runtimes in
  let disabled_runtime_ids =
    report.missing_models
    |> List.map (fun (missing : missing_catalog_model) -> missing.runtime_id)
    |> List.sort_uniq String.compare
  in
  let unavailable_assignments =
    List.filter_map
      (fun (keeper_name, runtime_id) ->
         if is_missing runtime_id && Option.is_none (find_declared_lane lanes runtime_id)
         then Some { keeper_name; runtime_id }
         else None)
      assignments
  in
  let default_drop =
    if is_missing configured_default.id
    then Some { route_name = runtime_default_route_name; runtime_id = configured_default.id }
    else None
  in
  let kept_lanes_rev, dropped_lane_candidates_rev, dropped_lanes_rev =
    List.fold_left
      (fun (kept, dropped_candidates, dropped_lanes) (lane : Runtime_lane.t) ->
         let kept_lane = Runtime_lane.filter ~keep:(fun id -> not (is_missing id)) lane in
         let dropped_candidates_for_lane =
           List.filter is_missing (Runtime_lane.ordered_candidates lane)
         in
         let dropped_candidates =
           match dropped_candidates_for_lane with
           | [] -> dropped_candidates
           | runtime_ids ->
             { lane_id = Runtime_lane.id lane; runtime_ids } :: dropped_candidates
         in
         match Runtime_lane.steps kept_lane with
         | [] ->
           ( kept
           , dropped_candidates
           , { lane_id = Runtime_lane.id lane
             ; runtime_ids = Runtime_lane.ordered_candidates lane
             }
             :: dropped_lanes )
         | _ :: _ ->
           ( kept_lane :: kept
           , dropped_candidates
           , dropped_lanes ))
      ([], [], [])
      lanes
  in
  let kept_lanes = List.rev kept_lanes_rev
  and dropped_lane_candidates = List.rev dropped_lane_candidates_rev
  and dropped_lanes = List.rev dropped_lanes_rev in
  let dropped_routes =
    [ default_drop ]
    |> List.filter_map Fun.id
  in
  let check_media_slot key = function
    | Some runtime_id when is_missing runtime_id -> None, [ key, runtime_id ]
    | other -> other, []
  in
  let kept_vision_reader, dropped_vr = check_media_slot "vision_reader" media.vision_reader in
  let kept_image_generator, dropped_ig =
    check_media_slot "image_generator" media.image_generator
  in
  let kept_media : Runtime_schema.media_overrides =
    { media with vision_reader = kept_vision_reader; image_generator = kept_image_generator }
  in
  let dropped_media_overrides = dropped_vr @ dropped_ig in
  let has_routing_references =
    (not (List.is_empty dropped_routes))
    || (not (List.is_empty dropped_media_overrides))
    || (not (List.is_empty dropped_lane_candidates))
    || not (List.is_empty dropped_lanes)
  in
  match active_runtimes with
  | [] ->
    Error
      (Printf.sprintf
         "%s: all configured runtime models are absent from the AGENT_CORE capability \
          catalog; cannot degrade without dispatching through provider_default"
         called)
  | _ when has_routing_references ->
    Error
      (missing_reference_error
         ~config_path:called
         ~configured_default_runtime_id:configured_default.id
         ~default_drop
         ~unavailable_assignments
         ~dropped_routes
         ~dropped_media_overrides
         ~dropped_lane_candidates
         ~dropped_lanes)
  | _ ->
    let degradation =
      { report
      ; configured_default_runtime_id = configured_default.id
      ; disabled_runtime_ids
      ; unavailable_assignments
      }
    in
    Ok
      ( { loaded with
          runtimes = active_runtimes
        ; media = kept_media
        ; lanes = kept_lanes
        }
      , degradation )
;;

(* Who asks for the file. [Strict] judges every declaration here. [Save] and
   [Boot] leave a runtime's own declarations to [prepare_degraded_loaded], which
   first takes out what the catalog has no row for. A server that comes up goes
   past a step that cannot run and a job nobody answers. A save goes past the
   ones the file on disk has already, and refuses the ones it adds. An account
   that is called and that nothing can call stays in the table for both, and
   [validate_account_change] refuses the save that adds one. *)
type purpose =
  | Strict
  | Save of { on_disk : unit -> Runtime_order_admission.judgement }
  | Boot

(* What its turns and its jobs go past: a job that is off calls nobody. *)
let gone_past ~jobs refusals =
  List.filter
    (fun (refusal : order_refusal) ->
       match refusal with
       | Step_refused { place; _ } -> not (Runtime_schema.is_job_turned_off jobs place)
       | Job_unanswered _ | Service_table_unknown _ -> true)
    refusals
;;

let warn_steps_passed_over refusals =
  List.iter
    (fun refusal ->
       let { path; message } : Runtime_toml.parse_error = error_of_order_refusal refusal in
       Log.Server.warn "%s: %s. This server goes past it" path message)
    refusals
;;

let still_called (passed : Runtime_order_admission.passed) runtimes =
  List.filter (fun (r : t) -> not (List.mem r.id passed.runtime_ids)) runtimes
;;

(* The runtimes the walks call, and the steps gone past. *)
let runtimes_that_answer ~purpose cfg runtimes =
  let* passed =
    (match purpose with
     | Strict ->
       Runtime_order_admission.check cfg runtimes
       |> Result.map (fun () -> Runtime_order_admission.nothing_passed cfg runtimes)
     | Save { on_disk } ->
       Runtime_order_admission.check_change ~on_disk cfg runtimes
       |> Result.map_error Runtime_order_admission.stop_refusals
     | Boot ->
       let+ (passed : Runtime_order_admission.passed) =
         Runtime_order_admission.pass_over cfg runtimes
         |> Result.map_error (List.concat_map snd)
       in
       warn_steps_passed_over (gone_past ~jobs:passed.jobs passed.refusals);
       passed)
    |> Result.map_error (fun refusals -> Orders_refused refusals)
  in
  Ok (still_called passed runtimes, passed)
;;

(* An address that only the jobs cannot be sent to stops no chat, so a strict
   load says nothing of it. Nor does an account that only Fusion calls: the
   caller counts no seat of Fusion. *)
let refuse_unread_accounts account_faults =
  match
    List.filter
      (fun ({ provider = _; fault; called } : Runtime_account_admission.at_fault) ->
         match fault with
         | Unread _ -> called
         | Address _ -> false)
      account_faults
  with
  | [] -> Ok ()
  | _ :: _ as unread ->
    Error (Accounts_unusable (List.map Runtime_account_admission.by_provider_id unread))
;;

let runtime_ids_of_accounts account_faults runtimes =
  List.filter_map
    (fun (rt : t) ->
       if
         List.exists
           (fun (at_fault : Runtime_account_admission.at_fault) ->
              String.equal at_fault.provider.id rt.provider.id)
           account_faults
       then Some rt.id
       else None)
    runtimes
;;

(* What the file says of an account nothing can call is judged once something
   can. Until then a window or a count it states wrong costs nobody. *)
let of_read_accounts runtimes =
  List.filter (fun (rt : t) -> Option.is_none (Runtime_instance.unread rt)) runtimes
;;

(* The schema does not carry the seats of [fusion]. *)
let fusion_seats_of_text text () =
  match Otoml.Parser.from_string_result text with
  | Error (_ : string) -> []
  | Ok toml -> Fusion_config.seats_a_run_calls toml
;;

let materialize_config
    ~purpose
    ~fusion_seats
    (cfg : Runtime_schema.config)
  : ( materialized_config * Runtime_schema.exact_output_lane_decl list
    , load_failure )
    result
  =
  let runtimes, dropped_bindings = partition_bindings cfg cfg.bindings in
  (* Ahead of default / assignment / route validation on purpose: a dangling
     binding makes a runtime the operator declared not exist, and the messages
     below can only describe an id something else referenced. *)
  let* () = validate_no_dangling_bindings ~dropped_bindings in
  let account_faults = Runtime_account_admission.faults ~fusion_seats cfg runtimes in
  let* () =
    match purpose with
    | Strict ->
      refuse_unread_accounts
        (Runtime_account_admission.faults ~fusion_seats:(fun () -> []) cfg runtimes)
    | Save _ | Boot -> Ok ()
  in
  let runtimes, left_out =
    List.partition_map
      (fun (rt : t) ->
         match Runtime_account_admission.left_out account_faults rt with
         | None -> Either.Left rt
         | Some reason -> Either.Right (rt, reason))
      runtimes
  in
  let dropped_bindings =
    List.map (fun ((rt : t), reason) -> rt.id, reason) left_out @ dropped_bindings
  in
  let* runtimes, { Runtime_order_admission.refusals = order_refusals; runtime_ids; jobs } =
    runtimes_that_answer ~purpose cfg runtimes
  in
  let dropped_bindings =
    List.map (fun id -> id, Passed_over) runtime_ids @ dropped_bindings
  in
  let assignments = cfg.keeper_assignments in
  (* Assignments name a declared lane or a runtime, so they are
     validated with the materialized lanes, like every other route id (#25394).
     A typo'd lane candidate can now surface before a typo'd assignment — the
     lane list the assignment names is the thing that had to exist first.

     Built before the default is resolved, because [\[runtime\].default] is a
     route of the same kind: it names a lane or a runtime, and the lane list
     has to exist for the first of those to resolve. *)
  let* lanes =
    lanes_of_decls ~dropped_bindings runtimes cfg.lane_decls
  in
  List.iter
    (fun (lane_id, past) ->
       Log.Server.info "runtime lane %S walks without %s"
         lane_id
         (String.concat
            ", "
            (List.map
               (fun (id, reason) -> Printf.sprintf "%s (%s)" id (string_of_drop_reason reason))
               past)))
    (candidates_walked_past ~dropped_bindings cfg.lane_decls);
  List.iter
    (fun (step, service) ->
       Log.Server.warn "%s is passed over: no account that is on answers for %S" step
         (Runtime_service.name service))
    (steps_nobody_answers cfg);
  (* The default is two facts, not one. [default_route] is what the file says,
     and it is what a keeper with no assignment is routed by -- the same string
     an assignment holds, resolved the same way. [rt] is the runtime that route
     enters on, which is the lane's head when the route names a lane, and it is
     what every reader asking for "the default runtime" gets.

     Before this they were one: the default had to name a runtime, so a keeper
     with no assignment could only walk a lane when the lane carried that
     runtime's own id -- which made a lane's name a contract, and left the lane
     the install path writes impossible to rename. *)
  let* default_route, rt =
    match cfg.default_runtime_id with
    | None -> Error Default_runtime_absent
    | Some did ->
      let entry_runtime_of_lane lane =
        match Runtime_lane.ordered_candidates lane with
        | head :: _ -> List.find_opt (fun (r : t) -> String.equal r.id head) runtimes
        | [] -> None
      in
      (match find_declared_lane lanes did with
       | Some lane ->
         (* [lanes_of_decls] resolved every candidate against [runtimes] and
            refuses an empty lane, so the head is there. *)
         (match entry_runtime_of_lane lane with
          | Some rt -> Ok (did, rt)
          | None ->
            Error
              (Default_runtime_unresolved
                 (resolution_of ~dropped_bindings
                    ~runtime_count:(List.length runtimes) did)))
       | None ->
         (match List.find_opt (fun (r : t) -> String.equal r.id did) runtimes with
          | None ->
            Error
              (Default_runtime_unresolved
                 (resolution_of ~dropped_bindings
                    ~runtime_count:(List.length runtimes) did))
          | Some rt -> Ok (did, rt)))
  in
  (* The spare names a conversation lane and nothing else. It is looked up
     among the declared lanes first, as a lane id shadows a runtime's; the
     other cases only choose which refusal to name. A built-in exact lane's id
     is reserved, an add-on lane's key is one only when the file declares that
     lane, and a runtime's id stays one while its binding is turned off. *)
  let* spare_lane_id =
    match cfg.spare_lane_id with
    | None -> Ok None
    | Some lane_id ->
      (match find_declared_lane lanes lane_id with
       | Some (_ : Runtime_lane.t) -> Ok (Some lane_id)
       | None ->
         let names_exact_lane =
           match Runtime_schema.exact_lane_owner_of_key lane_id with
           | None -> false
           | Some (Runtime_schema.Builtin _) -> true
           | Some (Runtime_schema.Addon _ as owner) ->
             List.exists
               (fun (decl : Runtime_schema.exact_output_lane_decl) ->
                  Runtime_schema.equal_exact_lane_owner decl.owner owner)
               cfg.exact_output_lane_decls
         in
         let refusal =
           if names_exact_lane
           then Spare_names_exact_lane
           else if List.exists (fun (r : t) -> String.equal r.id lane_id) runtimes
                || List.mem_assoc lane_id dropped_bindings
           then Spare_names_runtime
           else Spare_not_declared
         in
         Error (Spare_lane_refused { lane_id; refusal }))
  in
  let* () =
    validate_runtime_references ~dropped_bindings runtimes lanes
      (assignment_references assignments)
  in
  let* () =
    validate_runtime_references ~dropped_bindings runtimes lanes
      (media_override_references ~dropped_bindings cfg.media)
  in
  let active_exact_output_lanes =
    List.filter (fun (lane : Runtime_schema.exact_output_lane_decl) -> lane.enabled) jobs
  in
  let* () =
    validate_runtime_references ~dropped_bindings runtimes lanes
      (exact_lane_slot_references
         ~dropped_bindings
         active_exact_output_lanes)
  in
  let read_accounts = of_read_accounts runtimes in
  let* () =
    validate_exact_lane_cli_slot_seats ~runtimes:read_accounts active_exact_output_lanes
  in
  let* () =
    match purpose with
    | Strict ->
      let* () = validate_runtime_max_context runtimes in
      validate_runtime_thinking_requests runtimes
    | Save _ | Boot -> Ok ()
  in
  (* Every runtime on one provider account must declare the account's
     allowance alike: admission keeps one allowance per account. *)
  let* admission_allowances =
    Runtime_account_access.api_admission_allowances
      (List.filter_map
         (fun (runtime : t) ->
            match runtime.execution with
            | Runtime_execution.Agent_core sealed ->
              let without_its_key =
                if Runtime_credential_state.(key_missing (of_runtime runtime))
                then Some runtime.provider.id
                else None
              in
              Some (runtime.id, sealed, without_its_key)
            | Runtime_execution.Codex_app_server _
            | Runtime_execution.Claude_code _
            | Runtime_execution.Acp _ -> None)
         read_accounts)
    |> Result.map_error (fun disagreements ->
      Admission_allowances_disagree disagreements)
  in
  (* Every official client runtime on one account must declare the account's
     seats alike: its client processes run under one number. *)
  let* official_client_seats =
    Runtime_official_client_seats.of_declarations
      (List.filter_map
         (fun (runtime : t) ->
            match
              ( Runtime_execution.checkpoint_owner runtime.execution
              , runtime.binding.Runtime_schema.max_concurrent )
            with
            | Runtime_execution.Official_client, Some max_concurrent ->
              Some
                { Runtime_official_client_seats.runtime_id = runtime.id
                ; provider_id = runtime.provider.Runtime_schema.id
                ; max_concurrent
                }
            | Runtime_execution.Official_client, None
            | Runtime_execution.Masc_agent_core, (Some (_ : int) | None) -> None)
         read_accounts)
    |> Result.map_error (fun disagreements ->
      Official_client_seats_disagree disagreements)
  in
  (* The AGENT_CORE catalog membership gate is intentionally not called here:
     [load_list] stays a routing-validity parser for tests and config probes.
     Startup callers choose fail-closed [init_default_strict] or server-visible
     degraded boot [init_default_degraded_report]. *)
  let loaded : materialized_config =
    { runtimes
    ; default_runtime = rt
    ; default_route
    ; spare_lane_id
    ; keeper_assignments = assignments
    ; media = cfg.media
    ; lanes
    ; lsp_servers = cfg.lsp_servers
    ; typesafeai = cfg.typesafeai
    ; browser = cfg.browser
    ; machines = cfg.machines
    ; media_readers = cfg.media_readers
    ; admission_allowances
    ; official_client_seats
    ; source_config = cfg
    ; turned_off_ids =
        List.filter_map
          (fun (id, (_ : drop_reason)) ->
             if walked_past ~dropped_bindings id then Some id else None)
          dropped_bindings
        @ runtime_ids_of_accounts account_faults runtimes
    ; order_refusals
    ; account_faults
    ; unread = List.map fst left_out
    }
  in
  Ok (loaded, jobs)
;;

let load_file ~(config_path : string) ~purpose =
  let* text, cfg =
    Runtime_toml.read_file config_path
    |> Result.map_error (fun errs -> Toml_unparsable errs)
  in
  let* materialized =
    materialize_config ~purpose ~fusion_seats:(fusion_seats_of_text text) cfg
  in
  Ok (config_observation ~path:config_path text, materialized)
;;

let load_observation (observation : config_observation) ~purpose =
  let* cfg =
    Runtime_toml.parse_string observation.source_text
    |> Result.map_error (fun errs -> Toml_unparsable errs)
  in
  let* materialized =
    materialize_config
      ~purpose
      ~fusion_seats:(fusion_seats_of_text observation.source_text)
      cfg
  in
  Ok (observation, materialized)
;;

(* The public five-tuple stays as its callers destructure it. The remaining
   runtime.toml settings travel in the named materialization to [set_loaded]. *)
let load_list ~config_path =
  load_file ~config_path ~purpose:Strict
  |> Result.map
       (fun ((_ : config_observation), ((loaded : materialized_config), _)) ->
         ( loaded.runtimes
         , loaded.default_runtime
         , loaded.keeper_assignments
         , loaded.media
         , loaded.lanes ))
;;

let runtimes_of_config cfg =
  materialize_config ~purpose:Strict ~fusion_seats:(fun () -> []) cfg
  |> Result.map (fun ((loaded : materialized_config), _) -> loaded.runtimes)
;;

(* ---- Lazy default runtime singleton ---- *)

module Admission_accounts = Map.Make (String)
module Index = Runtime_declaration_index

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
        (* [\[runtime\].default] as the file writes it: a declared lane's id or
           a runtime's. It is the route a keeper with no assignment is resolved
           by, and [default_runtime] is the runtime that route enters on. *)
  ; spare_lane_id : string option
        (* [\[runtime\].spare] as the file writes it, checked to name a
           declared lane. It is read through [lanes], so the spare walks the
           lane as it is loaded. *)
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
  ; source : (config_source_revision * Runtime_schema.config) option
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
  ; startup_degradation : startup_degradation option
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
  ; startup_degradation = None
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

let preserve_candidate previous (runtime : t) =
  match List.find_opt (fun (old : t) ->
    String.equal old.id runtime.id
    && Runtime_schema.equal_provider old.provider runtime.provider
    && Runtime_schema.equal_model_spec old.model runtime.model
    && same_dispatch_binding old.binding runtime.binding
    && Runtime_execution.same_account_selection old.execution runtime.execution) previous with
  | None -> runtime
  | Some old ->
    let candidate_backpressure =
      Runtime_candidate_backpressure.preserve_observation
        ~previous:old.candidate_backpressure ~current:runtime.candidate_backpressure
    in
    { runtime with candidate_backpressure }
;;

let preserve_indexed previous (runtime : t) =
  preserve_candidate (Index.matching previous runtime.id) runtime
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
  let ( let* ) = Result.bind in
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
        preserve_candidate [old.runtime] built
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
    ?startup_degradation
    ~(observation : config_observation)
    ~(exact_output_lane_decls : Runtime_schema.exact_output_lane_decl list)
    (loaded : materialized_config) =
  (* Reuse observations only when the actual resolved binding is unchanged.
     Compare the identities frozen at materialization, never re-resolve old
     credentials/catalog facts after a reload. Removed/rebound rows retain no
     global registry entry; in-flight snapshots alone keep their old cells. *)
  let previous = Atomic.get loaded_state_ref in
  warn_account_faults ~before:previous.account_faults loaded.account_faults;
  let preserve = preserve_indexed previous.runtimes in
  let runtimes = List.map preserve loaded.runtimes in
  let rt = preserve loaded.default_runtime in
  (* Before the runtimes are published, so a request on a new runtime is
     admitted under the account allowance it was configured with. *)
  Llm_provider.Provider_admission.publish loaded.admission_allowances;
  let source_config_version = Atomic.fetch_and_add source_config_version_counter 1 + 1 in
  Runtime_official_client_seats.publish loaded.official_client_seats;
  publish_loaded_state
    { default_runtime = Some rt
    ; default_route = Some loaded.default_route
    ; spare_lane_id = loaded.spare_lane_id
    ; runtimes = index_runtimes runtimes
    ; host_admission_caps = host_admission_capacities runtimes
    ; keeper_assignments = index_assignments loaded.keeper_assignments
    ; media = loaded.media
    ; lanes = index_lanes loaded.lanes
    ; browser = Some loaded.browser
    ; machines = Some loaded.machines
    ; media_readers = Some loaded.media_readers
    ; lsp_servers = loaded.lsp_servers
    ; config_path = Some observation.path
    ; source = Some (observation.source_revision, loaded.source_config)
    ; source_config_version
    ; person_bindings =
        (match previous.source with
         | Some _ -> previous.person_bindings
         | None -> Atomic.make Person_bindings.empty)
    ; materialized = Atomic.make Person_bindings.empty
    ; startup_degradation
    ; exact_slots =
        exact_slot_degradation_of
          ~turned_off_ids:loaded.turned_off_ids
          runtimes
          exact_output_lane_decls
    ; turned_off_ids = loaded.turned_off_ids
    ; order_refusals = loaded.order_refusals
    ; account_faults = loaded.account_faults
    ; unread = loaded.unread
    ; jobs = exact_output_lane_decls
    };
  Runtime_typesafeai_policy.publish loaded.typesafeai;
  Runtime_startup_state.note_runtime_loaded ()

let init_default ~config_path =
  let* observation, (loaded, exact_output_lane_decls) =
    load_file ~config_path ~purpose:Strict
    |> Result.map_error (to_diagnostic_text ~config_path)
  in
  set_loaded ~observation ~exact_output_lane_decls loaded;
  Ok ()

(* An exact-output slot names a runtime binding: the lane configuration and the
   binding table use the same "<provider>.<model>" id. Restating that binding in
   a second file is how a slot came to point at a declaration nobody had
   written, and how a binding's declared connect timeout stopped reaching the
   slot that runs on it (#37004). The slots are the bindings.

   The binding itself travels, not a list of fields read off it. Handing over a
   subset left the exact request without the connect deadline (#37004), then
   without the declared effort (#37326), then on a different wire than the
   Keeper's own requests (#37674) -- three turns of the same field going
   missing at this boundary. *)
let exact_output_targets runtimes =
  (* An exact-output slot resolves against the AGENT_CORE catalog, which speaks
     only of endpoints. A subscription CLI has none — it is a local binary named
     by [command] — so declaring one as a target only to have the binding
     resolver reject it reports a missing catalog provider where the truth is
     that this kind of runtime does no exact output. *)
  List.fold_right
    (fun (rt : t) targets ->
       match targets, rt.execution with
       | (Error (_ : Runtime_account_access.refusal) as refused), _ -> refused
       | Ok targets, Runtime_execution.Agent_core sealed ->
         (* The slot keeps the key, so the registry is
            where the key leaves the seal (plan D4). *)
         Result.map
           (fun config ->
           ({ target_ref = rt.id
            ; (* [enable_thinking] is a per-turn control the Keeper path sets as
                 it builds each request, so the binding config carries none yet.
                 An exact request has one shape and asks once, here, from the
                 same row the Keeper reads. *)
              binding =
                { config with
                  Llm_provider.Provider_config.enable_thinking =
                    Runtime_schema.thinking_request rt.model
                }
            ; (* A slot's credential is the key its binding already resolved --
                 the one the Keeper's requests carry, whatever source the
                 binding named. Handing over the environment name instead sent
                 the resolver back to read it a second time, and a binding fed
                 from a file or an inline value had no name to hand over, so it
                 reached the wire with no key at all. An environment name that
                 resolved to nothing stays named, so the refusal can say which. *)
              credential =
                (let key = config.Llm_provider.Provider_config.api_key in
                 match rt.provider.Runtime_schema.credentials with
                 | Some (Runtime_schema.Env name) when Llm_provider.Secret.is_empty key ->
                   Agent_core.Exact_output.Credential_unresolved
                     { environment_variable = name }
                 | Some (Runtime_schema.Env _ | Runtime_schema.File _ | Runtime_schema.Inline _)
                   -> Agent_core.Exact_output.Credential_resolved key
                 | None when Llm_provider.Secret.is_empty key ->
                   Agent_core.Exact_output.Credential_not_declared
                 | None -> Agent_core.Exact_output.Credential_resolved key)
            ; body_timeout_s = rt.provider.Runtime_schema.exact_body_timeout_s
            ; (* A model the catalog has no row for is a slot only through what
                 runtime.toml states for the five reads [Runtime_exact_reads]
                 names; a provider preset does not stand in for one of them.
                 The capability override alone says nothing
                 about that: on the Anthropic wire the adapter copies the
                 catalog answer into it when the model states nothing
                 ([Runtime_adapter.with_client_history_replay]). Where all five
                 are stated, the slot answers with them as runtime.toml states
                 them, laid over what the binding's Keeper turns run on, which
                 is that override; a table that states them always yields one.
                 The provider's API shape (schema dialect, thinking control,
                 system prompt, document input) is that override's, so the
                 preset answers there where runtime.toml states nothing. A
                 model row, where the catalog has one, answers instead. *)
              model_declaration =
                (match
                   ( Runtime_exact_reads.parse rt
                   , Llm_provider.Provider_config.capabilities_for_config_model config )
                 with
                 | Ok stated, Some base ->
                   Agent_core.Exact_output.Declared_model
                     (Runtime_exact_reads.capabilities_over ~base stated)
                 | Ok (_ : Runtime_exact_reads.stated), None
                 | Error (_ : Runtime_exact_reads.t * Runtime_exact_reads.t list), (Some _ | None)
                   -> Agent_core.Exact_output.No_model_declaration)
            } : Agent_core.Exact_output.declared_target)
             :: targets)
           (Runtime_account_access.authorize_api sealed)
       | ( Ok (_ : Agent_core.Exact_output.declared_target list)
         , ( Runtime_execution.Codex_app_server _
           | Runtime_execution.Claude_code _
           | Runtime_execution.Acp _ ) ) -> targets)
    runtimes
    (Ok [])
;;

(* The configured runtimes an exact lane calls as CLI slots: the registry
   admits these ids as written and every other id as a catalog target. *)
let exact_output_cli_runtime_ids runtimes =
  List.filter_map
    (fun (runtime : t) ->
       match exact_slot_kind_of_runtime runtime with
       | Runtime_schema.Exact_cli -> Some runtime.id
       | Runtime_schema.Exact_http -> None)
    runtimes
;;

type exact_output_catalog =
  { catalog_input : Agent_core.Exact_output.resolver_catalog_input
  ; catalog_cli_runtime_ids : string list
  ; catalog_description : string
  ; catalog_exact_slots : exact_slot_degradation
  ; catalog_turned_off_ids : string list
  }

(* The one place a registry build decides what rule 3 leaves out: boot, every
   config commit, the save preview and the on-disk rebuild check call this
   with the runtimes and lanes they are about to publish. A gap slot (its
   provider declares no [exact-body-timeout-s]) is not handed to the resolver,
   so the registry leaves it out and the lane keeps its other slots, CLI ones
   included; a lane left empty (every slot a gap or in [turned_off_ids]) is excused from the required lanes
   ([catalog_exact_slots.emptied_lane_ids]), so it alone is unavailable. The
   runtimes of an account at fault are in the table and in [turned_off_ids], and
   the registry is given none of them: one address it refuses would cost it
   every target. *)
let exact_output_resolver_catalog ~turned_off_ids ~exact_output_lane_decls runtimes =
  let exact_slots =
    exact_slot_degradation_of ~turned_off_ids runtimes exact_output_lane_decls
  in
  let on = List.filter (fun (rt : t) -> not (List.mem rt.id turned_off_ids)) runtimes in
  Result.map
    (fun targets ->
      let targets =
        List.filter
          (fun (target : Agent_core.Exact_output.declared_target) ->
             not
               (List.exists
                  (fun (gap : exact_slot_body_deadline_gap) ->
                     String.equal gap.slot_id target.target_ref)
                  exact_slots.gaps))
          targets
      in
      { catalog_input = Agent_core.Exact_output.Embedded_with_targets targets
      ; catalog_cli_runtime_ids = exact_output_cli_runtime_ids on
      ; catalog_description =
          Printf.sprintf
            " from AGENT_CORE embedded catalog with %d runtime binding(s) as targets"
            (List.length targets)
      ; catalog_exact_slots = exact_slots
      ; catalog_turned_off_ids = turned_off_ids
      })
    (exact_output_targets on)
;;

let load_exact_output_resolver_snapshot catalog =
  Agent_core.Exact_output.load_resolver_snapshot
    ~target_binding_policy:Agent_core.Exact_output.Exclude_unbound_targets
    ~catalog
    ()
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

(* Withdrawing the registry also ends any stale state: nothing kept is
   serving any more. Setup resume withdraws through here when it cannot
   publish. *)
let unpublish_exact_output_registry () =
  Runtime_exact_output_registry.unpublish ()
  |> Result.map (fun () -> Atomic.set exact_output_registry_stale_ref None)
;;

(* Fail-closed startup entry point: [load_list] (routing validation)
   PLUS the AGENT_CORE capability-catalog gate. Strict callers use this so an operator
   runtime.toml whose model is absent from the catalog is rejected before boot —
   the gate that load_list intentionally no longer applies, kept out of load_list
   so unit tests stay catalog-independent. *)
let init_default_strict_report ~config_path =
  match load_file ~config_path ~purpose:Strict with
  | Error failure -> Error (Runtime_config_error (to_diagnostic_text ~config_path failure))
  | Ok (observation, ((loaded : materialized_config), exact_output_lane_decls)) ->
    (match missing_runtime_model_capabilities ~config_path loaded.runtimes with
     | Some report -> Error (Missing_catalog_models report)
     | None ->
       set_loaded ~observation ~exact_output_lane_decls loaded;
       Ok ())

let init_default_strict ~config_path =
  init_default_strict_report ~config_path
  |> Result.map_error strict_init_error_to_string

(* Prepare one immutable runtime publication. Boot and config edits share the
   same catalog exclusion so a save cannot reactivate an unavailable route.
   [called] is what a refusal calls the file, here and in the checks of a save:
   an answer over HTTP holds no path of this computer. *)
let prepare_degraded_loaded ~config_path ?(called = config_path)
    ((loaded : materialized_config), exact_output_lane_decls) =
  let* loaded, startup_degradation =
    match missing_runtime_model_capabilities ~config_path loaded.runtimes with
    | None -> Ok (loaded, None)
    | Some report ->
        let* loaded, degradation = degrade_loaded_for_missing_catalog ~called loaded report in
        Ok (loaded, Some degradation)
  in
  let* () =
    (let read_accounts = of_read_accounts loaded.runtimes in
     let* () = validate_runtime_max_context read_accounts in
     validate_runtime_thinking_requests read_accounts)
    |> Result.map_error (to_diagnostic_text ~config_path:called)
  in
  Ok
    ( loaded
    , exact_output_lane_decls
    , startup_degradation )
;;

let initialize_degraded_loaded ~config_path read =
  let* observation, parsed =
    Result.map_error
      (fun failure -> Runtime_config_error (to_diagnostic_text ~config_path failure))
      read
  in
  let* (loaded : materialized_config), exact_output_lane_decls, startup_degradation =
    prepare_degraded_loaded ~config_path parsed
    |> Result.map_error (fun msg -> Runtime_config_error msg)
  in
  set_loaded
    ?startup_degradation
    ~observation
    ~exact_output_lane_decls
    loaded;
  Ok (match startup_degradation with
    | None -> Initialized
    | Some degradation -> Initialized_degraded degradation)
;;

let init_default_degraded_report ~config_path =
  load_file ~config_path ~purpose:Boot
  |> initialize_degraded_loaded ~config_path
;;

let init_default_degraded_observation (observation : config_observation) =
  load_observation observation ~purpose:Boot
  |> initialize_degraded_loaded ~config_path:observation.path
;;

let is_multi_account () = Runtime_account_access.is_multi_account ()
let runtime_state () = Atomic.get loaded_state_ref
let browser_configuration () = (runtime_state ()).browser
let machine_configuration () = (runtime_state ()).machines
let media_reader_declarations () = (runtime_state ()).media_readers
let source_config () = Option.map snd (runtime_state ()).source
let turned_off_ids () = (runtime_state ()).turned_off_ids

let exact_slot_kind_of_id id =
  let state = runtime_state () in
  match Index.find state.runtimes id with
  | Some runtime -> exact_slot_kind_of_runtime runtime
  | None ->
    let declared_kind (config : Runtime_schema.config) =
      Option.bind
        (List.find_opt
           (fun binding -> String.equal (Runtime_schema.binding_key binding) id)
           config.bindings)
        (fun (binding : Runtime_schema.binding) ->
           Option.map
             (fun (provider : Runtime_schema.provider) ->
                Runtime_schema.exact_slot_kind_of_api_format provider.api_format)
             (Runtime_schema.provider_of_id config binding.provider_id))
    in
    (match Option.bind (Option.map snd state.source) declared_kind with
     | Some kind -> kind
     (* Load refuses a slot whose id no binding carries, so a loaded table
        never asks for one. *)
     | None -> Runtime_schema.Exact_http)
;;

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
let startup_degradation () = (runtime_state ()).startup_degradation
let startup_degraded () = Option.is_some (startup_degradation ())
let exact_slot_degradation () = (runtime_state ()).exact_slots
let exact_slot_body_deadline_gaps () = (exact_slot_degradation ()).gaps

let steps_passed_over () =
  let state = runtime_state () in
  gone_past ~jobs:state.jobs state.order_refusals
;;

let accounts_passed_over () = (runtime_state ()).account_faults

let startup_report_to_yojson () =
  let state = runtime_state () in
  startup_degradation_to_yojson
    ~exact_slots:state.exact_slots
    ~exact_registry_stale:(exact_output_registry_stale ())
    ~passed_over:(gone_past ~jobs:state.jobs state.order_refusals)
    ~accounts:state.account_faults
    state.startup_degradation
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

(* The route [\[runtime\].default] names, as the file writes it: a declared
   lane's id or a runtime's. This is what a keeper with no assignment is
   routed by, resolved through {!resolve_assignment} like any assignment.
   {!get_default_runtime_id} answers with the runtime that route enters on --
   the lane's head when the route names a lane -- which is what a reader
   naming a model wants. The two were one value while the default could only
   name a runtime. *)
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

type dashboard_runtime_defaults_snapshot =
  { default_runtime : t option
  ; runtimes : t list
  ; media : Runtime_schema.media_overrides
  ; config_path : string option
  }

let dashboard_runtime_defaults_snapshot () =
  let state = runtime_state () in
  { default_runtime = state.default_runtime
  ; runtimes = Index.rows state.runtimes
  ; media = state.media
  ; config_path = state.config_path
  }
;;

(* Admitted [verifier_exact] slot ids in frozen declaration order from the
   published exact-output registry — the single provider-selection SSOT for
   completion-authority judgement calls. [Error] names why the
   lane cannot judge (registry not published, lane unconfigured, or no admitted
   slots); there is no fallback to another route. *)
(* The one answer to "can this runtime judge a completion review?".

   A review is dispatched with [Keeper_required_tools.Required] and the managed
   verification.system prompt, so the two Agent Core conditions below are not
   extra caution: [Keeper_required_tools.check_provider] refuses a binding
   without inline tools, and AGENT_CORE refuses a request carrying a system
   prompt to a model that takes none ([Unsupported_system_prompt]). Reading
   them here moves those refusals ahead of the dispatch instead of paying one
   failed attempt per review to rediscover them (#37382). Both read the same
   capabilities the dispatch path reads — no caller passes a capability
   override to either. *)
let verifier_runtime_admission (runtime : t) =
  match Runtime_step_fitness.cannot_judge runtime with
  | None -> Ok ()
  | Some reason -> Error (runtime.id ^ ": " ^ reason)
;;

(* Apply the same CLI-only constraint to a materialized setup selection
   and to the published binding. A same-named lane cannot judge a slot. *)
let verifier_cli_runtime_admission (runtime : t) =
  match runtime.execution with
  | Runtime_execution.Agent_core _ ->
    Error (runtime.id ^ ": verifier CLI slot must name an official client")
  | Runtime_execution.Claude_code _ | Runtime_execution.Codex_app_server _
  | Runtime_execution.Acp _ ->
    verifier_runtime_admission runtime
;;

let admit_cli_slot ~runtime_id ~is_lane = function
  | Some runtime -> verifier_cli_runtime_admission runtime
  | None when is_lane runtime_id ->
    Error (runtime_id ^ ": verifier CLI slot must be a direct runtime, not a lane")
  | None -> Error (runtime_id ^ ": verifier CLI runtime is not configured")
;;

let verifier_cli_slot_admission_in ~runtimes ~lane_ids ~runtime_id =
  admit_cli_slot ~runtime_id ~is_lane:(fun id -> List.mem id lane_ids)
    (List.find_opt (fun (runtime : t) -> String.equal runtime.id runtime_id) runtimes)
;;

let verifier_cli_slot_admission ~runtime_id =
  let state = runtime_state () in
  admit_cli_slot ~runtime_id ~is_lane:(fun id -> Option.is_some (Index.find state.lanes id))
    (Index.find state.runtimes runtime_id)
;;

(* One declared [verifier_exact] slot the lane cannot judge through.
   [position] counts from 1 along the lane's [slots], so it names the same
   line of runtime.toml as the registry's own rejected-slot report. *)
type verifier_slot_rejection =
  { position : int
  ; slot_id : string
  ; detail : string
  }

type verifier_exact_lane_slots =
  { admitted_slots : (string * Types_core.verifier_slot_kind) list
  ; slot_rejections : verifier_slot_rejection list
  }

let verifier_slot_rejection_to_string (rejection : verifier_slot_rejection) =
  Printf.sprintf
    "slot %d (%S) cannot judge: %s"
    rejection.position
    rejection.slot_id
    rejection.detail
;;

(* A catalog slot of this lane names a runtime id, because judgement dispatches
   that id alone ([verifier_exact_slot_admission]); the same id must also be an
   exact-output target, which the registry answers separately. A cli slot must
   additionally be an official client, which is why the two entry points differ
   while the verdict behind them does not. *)
let verifier_catalog_slot_admission ~runtime_id =
  match Index.find (runtime_state ()).runtimes runtime_id with
  | None -> Error (runtime_id ^ ": verifier slot names no configured runtime")
  | Some runtime -> verifier_runtime_admission runtime
;;

(* Walk the lane exactly as runtime.toml declared it and keep, in that order,
   the ids that can judge. Positions come from the declaration rather than
   from the admitted list, so a rejected sibling does not shift the numbers a
   report prints.

   [registry_slots] are the slots publication kept, with their kind. A slot
   the registry itself dropped is skipped here rather than rejected again:
   the boot report already names it, with the cause this module cannot see
   (#37179 reports the runtime-table cause only).

   Before #37382 the catalog slots were handed out with no admission check at
   all, so a binding that takes no inline tools or no system prompt was
   dispatched and refused one attempt later, per review, forever. *)
let verifier_exact_lane_admission
      ~(declared : Runtime_schema.exact_output_lane_decl)
      ~(registry_slots : Runtime_exact_output_registry.lane_slot list)
  =
  let published_kind slot_id =
    List.find_map
      (function
        | Runtime_exact_output_registry.Http slot when String.equal slot.slot_id slot_id ->
          Some Types_core.Catalog_slot
        | Runtime_exact_output_registry.Cli { runtime_id } when String.equal runtime_id slot_id ->
          Some Types_core.Cli_slot
        | Runtime_exact_output_registry.Http _ | Runtime_exact_output_registry.Cli _ -> None)
      registry_slots
  in
  let admission kind slot_id =
    match kind with
    | Types_core.Cli_slot -> verifier_cli_slot_admission ~runtime_id:slot_id
    | Types_core.Catalog_slot | Types_core.Explicit_runtime ->
      verifier_catalog_slot_admission ~runtime_id:slot_id
  in
  let rec walk position admitted rejected = function
    | [] -> { admitted_slots = List.rev admitted; slot_rejections = List.rev rejected }
    | slot_id :: rest ->
      (match published_kind slot_id with
       | None -> walk (position + 1) admitted rejected rest
       | Some kind ->
         (match admission kind slot_id with
          | Ok () -> walk (position + 1) ((slot_id, kind) :: admitted) rejected rest
          | Error detail ->
            walk (position + 1) admitted ({ position; slot_id; detail } :: rejected) rest))
  in
  walk 1 [] [] declared.slot_ids
;;

(* The published lane split into what can judge and what cannot. The registry
   carries the ids verbatim because only [Runtime] holds the runtime table that
   answers admission, and that table changes only through a reload that
   republishes the registry — so this stays a projection of the declaration
   rather than a second copy of it. *)
let verifier_exact_lane_resolution () =
  match Runtime_exact_output_registry.current () with
  | Error error ->
    Error (Runtime_exact_output_registry.publication_error_to_string error)
  | Ok registry ->
    (match
       Runtime_exact_output_registry.resolve_lane
         registry
         ~lane_id:(Standalone_lane.to_id Verifier)
     with
     | Error error ->
       Error (Runtime_exact_output_registry.lane_resolution_error_to_string error)
     | Ok { slots = registry_slots } ->
       (match
          Runtime_exact_output_registry.declared_lane
            registry
            ~lane_id:(Standalone_lane.to_id Verifier)
        with
        | None ->
          (* [resolve_lane] answered [Ok], so the registry admitted this lane
             from a declaration it still holds. *)
          Error
            (Runtime_exact_output_registry.lane_resolution_error_to_string
               (Runtime_exact_output_registry.Exact_lane_unconfigured
                  { lane_id = Standalone_lane.to_id Verifier }))
        | Some declared -> Ok (verifier_exact_lane_admission ~declared ~registry_slots)))
;;

let verifier_exact_lane_slots () =
  Result.bind (verifier_exact_lane_resolution ()) (fun lane ->
    match lane.admitted_slots with
    (* [resolve_lane] answers [Ok] only when the lane declares at least one
       slot, so nothing admitted means every declared slot was rejected —
       either by publication or by the runtime table. *)
    | [] ->
      Error
        (Printf.sprintf
           "verifier_exact has no slot that can judge: %s"
           (String.concat "; " (List.map verifier_slot_rejection_to_string lane.slot_rejections)))
    | _ :: _ -> Ok lane.admitted_slots)
;;

(* [Ok] carries the declared slots this lane cannot judge through, so a caller
   that reports readiness can also say why the lane is short of the
   declaration. An empty list means the whole declaration is usable.

   Readiness and {!verifier_exact_lane_slots} now answer from one
   admission. They used to disagree — readiness applied a second, stricter
   predicate to catalog slots — and that disagreement is what let the
   completion authority start on a lane that refused every review. *)
let verifier_exact_lane_readiness () =
  Result.bind (verifier_exact_lane_resolution ()) (fun lane ->
    match lane.admitted_slots with
    | [] ->
      Error
        (Printf.sprintf
           "verifier_exact has no dispatchable slot: %s"
           (String.concat
              "; "
              (List.map verifier_slot_rejection_to_string lane.slot_rejections)))
    | _ :: _ -> Ok lane.slot_rejections)
;;

let media_overrides () = (runtime_state ()).media

(* [runtime.lanes.<id>] ordered failover candidate lists. Reads the Atomic ref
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

let verifier_exact_slot_admission ~candidate_kind ~runtime_id =
  match candidate_kind with
  | Types_core.Cli_slot -> verifier_cli_slot_admission ~runtime_id
  | Types_core.Catalog_slot | Types_core.Explicit_runtime ->
    (match get_runtime_by_id runtime_id with
     | Some runtime -> verifier_runtime_admission runtime
     | None -> Error (runtime_id ^ ": verifier requires a configured direct runtime"))
;;

let resolve_host_assignment (state : loaded_state) (assigned_id : string) =
  match Index.find state.lanes assigned_id with
  | Some lane -> `Lane lane
  | None ->
    (match Index.find state.runtimes assigned_id with
     | Some runtime -> `Lane (Runtime_lane.make ~id:runtime.id [ runtime.id ])
     | None ->
       (match
          Option.bind state.startup_degradation (fun degradation ->
            List.find_opt
              (fun (missing : missing_catalog_model) ->
                 String.equal missing.runtime_id assigned_id)
              degradation.report.missing_models)
        with
        | Some missing -> `Unavailable missing
        | None -> `Missing))
;;

(* Resolve a keeper assignment to a lane. Declared lanes are preferred so a lane
   id can shadow a runtime id (lanes are explicit operator routing constructs).
   An assignment naming a bare runtime resolves to a lane holding that runtime
   alone.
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

(* The same admission [Keeper_agent_run.resolve_turn_walk_owner] reads: a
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
  ; rs_spare_lane : Runtime_lane.t option
  ; rs_default_runtime : t option
  ; rs_runtimes : t list
  ; rs_assignments : (string * string) list
  ; rs_lanes : Runtime_lane.t list
  ; rs_media : Runtime_schema.media_overrides
  ; rs_config_path : string option
  ; rs_source : (config_source_revision * Runtime_schema.config) option
  ; rs_order_refusals : order_refusal list
  ; rs_resolve_assignment : string ->
      [ `Lane of Runtime_lane.t | `Unavailable of missing_catalog_model | `Missing ]
  }

let dashboard_runtime_resolved_snapshot () =
  let state = runtime_state () in
  { rs_default_route = state.default_route
  ; rs_spare_lane = Option.bind state.spare_lane_id (Index.find state.lanes)
  ; rs_default_runtime = state.default_runtime
  ; rs_runtimes = Index.rows state.runtimes
  ; rs_assignments = Index.rows state.keeper_assignments
  ; rs_lanes = Index.rows state.lanes
  ; rs_media = state.media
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
    | Some (`Unavailable _ | `Missing) | None -> []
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

(* A keeper assignment and a route id are routing labels: each names a declared
   lane or a runtime. The binding a turn actually opens is the lane's first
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
  | `Unavailable _ | `Missing -> None
;;

let temperature_of_runtime_id (id : string) : float option =
  Option.bind (get_runtime_by_id id) temperature_of_runtime
;;

let top_p_of_runtime_id (id : string) : float option =
  match get_runtime_by_id id with
  | Some rt -> rt.model.top_p
  | None -> None
;;

(* A binding may override the effort for one use of a shared model. *)
let reasoning_effort_of_runtime_id (id : string)
  : Llm_provider.Reasoning_effort.t option
  =
  match get_runtime_by_id id with
  | Some rt -> Runtime_binding_effort.declared rt.binding rt.model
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

let config_path () : string option =
  Config_dir_resolver.log_warnings ~context:"Runtime" ();
  let resolution = Config_dir_resolver.resolve () in
  match resolution.config_root.source with
  | Local_masc ->
      let path =
        Filename.concat resolution.config_root.path
          Config_dir_resolver.runtime_toml_filename
      in
      if Sys.file_exists path then Some path else None
  | Missing -> None
;;

(* The one spelling of "no runtime config path resolves". Two producers
   (this resolver and the assignment transaction below) and the dashboard
   route's 404 mapping share it; a consumer that needs to BRANCH on the
   condition asks [runtime_config_path_opt] instead of matching the
   sentence. *)
let runtime_config_path_missing_message = "runtime config path not found"

let runtime_config_path_opt ?runtime_config_path () =
  match runtime_config_path with
  | Some path -> Some path
  | None -> config_path ()
;;

let runtime_config_path_result ?runtime_config_path () =
  Option.to_result
    (runtime_config_path_opt ?runtime_config_path ())
    ~none:runtime_config_path_missing_message
;;

let load_file_result path =
  try Ok (Fs_compat.load_file path) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Printf.sprintf
         "failed to read runtime config %s: %s"
         path
         (Printexc.to_string exn))
;;

type config_obs_file_stamp =
  { cofs_dev : int
  ; cofs_ino : int
  ; cofs_size : int
  ; cofs_mtime : float
  ; cofs_ctime : float
  ; cofs_perm : int
  ; cofs_uid : int
  ; cofs_gid : int
  }

let equal_config_obs_file_stamp a b =
  a.cofs_dev = b.cofs_dev
  && a.cofs_ino = b.cofs_ino
  && a.cofs_size = b.cofs_size
  && Float.equal a.cofs_mtime b.cofs_mtime
  && Float.equal a.cofs_ctime b.cofs_ctime
  && a.cofs_perm = b.cofs_perm
  && a.cofs_uid = b.cofs_uid
  && a.cofs_gid = b.cofs_gid
;;

let config_obs_lstat_regular path =
  match Unix.lstat path with
  | st ->
    (match st.Unix.st_kind with
     | Unix.S_REG ->
       Some
         { cofs_dev = st.Unix.st_dev
         ; cofs_ino = st.Unix.st_ino
         ; cofs_size = st.Unix.st_size
         ; cofs_mtime = st.Unix.st_mtime
         ; cofs_ctime = st.Unix.st_ctime
         ; cofs_perm = st.Unix.st_perm
         ; cofs_uid = st.Unix.st_uid
         ; cofs_gid = st.Unix.st_gid
         }
     | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
       None)
  | exception Unix.Unix_error _ -> None
;;

let config_obs_stamp_is_settled ~now stamp =
  now -. stamp.cofs_mtime > 0.05 && now -. stamp.cofs_ctime > 0.05
;;

let config_observation_cache_max_entries = 32
let config_observation_cache_mu = Stdlib.Mutex.create ()
let config_observation_cache_forget_gen = Atomic.make 0

let config_observation_cache
    : (string, config_obs_file_stamp * config_observation) Hashtbl.t
  =
  Hashtbl.create 8
;;

let forget_config_observation_cache path =
  Stdlib.Mutex.protect config_observation_cache_mu (fun () ->
    Atomic.incr config_observation_cache_forget_gen;
    Hashtbl.remove config_observation_cache path)
;;

let load_config_observation ?runtime_config_path () =
  let* path = runtime_config_path_result ?runtime_config_path () in
  let now_before = Unix.gettimeofday () in
  let start_gen = Atomic.get config_observation_cache_forget_gen in
  let before = config_obs_lstat_regular path in
  let cached =
    match before with
    | Some stamp when config_obs_stamp_is_settled ~now:now_before stamp ->
      Stdlib.Mutex.protect config_observation_cache_mu (fun () ->
        match Hashtbl.find_opt config_observation_cache path with
        | Some (cached_stamp, obs) when equal_config_obs_file_stamp cached_stamp stamp ->
          Some obs
        | Some _ | None -> None)
    | Some _ | None -> None
  in
  match cached with
  | Some obs ->
    (match Eio_guard.execution_context () with
     | Eio_guard.Eio_fiber -> Eio.Fiber.check ()
     | Eio_guard.Non_eio -> ());
    Ok obs
  | None ->
    let* content = load_file_result path in
    let obs = config_observation ~path content in
    (match before, config_obs_lstat_regular path with
     | Some s1, Some s2
       when config_obs_stamp_is_settled ~now:now_before s1
            && equal_config_obs_file_stamp s1 s2
            && config_obs_stamp_is_settled ~now:(Unix.gettimeofday ()) s2 ->
       Stdlib.Mutex.protect config_observation_cache_mu (fun () ->
         if Atomic.get config_observation_cache_forget_gen = start_gen
         then (
           if
             Hashtbl.length config_observation_cache >= config_observation_cache_max_entries
             && not (Hashtbl.mem config_observation_cache path)
           then Hashtbl.clear config_observation_cache;
           Hashtbl.replace config_observation_cache path (s2, obs)))
     | (Some _ | None), (Some _ | None) -> ());
    Ok obs
;;

let runtime_parse_errors_to_string errs =
  errs
  |> List.map (fun (err : Runtime_toml.parse_error) ->
    Printf.sprintf "%s: %s" err.path err.message)
  |> String.concat "; "
;;

let judged_orders (config : Runtime_schema.config) =
  let runtimes, _ = partition_bindings config config.bindings in
  Runtime_order_admission.judge config runtimes
;;

let called_by_jobs (config : Runtime_schema.config) =
  let runtimes, _ = partition_bindings config config.bindings in
  (* A job goes past an account at fault whether or not anything calls it, so
     the seats of Fusion are not asked for. *)
  let at_fault =
    runtime_ids_of_accounts
      (Runtime_account_admission.faults ~fusion_seats:(fun () -> []) config runtimes)
      runtimes
  in
  let (passed : Runtime_order_admission.passed) =
    Runtime_order_admission.pass_over config runtimes
    |> Result.value ~default:(Runtime_order_admission.nothing_passed config runtimes)
  in
  let called =
    runtime_ids (still_called passed runtimes)
    |> List.filter (fun id -> not (List.mem id at_fault))
  in
  List.map
    (fun (job : Runtime_schema.exact_output_lane_decl) ->
       ( Runtime_schema.exact_lane_key job.owner
       , List.filter (fun id -> List.mem id called) job.slot_ids ))
    passed.jobs
;;

(* The clients the jobs would start with no number to keep to. *)
let undeclared_seats ~runtimes jobs =
  List.filter (fun (job : Runtime_schema.exact_output_lane_decl) -> job.enabled) jobs
  |> exact_lane_cli_slot_seat_gaps ~runtimes
;;

(* A file on disk that cannot be read or parsed offers nothing to compare
   against, so every fault of the new text counts as added. A text says nothing
   of the names its orders had; who changed them does ([order_names]). *)
let judged_orders_on_disk ?order_names ~config_path () =
  match load_file_result config_path with
  | Error _ -> Runtime_order_admission.nothing
  | Ok text ->
    (match Runtime_toml.parse_string text with
     | Error _ -> Runtime_order_admission.nothing
     | Ok config ->
       let judged = judged_orders config in
       (match order_names with
        | None -> judged
        | Some names -> Runtime_order_admission.under_names names judged))
;;

let materialize_runtime_config_text ~config_path ?(called = config_path) ?order_names content =
  let* cfg =
    Runtime_toml.parse_string content
    |> Result.map_error (fun errs ->
      Printf.sprintf
        "runtime config parse failed (%s): %s"
        called
        (runtime_parse_errors_to_string errs))
  in
  materialize_config
    ~purpose:(Save { on_disk = judged_orders_on_disk ?order_names ~config_path })
    ~fusion_seats:(fusion_seats_of_text content)
    cfg
  |> Result.map_error (to_diagnostic_text ~config_path:called)
;;

let runtime_config_commit_order = ref Int64.zero
let runtime_config_commit_order_mu = Stdlib.Mutex.create ()

let committed_receipt ~observation ~durability ~exact_output_registry ~content =
  let order =
    (* Process-global publication order spans every runtime.toml authority.
       The file lock is path-scoped, so distinct config paths can commit on
       different domains and must synchronize this shared sequence here. *)
    Stdlib.Mutex.protect runtime_config_commit_order_mu (fun () ->
      runtime_config_commit_order := Int64.succ !runtime_config_commit_order;
      !runtime_config_commit_order)
  in
  { observation
  ; durability
  ; order = Config_commit_order order
  ; lock_warnings = []
  ; exact_output_registry
  ; ignored_legacy_keys = Runtime_toml.ignored_legacy_keys content
  }
;;

let with_runtime_config_lock_using observe path f =
  let lock_path = path ^ ".lock" in
  match observe ~lock_path f with
  | File_lock_eio.Lock_not_acquired error ->
    Error (File_lock_eio.durable_lock_error_to_string error)
  | File_lock_eio.Body_completed { value; release_error = None } ->
    Ok { value; warnings = [] }
  | File_lock_eio.Body_completed { value; release_error = Some error } ->
    Ok
      { value
      ; warnings =
          [ Config_lock_release_unconfirmed
              (File_lock_eio.durable_lock_error_to_string error)
          ]
      }
;;

let with_runtime_config_write_lock_using
    ?(require_resolved = Keeper_config_journal.require_resolved) observe path f =
  let* locked = with_runtime_config_lock_using observe path (fun () ->
    let* () = require_resolved ~runtime_config_path:path in
    Ok (f ())) in
  match locked.value with
  | Ok value -> Ok { value; warnings = locked.warnings }
  | Error detail ->
    let warnings = List.map (function Config_lock_release_unconfirmed warning -> warning)
      locked.warnings in
    Error (String.concat "; " (detail :: warnings))
;;

let with_runtime_config_write_lock path f =
  with_runtime_config_write_lock_using
    File_lock_eio.with_durable_lock_observed path f
;;

let attach_lock_warnings warnings receipt =
  { receipt with lock_warnings = receipt.lock_warnings @ warnings }
;;

let with_config_lock_observed ~runtime_config_path action =
  let* locked = with_runtime_config_write_lock runtime_config_path action in
  List.iter (function Config_lock_release_unconfirmed detail ->
    Log.Misc.warn "runtime activation lock release unconfirmed: %s" detail) locked.warnings;
  Ok locked
;;

let with_config_lock ~runtime_config_path action =
  let* locked = with_config_lock_observed ~runtime_config_path action in
  locked.value
;;

let with_manifest_config_lock ~runtime_config_path ~manifest_path action =
  match File_lock_eio.with_durable_lock_observed
          ~lock_path:(manifest_path ^ ".lock")
          (fun () -> with_config_lock ~runtime_config_path action) with
  | File_lock_eio.Lock_not_acquired error ->
    Error (File_lock_eio.durable_lock_error_to_string error)
  | File_lock_eio.Body_completed { value; release_error } ->
    Option.iter (fun error ->
      Log.Misc.warn "manifest activation lock release unconfirmed: %s"
        (File_lock_eio.durable_lock_error_to_string error)) release_error;
    value
;;

let runtime_config_atomic_failure
    ~replacement_visible
    ~observation
    ~exact_output_registry
    ~content
    (failure : Fs_compat.atomic_replace_failure)
  =
  if replacement_visible
  then
    let detail = Fs_compat.atomic_replace_failure_to_string failure in
    Ok
      (committed_receipt
         ~observation
         ~durability:(Durability_unconfirmed { detail })
         ~exact_output_registry
         ~content)
  else
    match failure.Fs_compat.exception_ with
    | Eio.Cancel.Cancelled _ ->
      Printexc.raise_with_backtrace failure.exception_ failure.backtrace
    | _ -> Error (Config_commit_write_failed failure)
;;

let runtime_config_write_outcome
    ~replace_file
    ~on_replacement_visible
    ~path
    content
    ()
  =
  match replace_file path content with
  | Ok () ->
    on_replacement_visible ();
    Runtime_exact_output_registry.Committed `Durable
  | Error (failure : Fs_compat.atomic_replace_failure) ->
    (match failure.stage with
     | Fs_compat.Before_rename ->
       Runtime_exact_output_registry.Not_committed failure
     | Fs_compat.After_rename ->
       on_replacement_visible ();
       Runtime_exact_output_registry.Committed (`Durability_unconfirmed failure))
;;

(* The runtime half of the save precondition: TOML parse, config
   materialization, and dispatch-cap validation, with no write and no
   [set_loaded]. [validate_save_text] adds the [fusion] half. *)
let parse_and_validate_config_text ~config_path ?(called = config_path) ?order_names content =
  let* () =
    match Skill_source_config.validate_text content with
    | Ok () -> Ok ()
    | Error diagnostics ->
      Error (Skill_source_config.rejection_message ~config_path:called diagnostics)
  in
  let* parsed = materialize_runtime_config_text ~config_path ~called ?order_names content in
  prepare_degraded_loaded ~config_path ~called parsed
;;

(* The [fusion] table as the grammar reads it, printed. Two files whose
   [fusion] tables print the same hold the same [fusion]. *)
let fusion_table_text toml =
  Option.map (fun table -> Otoml.Printer.to_string table) (Otoml.find_opt toml Fun.id [ fusion_table ])
;;

(* A save must not change [fusion] into a table Fusion cannot load: one bad
   save refuses every Fusion run until someone edits the file by hand. A save
   that leaves [fusion] as the file on disk has it is not judged on it, so a
   table that is already broken does not block a keeper purge or a credential
   save. A file on disk that cannot be read or parsed counts as having no
   [fusion], so any [fusion] in the new text is checked. *)
let validate_fusion_change ~config_path content =
  let* toml =
    Result.map_error
      (fun detail -> "runtime config parse failed: " ^ detail)
      (Otoml.Parser.from_string_result content)
  in
  let on_disk =
    match load_file_result config_path with
    | Error _ -> None
    | Ok text ->
      (match Otoml.Parser.from_string_result text with
       | Ok previous -> fusion_table_text previous
       | Error _ -> None)
  in
  if Option.equal String.equal on_disk (fusion_table_text toml)
  then Ok ()
  else (
    match Fusion_config.of_toml toml with
    | Ok _ -> Ok ()
    | Error errors ->
      Error
        ("fusion config invalid: "
         ^ String.concat "; " (List.map Fusion_config.config_error_message errors)))
;;

(* How a run fails at a seat on [route] under the config [validated], or
   [None] when the seat resolves. The same order as [resolve_assignment] and
   [Fusion_seat.resolve]: trimmed, a declared lane before a runtime, and a
   runtime the model catalog cannot serve -- dropped from [validated] -- is
   [Route_unavailable] rather than [Unknown_route]. The payloads are the ones
   a run records. A runtime [validated] goes without because nothing can call
   its account is still a name the file declares: the key is at fault and not
   the seat, and [validate_account_change] judges the key. *)
let fusion_seat_failure
    ((loaded : materialized_config), _, startup_degradation)
    route
  : Fusion_types.judge_failure option
  =
  let id = String.trim route in
  if Option.is_some (find_declared_lane loaded.lanes id)
     || List.exists
          (fun (runtime : t) -> String.equal runtime.id id)
          (loaded.runtimes @ loaded.unread)
  then None
  else (
    match
      Option.bind startup_degradation (fun (degradation : startup_degradation) ->
        List.find_opt
          (fun (missing : missing_catalog_model) -> String.equal missing.runtime_id id)
          degradation.report.missing_models)
    with
    | Some missing ->
      Some (Fusion_types.Route_unavailable (missing_catalog_model_to_string missing))
    | None -> Some (Fusion_types.Unknown_route route))
;;

(* The Fusion seats of [toml] that the config [validated] would not resolve,
   each with how a run would fail there. *)
let unresolved_fusion_seats validated toml =
  Result.map
    (List.filter_map (fun (preset, seat, route) ->
       Option.map
         (fun failure -> (preset, seat, route), failure)
         (fusion_seat_failure validated route)))
    (Fusion_config.seat_routes_of_toml toml)
;;

(* Two seats are the same seat when a run would read them the same: same
   preset, same kind, same trimmed route. *)
let same_seat (preset, seat, route) (preset', seat', route') =
  String.equal preset preset'
  && Fusion_policy.equal_seat_kind seat seat'
  && String.equal (String.trim route) (String.trim route')
;;

(* A save must not leave a Fusion seat on a route a run cannot resolve:
   every run of that preset would fail there, with [unknown_route] when no
   lane or runtime has the name and [route_unavailable] when it names a
   runtime the model catalog cannot serve. Seats are checked whether or not
   [fusion] is enabled, as the lane writers read them. Every writer meets the
   seats here -- the lane editor, the Fusion editor, the raw endpoint -- so
   removing [\[runtime.lanes.<id>\]] by hand is refused the same as through
   the lane editor.

   A seat that already did not resolve in the file on disk is not judged, the
   way [validate_fusion_change] leaves an unchanged [fusion] alone, so a broken
   seat does not block an unrelated save. Seats are matched by [same_seat],
   so re-spacing a broken route is not a new break. The file on disk is read
   only when the new text has a seat that does not resolve; a file that cannot
   be read or does not load counts as resolving nothing, so every such seat is
   judged.

   Seats that cannot be read (a value of the wrong TOML type) pass here, and
   that is not a gap: [Fusion_config.of_toml] reads every value the seat
   reader does, so [validate_fusion_change] has already refused such a
   [fusion] if this save changes it, and an unchanged one is the table on
   disk. *)
let validate_fusion_seats ~config_path ~validated content =
  let* toml =
    Result.map_error
      (fun detail -> "runtime config parse failed: " ^ detail)
      (Otoml.Parser.from_string_result content)
  in
  match unresolved_fusion_seats validated toml with
  | Error _ | Ok [] -> Ok ()
  | Ok unresolved ->
    let on_disk =
      match load_file_result config_path with
      | Error _ -> []
      | Ok text ->
        (match
           ( Otoml.Parser.from_string_result text
           , parse_and_validate_config_text ~config_path text )
         with
         | Ok previous_toml, Ok previous ->
           (match unresolved_fusion_seats previous previous_toml with
            | Ok seats -> List.map fst seats
            | Error _ -> [])
         | Error _, _ | _, Error _ -> [])
    in
    let newly =
      List.fold_left
        (fun found ((seat, _) as unresolved) ->
           if List.exists (same_seat seat) on_disk
              || List.exists (fun (seen, _) -> same_seat seat seen) found
           then found
           else found @ [ unresolved ])
        []
        unresolved
    in
    (match newly with
     | [] -> Ok ()
     | _ :: _ ->
       Error
         (Printf.sprintf
            "every Fusion seat, whether or not [fusion] is enabled, must name a \
             declared lane or a runtime the model catalog can serve; a run fails \
             at %s"
            (String.concat
               ", "
               (List.map
                  (fun ((preset, seat, route), failure) ->
                     Printf.sprintf
                       "%s, which names %S, with %s"
                       (route_reference_to_string (Fusion_seat { preset; seat }))
                       route
                       (Fusion_types.judge_failure_tag failure))
                  newly))))
;;

(* The save precondition, shared by the writer and the preview endpoint, so a
   [can_save] preview cannot diverge from what [commit_runtime_config_text]
   enforces. Boot does not come through here: it loads through
   [load_file], and a broken [fusion] must not stop every Keeper turn
   with it; Fusion reports its own section per call. *)
let exact_slot_body_deadline_gaps_of_validated
    ((loaded : materialized_config), exact_output_lane_decls, _)
  =
  exact_slot_body_deadline_gaps_of loaded.runtimes exact_output_lane_decls
;;

(* Rule 3 at save judges the change, as [validate_fusion_change] does: a gap
   the file on disk already has does not block a keeper assignment, a
   default-runtime change or a setup commit, because boot already keeps it as
   degraded and says so. Only a gap this text adds -- a (lane, slot,
   provider) the on-disk text does not have -- is refused, so an operator
   editing lanes is told before the write rather than after the next
   restart. A file on disk that cannot be read or does not validate offers
   nothing to compare against, so every gap in the new text counts as added,
   the same way [validate_fusion_change] judges a fusion table whose
   previous text it cannot read. *)
let validate_exact_slot_body_deadline_change ~config_path ~validated =
  let on_disk_gaps =
    match load_file_result config_path with
    | Error _ -> []
    | Ok text ->
      (match parse_and_validate_config_text ~config_path text with
       | Ok previous -> exact_slot_body_deadline_gaps_of_validated previous
       | Error _ -> [])
  in
  match
    List.filter
      (fun gap -> not (List.exists (same_exact_slot_body_deadline_gap gap) on_disk_gaps))
      (exact_slot_body_deadline_gaps_of_validated validated)
  with
  | [] -> Ok ()
  | added -> Error (Exact_slot_body_deadlines_absent added)
;;

type key_files =
  | Are_here
  | May_follow

(* A file on disk that cannot be read or parsed calls no account. *)
let account_faults_on_disk ~config_path () =
  match load_file_result config_path with
  | Error _ -> []
  | Ok text ->
    (match Runtime_toml.parse_string text with
     | Error _ -> []
     | Ok (config : Runtime_schema.config) ->
       let runtimes, _ = partition_bindings config config.bindings in
       Runtime_account_admission.faults
         ~fusion_seats:(fusion_seats_of_text text)
         config
         runtimes)
;;

(* An account at fault that the file on disk calls already is not this save's
   fault: the server goes past it before the save as after it. One the save
   turns on, or puts into an order for the first time, is. *)
let validate_account_change
    ~config_path
    ~key_files
    ~validated:((loaded : materialized_config), _, _)
  =
  let is_refused ({ fault; provider = _; called = _ } : Runtime_account_admission.at_fault) =
    match key_files, fault with
    | May_follow, Unread (Key_file Runtime_api_key_file.Key_missing) -> false
    | May_follow, (Unread (Key_file (Runtime_api_key_file.Key_unreadable _) | Home_config _) | Address _)
    | Are_here, (Unread _ | Address _) -> true
  in
  match
    Runtime_account_admission.added
      ~on_disk:(account_faults_on_disk ~config_path)
      (List.filter is_refused loaded.account_faults)
  with
  | [] -> Ok ()
  | _ :: _ as added ->
    Error (Accounts_unusable (List.map Runtime_account_admission.by_provider_id added))
;;

(* Two names on disk that differ only in case stay, and the server runs on both.
   A save adds no other. *)
let validate_name_change ~config_path ~validated:((loaded : materialized_config), _, _) =
  let on_disk () =
    match load_file_result config_path with
    | Error _ -> None
    | Ok text -> Runtime_toml.parse_string text |> Result.to_option
  in
  match Runtime_name_case.added ~on_disk loaded.source_config with
  | [] -> Ok ()
  | _ :: _ as added -> Error (Names_differ_only_in_case added)
;;

(* A line editor opens a [\[table\]] header where it finds none. When the
   file writes that table, or one above it, as an inline table or by dotted
   keys, the header defines the table a second time: TOML 1.0 forbids it and
   Otoml merges it, so the save would load here and fail every strict reader
   (#46981: [runtime = { ... }] and then [\[runtime.assignments\]]). Every
   writer of this file commits through here, so the text is judged once, as
   a strict reader would read it, before it replaces the file.

   The change is judged, as rule 3 above does: a declaration the file on
   disk already has is the operator's and does not block an unrelated save.
   A file on disk that cannot be read offers nothing to compare against, so
   every declaration in the new text counts as added. *)
let validate_table_redefinition_change ~config_path ~called content =
  let on_disk =
    match load_file_result config_path with
    | Error _ -> []
    | Ok text ->
      (match Toml_table_redefinition.violations text with
       | Ok found -> found
       | Error (_ : Toml_table_redefinition.unreadable) -> [])
  in
  match Toml_table_redefinition.violations content with
  | Error unreadable ->
    Error
      (Printf.sprintf
         "runtime config save refused (%s): %s"
         called
         (Toml_table_redefinition.unreadable_to_string unreadable))
  | Ok found ->
    (match
       List.filter
         (fun declared ->
            not (List.exists (Toml_table_redefinition.same_violation declared) on_disk))
         found
     with
     | [] -> Ok ()
     | added ->
       Error
         (Printf.sprintf
            "runtime config save refused (%s): %s"
            called
            (String.concat "; " (List.map Toml_table_redefinition.to_string added))))
;;

let validate_save_text ~config_path ?(called = config_path) ?order_names ?(key_files = Are_here) content =
  let* () = Keeper_runtime_config.validate_turn_timeouts content in
  let* validated = parse_and_validate_config_text ~config_path ~called ?order_names content in
  let* () = validate_table_redefinition_change ~config_path ~called content in
  let* () =
    (let* () = validate_name_change ~config_path ~validated in
     let* () = validate_account_change ~config_path ~key_files ~validated in
     validate_exact_slot_body_deadline_change ~config_path ~validated)
    |> Result.map_error (to_diagnostic_text ~config_path:called)
  in
  let* () = validate_fusion_change ~config_path content in
  let* () = validate_fusion_seats ~config_path ~validated content in
  Ok validated
;;

(* Rule 3 (#38779): each exact slot whose HTTP provider declares no
   [exact-body-timeout-s] is left out of its lane, one line per slot naming
   the lane, slot, provider and the key to add, and one line per lane that
   leaves empty. The same lists are in the startup degradation report. Boot
   logs it before publishing, so it is said even when publication fails; a
   config commit logs it after replacing or keeping the registry, because a
   save may keep a gap the file already had. *)
let exact_slot_deadline_gap_text gap =
  Printf.sprintf
    "slot left out until its provider declares a whole-request deadline: %s (connect-timeout-s ends at the response headers and does not bound the body)"
    (exact_slot_body_deadline_gap_to_string gap)
;;

let warn_exact_slot_degradation (degradation : exact_slot_degradation) =
  List.iter
    (fun gap -> Log.Server.warn "exact_output: %s" (exact_slot_deadline_gap_text gap))
    degradation.gaps;
  List.iter
    (fun lane_id ->
       Log.Server.warn
         "exact_output: lane %S is unavailable, with nobody to call: the providers of its slots declare no %s, its bindings are turned off, its steps cannot run, its accounts are at fault, or nobody of the default order it follows does this job"
         lane_id
         Runtime_schema.exact_body_timeout_s_key)
    degradation.emptied_lane_ids
;;

(* Why a publication goes without a lane slot. The boot report and the
   deployment preflight name a slot in the same words, from this one
   classification. *)
type rejected_exact_slot_cause =
  | Turned_off
      (** The id is one of the [turned_off_ids] the caller judged with: a
          binding its text turns off (§3.2 Q5), the operator's own choice, or
          one of a step or an account this server came up past, which the load
          has named. Named but not counted as config debt. *)
  | Left_out_for_deadline of exact_slot_body_deadline_gap
  | Model_reads_unstated of
      { runtime : t
      ; unstated : Runtime_exact_reads.t * Runtime_exact_reads.t list
      }
  | Diagnosed of Runtime_exact_output_registry.rejected_slot_diagnosis

let rejected_exact_slot_causes ~runtimes ~turned_off_ids ~gaps resolver_snapshot rejected_slots =
  (* A slot left out for rule 3 is rejected too, because its target was never
     handed to the resolver. Diagnosing it would call it a subscription CLI or
     a typo. A slot's binding and gaps are the ones the snapshot was built
     from: [runtimes] and [gaps] come with it, not from whatever table is
     loaded now. *)
  let runtime_of_slot slot_id =
    List.find_opt (fun (rt : t) -> String.equal rt.id slot_id) runtimes
  in
  let deadline_gap_of (slot : Runtime_exact_output_registry.rejected_slot) =
    List.find_opt
      (fun (gap : exact_slot_body_deadline_gap) ->
         String.equal (Runtime_schema.exact_lane_key gap.owner) slot.lane_id
         && String.equal gap.slot_id slot.slot_id)
      gaps
  in
  (* A slot whose binding names a model the catalog has no row for, under a
     provider it has a row for, is left out by the resolver ([Target_model])
     while runtime.toml leaves one of the five reads [Runtime_exact_reads]
     names unstated. The diagnosis would call it a binding that
     resolved to no catalog row; it is named with the keys to write instead. *)
  let model_row_missing =
    List.filter_map
      (fun (binding : Agent_core.Exact_output.rejected_target_binding) ->
         match binding.component with
         | Agent_core.Exact_output.Target_model -> Some binding.target_ref
         | Agent_core.Exact_output.Target_provider -> None)
      (Agent_core.Exact_output.resolver_rejected_target_bindings resolver_snapshot)
  in
  let unstated_reads_of (slot : Runtime_exact_output_registry.rejected_slot) =
    if List.mem slot.slot_id model_row_missing
    then
      Option.bind (runtime_of_slot slot.slot_id) (fun (rt : t) ->
        match Runtime_exact_reads.parse rt with
        | Ok (_ : Runtime_exact_reads.stated) -> None
        | Error unstated -> Some (Model_reads_unstated { runtime = rt; unstated }))
    else None
  in
  let configured_runtime slot_id =
    Option.map
      (fun (rt : t) ->
         rt.provider.Runtime_schema.id, rt.model.Runtime_schema.api_name)
      (runtime_of_slot slot_id)
  in
  List.map
    (fun (slot : Runtime_exact_output_registry.rejected_slot) ->
       match List.mem slot.slot_id turned_off_ids, deadline_gap_of slot with
       | true, (Some _ | None) -> slot, Turned_off
       | false, Some gap -> slot, Left_out_for_deadline gap
       | false, None ->
         (match unstated_reads_of slot with
          | Some cause -> slot, cause
          | None ->
            ( slot
            , Diagnosed
                (Runtime_exact_output_registry.diagnose_rejected_slot
                   resolver_snapshot
                   slot
                   ~configured_runtime) )))
    rejected_slots
;;

let rejected_exact_slot_text (slot : Runtime_exact_output_registry.rejected_slot) = function
  | Turned_off ->
    Printf.sprintf
      "lane %S walks without slot %d (%S): its binding or provider says enabled = false, its step cannot run, or its account is at fault"
      slot.lane_id
      slot.position
      slot.slot_id
  | Left_out_for_deadline gap -> exact_slot_deadline_gap_text gap
  | Model_reads_unstated { runtime = rt; unstated = first, rest } ->
    Printf.sprintf
      "lane %S slot %d (%S) ignored because model %S has no AGENT_CORE catalog row under provider %S and runtime.toml model %S states no %s; a provider preset does not stand in for the window, effort ladder, JSON mode, native schema or output ceiling of a model it has no row for, so write each one"
      slot.lane_id
      slot.position
      slot.slot_id
      rt.model.Runtime_schema.api_name
      rt.provider.Runtime_schema.id
      rt.model.Runtime_schema.id
      (String.concat ", " (List.map Runtime_exact_reads.key (first :: rest)))
  | Diagnosed Runtime_exact_output_registry.Declared_target_binding_rejected ->
    Printf.sprintf
      "lane %S slot %d (%S) ignored because the binding it names resolved to no AGENT_CORE catalog row; an endpoint the install wizard created can never match one, so name the catalog row its provider speaks as with %s, point the slot at a binding the catalog knows, or add the row"
      slot.lane_id
      slot.position
      slot.slot_id
      Runtime_schema.catalog_provider_key
  | Diagnosed (Runtime_exact_output_registry.Configured_runtime_only { provider_id; api_name })
    when String.equal slot.lane_id (Standalone_lane.to_id Standalone_lane.Verifier) ->
    (* verifier_exact admits slots here, and judgement then admits each
       id as a configured direct runtime
       (verifier_exact_slot_admission) and dispatches that id
       alone, so its ids must exist in both registries; #32653 measured
       the catalog-id form failing at dispatch 27 times on 2026-08-29. *)
    Printf.sprintf
      "lane %S slot %d (%S) names a binding (provider %S, api-name %S) that is not an exact-output target; this lane dispatches by runtime id, so an HTTP slot must resolve as both a runtime and a target; give the catalog a target for model %S"
      slot.lane_id
      slot.position
      slot.slot_id
      provider_id
      api_name
      api_name
  | Diagnosed (Runtime_exact_output_registry.Configured_runtime_only { provider_id; api_name }) ->
    Printf.sprintf
      "lane %S slot %d (%S) names a binding (provider %S, api-name %S) that is not an exact-output target; this lane dispatches by admitted target, so name a catalog target for model %S"
      slot.lane_id
      slot.position
      slot.slot_id
      provider_id
      api_name
      api_name
  | Diagnosed Runtime_exact_output_registry.Unknown_to_both_registries ->
    Printf.sprintf
      "lane %S slot %d (%S) ignored because neither a binding nor a catalog target carries that id; it was removed or the id is mistyped"
      slot.lane_id
      slot.position
      slot.slot_id
;;

let rejected_exact_slot_refusals ~runtimes ~turned_off_ids ~gaps resolver_snapshot rejected_slots =
  List.filter_map
    (fun (slot, cause) ->
       match cause with
       | Turned_off -> None
       | Left_out_for_deadline _ | Model_reads_unstated _ | Diagnosed _ ->
         Some (rejected_exact_slot_text slot cause))
    (rejected_exact_slot_causes ~runtimes ~turned_off_ids ~gaps resolver_snapshot rejected_slots)
;;

let warn_rejected_exact_output_slots ~runtimes ~turned_off_ids ~gaps registry =
  let causes =
    rejected_exact_slot_causes
      ~runtimes
      ~turned_off_ids
      ~gaps
      (Runtime_exact_output_registry.resolver_snapshot registry)
      (Runtime_exact_output_registry.rejected_slots registry)
  in
  List.iter
    (fun (slot, cause) ->
       match cause with
       | Left_out_for_deadline (_ : exact_slot_body_deadline_gap) ->
         (* Already named, one WARN per slot, by [warn_exact_slot_degradation];
            counted in the summary. *)
         ()
       | Turned_off | Model_reads_unstated _ | Diagnosed _ ->
         Log.Server.warn "exact_output: %s" (rejected_exact_slot_text slot cause))
    causes;
  (* One consolidated line at ERROR, because per-slot WARNs read as
     tolerable degradation and get discounted: four lanes carried retired
     targets for days on 2026-08-28 while the warnings repeated unread. The
     count per cause and the lane list make the standing config debt visible
     once per publish. A turned-off slot is the operator's own choice, not
     debt, so it is named above and not counted here. *)
  let debt =
    List.filter
      (fun (_, cause) ->
         match cause with
         | Turned_off -> false
         | Left_out_for_deadline _ | Model_reads_unstated _ | Diagnosed _ -> true)
      causes
  in
  (match debt with
   | [] -> ()
   | debt ->
     let lanes =
       debt
       |> List.map (fun ((slot : Runtime_exact_output_registry.rejected_slot), _) ->
              slot.lane_id)
       |> List.sort_uniq String.compare
     in
     let count predicate =
       List.length (List.filter (fun (_, cause) -> predicate cause) debt)
     in
     Log.Server.error
       "exact_output: %d slot(s) ignored across %d lane(s) (%s): %d naming no enabled binding, %d naming a binding that does no exact output, %d whose binding resolved to no catalog row, %d whose model has no catalog row and leaves an exact read unstated, %d whose provider declares no %s — fix runtime.toml"
       (List.length debt)
       (List.length lanes)
       (String.concat ", " lanes)
       (count (function
          | Diagnosed Runtime_exact_output_registry.Unknown_to_both_registries -> true
          | Diagnosed
              ( Runtime_exact_output_registry.Configured_runtime_only _
              | Runtime_exact_output_registry.Declared_target_binding_rejected )
          | Turned_off | Left_out_for_deadline _ | Model_reads_unstated _ -> false))
       (count (function
          | Diagnosed (Runtime_exact_output_registry.Configured_runtime_only _) -> true
          | Diagnosed
              ( Runtime_exact_output_registry.Unknown_to_both_registries
              | Runtime_exact_output_registry.Declared_target_binding_rejected )
          | Turned_off | Left_out_for_deadline _ | Model_reads_unstated _ -> false))
       (count (function
          | Diagnosed Runtime_exact_output_registry.Declared_target_binding_rejected -> true
          | Diagnosed
              ( Runtime_exact_output_registry.Unknown_to_both_registries
              | Runtime_exact_output_registry.Configured_runtime_only _ )
          | Turned_off | Left_out_for_deadline _ | Model_reads_unstated _ -> false))
       (count (function
          | Model_reads_unstated _ -> true
          | Turned_off | Left_out_for_deadline _ | Diagnosed _ -> false))
       (count (function
          | Left_out_for_deadline _ -> true
          | Turned_off | Model_reads_unstated _ | Diagnosed _ -> false))
       Runtime_schema.exact_body_timeout_s_key)
;;

(* Publication carries [verifier_exact] cli ids verbatim, because only
   [Runtime] holds the runtime table that answers whether an official client
   can judge. A slot that cannot leaves the lane shorter than its declaration
   instead of failing it (#37179), so the boot report has to name it or the
   lane reads as configured. *)
let report_verifier_exact_lane_admission () =
  match verifier_exact_lane_resolution () with
  | Error detail ->
    (* [verifier_exact] is not a mandatory lane, so an unconfigured one is a
       supported shape; completion review reports the same sentence when it
       refuses admission. *)
    Log.Server.info
      "exact_output: lane %S cannot judge: %s"
      (Standalone_lane.to_id Standalone_lane.Verifier)
      detail
  | Ok (lane : verifier_exact_lane_slots) ->
    List.iter
      (fun (rejection : verifier_slot_rejection) ->
         Log.Server.warn
           "exact_output: lane %S %s; the lane runs its remaining slots without it"
           (Standalone_lane.to_id Standalone_lane.Verifier)
           (verifier_slot_rejection_to_string rejection))
      lane.slot_rejections;
    (match lane.admitted_slots with
     | [] ->
       Log.Server.error
         "exact_output: lane %S can judge through none of its %d declared slot(s); completion review refuses admission until runtime.toml names a slot it can judge"
         (Standalone_lane.to_id Standalone_lane.Verifier)
         (List.length lane.slot_rejections)
     | _ :: _ -> ())
;;

let warn_rejected_exact_output_bindings registry =
  List.iter
    (fun (binding : Agent_core.Exact_output.rejected_target_binding) ->
       Log.Server.warn
         "exact_output: target %S excluded from the frozen resolver because its %s binding is missing; lane admission will decide whether required targets remain"
         binding.target_ref
         (Runtime_exact_output_registry.binding_component_to_string binding.component))
    (Runtime_exact_output_registry.rejected_target_bindings registry)
;;

let warn_lane_without_a_target registry ~(lane : exact_lane) ~feature =
  let lane_id = Standalone_lane.to_id lane in
  match Runtime_exact_output_registry.resolve_lane registry ~lane_id with
  | Ok { slots = _ :: _ } -> ()
  | Ok { slots = [] }
  | Error (Runtime_exact_output_registry.No_admitted_lane_slots _) ->
    Log.Server.warn
      "exact_output: %s is degraded because lane %S has no admitted target in the frozen catalog"
      feature
      lane_id
  | Error (Runtime_exact_output_registry.Exact_lane_off _) ->
    Log.Server.info "exact_output: lane %S is off; its candidate configuration is retained" lane_id
  | Error (Runtime_exact_output_registry.Exact_lane_unconfigured _) ->
    Log.Server.warn
      "exact_output: %s is degraded until [runtime.exact_output_lanes.%s] is configured with AGENT_CORE target refs"
      feature
      lane_id
;;

(* What boot logs after it publishes a registry, logged again after every
   config commit that replaces it, so a saved slot the new registry drops is
   named where an operator reads the boot report. [runtimes] and [gaps] are
   the ones the registry was built from. *)
let report_exact_output_registry ~runtimes ~turned_off_ids ~gaps registry =
  warn_rejected_exact_output_bindings registry;
  warn_rejected_exact_output_slots ~runtimes ~turned_off_ids ~gaps registry;
  report_verifier_exact_lane_admission ();
  warn_lane_without_a_target registry ~lane:Librarian ~feature:"librarian";
  warn_lane_without_a_target registry ~lane:Verifier ~feature:"completion authority";
  warn_lane_without_a_target registry ~lane:Board_attention ~feature:"Board attention";
  warn_lane_without_a_target registry ~lane:Hitl_auto_judge ~feature:"HITL auto judge"
;;

(* How a config commit meets the exact-output registry. *)
type exact_output_commit_plan =
  | Commit_without_registry
  | Commit_with_registry of
      { prepared : Runtime_exact_output_registry.prepared_replacement
      ; application : exact_output_registry_application
      ; gaps : exact_slot_body_deadline_gap list
      }

let prepare_exact_output_replacement ~runtimes ~turned_off_ids ~lanes =
  let ( let* ) = Result.bind in
  let* catalog =
    match exact_output_resolver_catalog ~turned_off_ids ~exact_output_lane_decls:lanes runtimes with
    | Ok catalog -> Ok catalog
    | Error refusal ->
      (* No slot can be built, so there is no replacement. A process with no
         registry has nothing to replace either, and says that first, as
         [prepare_replacement] does. *)
      (match Runtime_exact_output_registry.current () with
       | Ok (_ : Runtime_exact_output_registry.t) ->
         Error (Runtime_exact_output_registry.Targets_refused refusal)
       | Error error -> Error error)
  in
  Runtime_exact_output_registry.prepare_replacement
    ~runtime_observations:(exact_output_runtime_observations runtimes)
    ~cli_runtime_ids:catalog.catalog_cli_runtime_ids
    ~lanes
    ~excused_lane_ids:catalog.catalog_exact_slots.emptied_lane_ids
    ~load_resolver_snapshot:(fun () ->
      load_exact_output_resolver_snapshot catalog.catalog_input)
  |> Result.map (fun prepared ->
    prepared, catalog.catalog_exact_slots.gaps)
;;

(* Whether the text on disk -- the one this commit replaces -- rebuilds the
   registry. A file that cannot be read or does not load rebuilds nothing. *)
let on_disk_text_rebuilds_exact_output_registry ~config_path =
  match load_file_result config_path with
  | Error (_ : string) -> false
  | Ok text ->
    (match parse_and_validate_config_text ~config_path text with
     | Error (_ : string) -> false
     | Ok ((loaded : materialized_config), lanes, _) ->
       Result.is_ok
         (prepare_exact_output_replacement
            ~runtimes:loaded.runtimes ~turned_off_ids:loaded.turned_off_ids ~lanes))
;;

(* The registry is rebuilt from the runtimes the committed text loads, the
   same derivation boot publishes from, so a saved binding reaches exact
   requests with the write rather than at the next restart (#38779).

   A text the registry cannot be rebuilt from is refused only when the text it
   replaces can be: then the fault is this text's. When the file on disk
   cannot be rebuilt either -- a hand-edited binding the resolver refuses --
   the fault predates this commit, and
   refusing would stop every keeper assignment and credential save until
   someone edits the file by hand, the way [validate_fusion_change] leaves a
   broken [fusion] alone. That commit goes through and keeps the published
   registry, and the receipt says it was kept and why. Pure: the preview runs
   it as well. *)
let plan_exact_output_commit ~config_path ~runtimes ~turned_off_ids ~lanes =
  match prepare_exact_output_replacement ~runtimes ~turned_off_ids ~lanes with
  | Error Runtime_exact_output_registry.Registry_not_published ->
    Ok Commit_without_registry
  | Ok (prepared, gaps) ->
    let application =
      match Runtime_exact_output_registry.replacement_outcome prepared with
      | Runtime_exact_output_registry.Registry_replaced -> Exact_output_registry_replaced
      | Runtime_exact_output_registry.Registry_unpublished ->
        Exact_output_registry_unpublished { reason = None }
    in
    Ok (Commit_with_registry { prepared; application; gaps })
  | Error
      (( Runtime_exact_output_registry.Publication_busy
       | Runtime_exact_output_registry.Replacement_base_changed
       | Runtime_exact_output_registry.Duplicate_lane_id _
       | Runtime_exact_output_registry.Empty_lane _
       | Runtime_exact_output_registry.Blank_lane_slot _
       | Runtime_exact_output_registry.Duplicate_lane_slot _
       | Runtime_exact_output_registry.Invalid_lane_slot _
       | Runtime_exact_output_registry.Lane_thinking_not_encodable _
       | Runtime_exact_output_registry.Required_lane_unavailable _
       | Runtime_exact_output_registry.Required_lane_disabled _
       | Runtime_exact_output_registry.Resolver_snapshot_rejected _
       | Runtime_exact_output_registry.Targets_refused _ ) as reason) ->
    if on_disk_text_rebuilds_exact_output_registry ~config_path
    then
      Error
        ("exact-output registry replacement rejected: "
         ^ Runtime_exact_output_registry.publication_error_to_string reason)
    else (
      let cli_observations = binding_observations ~include_http:false runtimes in
      match Runtime_exact_output_registry.prepare_retention ~cli_observations () with
      | None -> Ok Commit_without_registry
      | Some prepared ->
        Ok (Commit_with_registry
              { prepared; application = Exact_output_registry_kept { reason }; gaps = [] }))
;;

let exact_output_registry_application_to_string = function
  | Exact_output_registry_replaced -> "replaced; targets are the runtime bindings"
  | Exact_output_registry_unpublished { reason = Some reason } ->
    "unpublished; the internal jobs do not run: " ^ reason
  | Exact_output_registry_unpublished { reason = None } ->
    "unpublished; there is no internal job to run"
  | Exact_output_registry_kept { reason } ->
    "kept as published; neither this text nor the file it replaced rebuilds it, \
     so the file on disk publishes no registry at the next boot: "
    ^ Runtime_exact_output_registry.publication_error_to_string reason
;;

(* After a commit that replaced the registry: what the committed text leaves
   out under rule 3 ([exact_slot_degradation], just recorded by
   [set_loaded]), then what the registry built from the committed text's
   [runtimes] leaves out. A kept registry is reported by
   [report_kept_registry] instead. *)
let report_published_after_commit ~path ~runtimes ~turned_off_ids =
  let degradation = exact_slot_degradation () in
  warn_exact_slot_degradation degradation;
  match Runtime_exact_output_registry.current () with
  | Ok registry ->
    report_exact_output_registry ~runtimes ~turned_off_ids ~gaps:degradation.gaps registry
  | Error error ->
    Log.Misc.warn
      "exact_output: registry after committing %s cannot be reported: %s"
      path
      (Runtime_exact_output_registry.publication_error_to_string error)
;;

(* The registry a kept commit leaves serving was built from an earlier text,
   so its rejected slots are listed, not diagnosed: the diagnosis reads the
   committed text's runtimes and gaps, which that registry was not built
   from. *)
let report_kept_registry ~path =
  warn_exact_slot_degradation (exact_slot_degradation ());
  match Runtime_exact_output_registry.current () with
  | Ok registry ->
    let rejected = Runtime_exact_output_registry.rejected_slots registry in
    Log.Misc.warn
      "exact_output: the kept registry, built from a text earlier than %s, leaves out %d slot(s)%s; they are not diagnosed against the committed text"
      path
      (List.length rejected)
      (match rejected with
       | [] -> ""
       | _ :: _ ->
         " ("
         ^ String.concat
             ", "
             (List.map
                (fun (slot : Runtime_exact_output_registry.rejected_slot) ->
                   slot.lane_id ^ "/" ^ slot.slot_id)
                rejected)
         ^ ")")
  | Error error ->
    Log.Misc.warn
      "exact_output: the kept registry after committing %s cannot be reported: %s"
      path
      (Runtime_exact_output_registry.publication_error_to_string error)
;;

let report_exact_output_commit ~path ~runtimes ~turned_off_ids application =
  match application with
  | Exact_output_registry_replaced ->
    report_published_after_commit ~path ~runtimes ~turned_off_ids
  | Exact_output_registry_unpublished _ ->
    (* A server that cannot build one has warned why, and processes that never
       publish one (the TUI) commit too. *)
    Log.Misc.info
      "exact_output: %s committed; registry %s"
      path
      (exact_output_registry_application_to_string application)
  | Exact_output_registry_kept _ ->
    Log.Misc.warn
      "exact_output: %s committed; registry %s"
      path
      (exact_output_registry_application_to_string application);
    report_kept_registry ~path
;;

(* What the exact-output reports are about: the published registry's rejected
   slots and bindings, the loaded text's gaps and emptied lanes, and the stale
   reason. A commit logs the reports only when this changed, so a keeper
   assignment save does not repeat the whole per-slot report. *)
let exact_output_report_view () =
  let registry =
    match Runtime_exact_output_registry.current () with
    | Ok registry ->
      Some
        ( List.sort
            compare
            (List.map
               (fun (slot : Runtime_exact_output_registry.rejected_slot) ->
                  slot.lane_id, slot.slot_id)
               (Runtime_exact_output_registry.rejected_slots registry))
        , List.sort
            String.compare
            (List.map
               (fun (binding : Agent_core.Exact_output.rejected_target_binding) ->
                  binding.target_ref)
               (Runtime_exact_output_registry.rejected_target_bindings registry)) )
    | Error (_ : Runtime_exact_output_registry.publication_error) -> None
  in
  let degradation = exact_slot_degradation () in
  ( registry
  , List.sort
      compare
      (List.map
         (fun (gap : exact_slot_body_deadline_gap) ->
            Runtime_schema.exact_lane_key gap.owner, gap.slot_id, gap.provider_id)
         degradation.gaps)
  , List.sort String.compare degradation.emptied_lane_ids
  , Option.map
      (fun (stale : exact_output_registry_stale) -> stale.stale_reason)
      (exact_output_registry_stale ()) )
;;

(* After a commit's write is visible: record whether the registry now serving
   is stale, then report when anything the reports are about changed. A kept
   registry stays stale since the first commit that kept it. [runtimes] are
   the committed text's, which a replaced registry was built from. *)
let record_exact_output_commit ~path ~runtimes ~turned_off_ids ~previous_view (receipt : config_commit_receipt) =
  let application = receipt.exact_output_registry in
  Atomic.set
    exact_output_registry_stale_ref
    (match application with
     | Exact_output_registry_kept { reason } ->
       let stale_since_commit =
         match exact_output_registry_stale () with
         | Some previous -> previous.stale_since_commit
         | None -> receipt.order
       in
       Some { stale_reason = reason; stale_since_commit }
     | Exact_output_registry_replaced | Exact_output_registry_unpublished _ -> None);
  if exact_output_report_view () <> previous_view
  then report_exact_output_commit ~path ~runtimes ~turned_off_ids application
  else
    Log.Misc.debug
      "exact_output: %s committed; registry %s; nothing it leaves out changed"
      path
      (exact_output_registry_application_to_string application);
  receipt
;;

type first_registry =
  { left_out :
      runtimes:t list
      -> turned_off_ids:string list
      -> lanes:Runtime_schema.exact_output_lane_decl list
      -> (string list, string) result
  ; publish : unit -> (unit, string) result
  }

let first_registry : first_registry option Atomic.t = Atomic.make None
let install_first_registry registry = Atomic.set first_registry (Some registry)

let config_commit_observer : (runtime_config_path:string -> unit) Atomic.t =
  Atomic.make (fun ~runtime_config_path:_ -> ())

let extra_config_commit_observers : (runtime_config_path:string -> unit) list Atomic.t =
  Atomic.make []

let install_config_commit_observer observer = Atomic.set config_commit_observer observer

let add_config_commit_observer observer =
  let rec loop () =
    let current = Atomic.get extra_config_commit_observers in
    if not (Atomic.compare_and_set extra_config_commit_observers current (observer :: current))
    then loop ()
  in
  loop ()
;;

let notify_config_commit_observers ~runtime_config_path =
  let run observer =
    try observer ~runtime_config_path with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
      Log.Server.warn
        "runtime config commit observer failed: %s"
        (Printexc.to_string exn)
  in
  run (Atomic.get config_commit_observer);
  List.iter run (Atomic.get extra_config_commit_observers)
;;

let commit_config_text_locked_attempt
    ?catalog
    ?(replace_file = Fs_compat.save_file_atomic_strict_staged)
    ?called
    ?order_names
    ?key_files
    ~runtime_config_path:path
    content
  =
  let check_catalog () =
    match catalog with
    | Some captured when not (Llm_provider.Catalog_snapshot.is_current captured) ->
      Error (Config_commit_refused "The model catalog changed during the edit. Read it again.")
    | None | Some _ -> Ok ()
  in
  let* () = check_catalog () in
  let observation = config_observation ~path content in
  let* (loaded : materialized_config), exact_output_lanes, startup_degradation =
    validate_save_text ~config_path:path ?called ?order_names ?key_files content
    |> Result.map_error (fun detail -> Config_commit_refused detail)
  in
  let previous_view = exact_output_report_view () in
  (* Every branch below that leaves the new text visible ends here, with the
     registry settled. What waits for models reads that registry, so the wait
     ends last. *)
  let committed receipt =
    let receipt =
      record_exact_output_commit
        ~path ~runtimes:loaded.runtimes ~turned_off_ids:loaded.turned_off_ids ~previous_view receipt
    in
    if Runtime_startup_state.requires_setup () then Runtime_startup_state.set Available;
    receipt
  in
  (* Every branch below that leaves the new text visible calls this, a
     failure after the rename included. The text is on disk before the
     catalogue is published, so it is noted first: a raise from [set_loaded]
     cannot leave a visible text unannounced. *)
  let publish_runtimes () =
    note_config_text_visible ();
    set_loaded
      ?startup_degradation
      ~observation
      ~exact_output_lane_decls:exact_output_lanes
      loaded
  in
  let* plan =
    plan_exact_output_commit
      ~config_path:path
      ~runtimes:loaded.runtimes
      ~turned_off_ids:loaded.turned_off_ids
      ~lanes:exact_output_lanes
    |> Result.map_error (fun detail -> Config_commit_refused detail)
  in
  (* Validation can yield for credential or file I/O. Treat the last
     freshness check before committing the prepared values as the decision
     point. A later publication belongs to the next edit. *)
  let* () = check_catalog () in
  match plan with
  | Commit_without_registry ->
    let publish () =
      publish_runtimes ();
      match Atomic.get first_registry with
      | None -> Exact_output_registry_unpublished { reason = None }
      | Some first ->
        (match first.publish () with
         | Ok () -> Exact_output_registry_replaced
         | Error reason -> Exact_output_registry_unpublished { reason = Some reason })
    in
    (match replace_file path content with
     | Ok () ->
       let exact_output_registry = publish () in
       Ok
         (committed
            (committed_receipt ~observation ~durability:Durable ~exact_output_registry ~content))
     | Error (failure : Fs_compat.atomic_replace_failure) ->
       (match failure.stage with
        | Fs_compat.Before_rename ->
          runtime_config_atomic_failure
            ~replacement_visible:false
            ~observation
            ~exact_output_registry:(Exact_output_registry_unpublished { reason = None })
            ~content
            failure
        | Fs_compat.After_rename ->
          let exact_output_registry = publish () in
          runtime_config_atomic_failure
            ~replacement_visible:true
            ~observation
            ~exact_output_registry
            ~content
            failure
          |> Result.map committed))
  | Commit_with_registry { prepared = prepared_replacement; application = exact_output_registry; _ } ->
    (match
       Runtime_exact_output_registry.transact_replacement
         prepared_replacement
         ~apply_write:
           (runtime_config_write_outcome
              ~replace_file
              ~on_replacement_visible:publish_runtimes
              ~path
              content)
     with
     | Error error ->
       Error
         (Config_commit_refused ("exact-output registry replacement reservation rejected: "
          ^ Runtime_exact_output_registry.publication_error_to_string error))
     | Ok (Runtime_exact_output_registry.Not_committed failure) ->
       runtime_config_atomic_failure
         ~replacement_visible:false
         ~observation
         ~exact_output_registry
         ~content
         failure
     | Ok (Runtime_exact_output_registry.Committed `Durable) ->
       Ok
         (committed
            (committed_receipt ~observation ~durability:Durable ~exact_output_registry ~content))
     | Ok
         (Runtime_exact_output_registry.Committed
           (`Durability_unconfirmed failure)) ->
       runtime_config_atomic_failure
         ~replacement_visible:true
         ~observation
         ~exact_output_registry
         ~content
         failure
       |> Result.map committed)
;;


(* A failed commit can still have replaced the file (an atomic rename that
   lands before a later stage fails), so every attempt is reported. *)
let commit_checked_text_locked
    ?catalog
    ?replace_file
    ?called
    ?order_names
    ?key_files
    ~runtime_config_path
    content
  =
  Fun.protect
    ~finally:(fun () ->
      forget_config_observation_cache runtime_config_path;
      notify_config_commit_observers ~runtime_config_path)
    (fun () ->
      commit_config_text_locked_attempt
        ?catalog
        ?replace_file
        ?called
        ?order_names
        ?key_files
        ~runtime_config_path
        content)
;;

let commit_config_text_locked ?replace_file ~runtime_config_path content =
  commit_checked_text_locked ?replace_file ~runtime_config_path content
;;

let commit_runtime_config_text ?catalog ?replace_file ?key_files ~path content =
  commit_checked_text_locked ?catalog ?replace_file ?key_files ~runtime_config_path:path content
  |> Result.map_error (function
      | Config_commit_refused detail -> detail
      | Config_commit_write_failed failure -> Fs_compat.atomic_replace_failure_to_string failure)
;;

let save_config_text_with_replace_file
    ?runtime_config_path
    ~replace_file
    content
  =
  let* path = runtime_config_path_result ?runtime_config_path () in
  let* locked =
    with_runtime_config_write_lock path (fun () ->
      commit_runtime_config_text ~replace_file ~path content)
  in
  let* receipt = locked.value in
  Ok (attach_lock_warnings locked.warnings receipt)
;;

let save_config_text ?runtime_config_path content =
  save_config_text_with_replace_file
    ?runtime_config_path
    ~replace_file:Fs_compat.save_file_atomic_strict_staged
    content
;;

let save_config_text_if_current
    ?runtime_config_path
    ?key_files
    ~expected_source_path
    ~expected_source_revision
    content
  =
  let failed detail = Config_edit_failed detail in
  let* () =
    if String_util.is_lowercase_sha256_hex expected_source_revision then Ok ()
    else Error (failed "expected_source_revision must be lowercase SHA-256 hex")
  in
  let* () = if expected_source_path <> "" && not (String.contains expected_source_path '\000') then Ok ()
    else Error (failed "expected_source_path must be a nonempty path without NUL") in
  let* path = runtime_config_path_result ?runtime_config_path () |> Result.map_error failed in
  let* locked =
    with_runtime_config_lock_using File_lock_eio.with_durable_lock_observed path
      (fun () ->
        let* current_text = load_file_result path |> Result.map_error failed in
        let current = config_observation ~path current_text in
        if not (String.equal expected_source_path current.path)
           || not (String.equal expected_source_revision
                  (config_source_revision_to_string current.source_revision))
        then Error (Config_source_conflict current)
        else
          let* () =
            Keeper_config_journal.require_resolved ~runtime_config_path:path
            |> Result.map_error failed
          in
          commit_runtime_config_text ?key_files ~path content |> Result.map_error failed)
    |> Result.map_error failed
  in
  match locked.value with
  | Ok receipt -> Ok (attach_lock_warnings locked.warnings receipt)
  | Error error ->
    List.iter
      (function Config_lock_release_unconfirmed detail ->
        Log.Misc.warn "runtime source edit lock release unconfirmed: %s" detail)
      locked.warnings;
    Error error
;;

(* The read-modify-write form of [save_config_text]. A caller that loads the
   file itself and then hands the edited text to [save_config_text] loses any
   write that landed in between, because only the write is inside the lock.
   Here the load, the edit and the commit are all inside it. Different
   processes edit different tables of this one file -- the server writes
   keeper assignments and lanes, the TUI writes the reader's [\[tui\]] keys --
   so that gap is reachable rather than theoretical. *)
let edit_config_text ?runtime_config_path edit =
  let* path = runtime_config_path_result ?runtime_config_path () in
  let* locked =
    with_runtime_config_write_lock path (fun () ->
      let* content = load_file_result path in
      let catalog = Llm_provider.Catalog_snapshot.observe () in
      commit_runtime_config_text ~catalog ~path (edit content))
  in
  let* receipt = locked.value in
  Ok (attach_lock_warnings locked.warnings receipt)
;;

type config_edit =
  | Config_text_unchanged of
      { observation : config_observation
      ; lock_warnings : config_lock_warning list
      }
  | Config_text_committed of config_commit_receipt

let edit_config_text_if_changed ?runtime_config_path edit =
  let* path = runtime_config_path_result ?runtime_config_path () in
  let* locked =
    with_runtime_config_write_lock path (fun () ->
      let* content = load_file_result path in
      let catalog = Llm_provider.Catalog_snapshot.observe () in
      let* edited = edit content in
      if String.equal edited content
      then Ok (`Unchanged (config_observation ~path content))
      else
        Result.map (fun receipt -> `Committed receipt) (commit_runtime_config_text ~catalog ~path edited))
  in
  let* outcome = locked.value in
  match outcome with
  | `Unchanged observation ->
    Ok (Config_text_unchanged { observation; lock_warnings = locked.warnings })
  | `Committed receipt -> Ok (Config_text_committed (attach_lock_warnings locked.warnings receipt))
;;

let prepare_config_text ?runtime_config_path ?called ?order_names ?key_files content =
  let* path = runtime_config_path_result ?runtime_config_path () in
  let* (loaded : materialized_config), exact_output_lanes, _ =
    validate_save_text ~config_path:path ?called ?order_names ?key_files content
  in
  let* plan =
    plan_exact_output_commit
      ~config_path:path
      ~runtimes:loaded.runtimes
      ~turned_off_ids:loaded.turned_off_ids
      ~lanes:exact_output_lanes
  in
  Ok (loaded, exact_output_lanes, plan)
;;

let validate_config_text ?runtime_config_path ?called ?key_files content =
  prepare_config_text ?runtime_config_path ?called ?key_files content
  |> Result.map (fun _ -> ())
;;

(* What the file says and the running registry does not follow. *)
let unapplied_exact_lanes = function
  | Exact_output_registry_replaced | Exact_output_registry_unpublished { reason = None } -> []
  | Exact_output_registry_unpublished { reason = Some reason } ->
    [ "The internal jobs do not run yet: " ^ reason ]
  | Exact_output_registry_kept _ as application ->
    [ "Exact-output registry " ^ exact_output_registry_application_to_string application ]
;;

(* The preview judges the edited text alone: its runtimes, gaps and
   turned-off bindings, not the loaded file's. *)
let preview_config_text ?runtime_config_path content =
  let* (loaded : materialized_config), lanes, plan =
    prepare_config_text ?runtime_config_path content
  in
  let warnings =
    match plan with
    | Commit_with_registry { prepared; application = Exact_output_registry_replaced; gaps } ->
      (match Runtime_exact_output_registry.replacement_candidate prepared with
       | None -> []
       | Some registry ->
         rejected_exact_slot_refusals
           ~runtimes:loaded.runtimes
           ~turned_off_ids:loaded.turned_off_ids
           ~gaps
           (Runtime_exact_output_registry.resolver_snapshot registry)
           (Runtime_exact_output_registry.rejected_slots registry))
    | Commit_with_registry
        { application = (Exact_output_registry_kept _ | Exact_output_registry_unpublished _) as application
        ; _
        } -> unapplied_exact_lanes application
    | Commit_without_registry ->
      (match Atomic.get first_registry with
       | None -> []
       | Some first ->
         (match first.left_out ~runtimes:loaded.runtimes ~turned_off_ids:loaded.turned_off_ids ~lanes with
          | Ok left_out -> left_out
          | Error reason ->
            unapplied_exact_lanes (Exact_output_registry_unpublished { reason = Some reason })))
  in
  Ok warnings
;;

let api_concurrency_tables source (peers : t list) =
  let* toml = Otoml.Parser.from_string_result source in
  let declared_tables provider_id =
    match Otoml.find_opt toml Fun.id [provider_id] with
    | None -> []
    | Some table -> Otoml.get_table table
  in
  let table_for (rt : t) =
    let provider_id = rt.binding.provider_id in
    let is_source (model_id, table) =
      match Runtime_toml_bindings.parse_binding_fields ~table_key:(Some model_id) provider_id model_id table with
      | Error _ -> false
      | Ok bindings ->
        List.exists (fun binding -> String.equal (Runtime_schema.binding_key binding) rt.id)
          bindings
    in
    match List.find_opt is_source (declared_tables provider_id) with
    | None -> Error (Printf.sprintf "%s has no editable binding declaration" rt.id)
    | Some (model_id, _) ->
        Ok (String.concat "." (List.map Toml_line_editor.render_key [provider_id; model_id]))
  in
  let+ tables = List.fold_left (fun result rt ->
    let* tables = result in
    let+ path = table_for rt in
    path :: tables) (Ok []) peers in
  List.sort_uniq String.compare tables
;;

let set_api_concurrency_if_revision ?runtime_config_path ~runtime_id ~max_concurrent
    ~expected_source_revision () =
  let invalid detail = Error (Config_edit_failed detail) in
  let as_edit_error result = Result.map_error (fun detail -> Config_edit_failed detail) result in
  if max_concurrent <= 0 then invalid "max_concurrent must be a positive integer"
  else
    let* observation = load_config_observation ?runtime_config_path () |> as_edit_error in
    let path = observation.path in
    if not (String.equal expected_source_revision
              (config_source_revision_to_string observation.source_revision))
    then Error (Config_source_conflict observation)
    else
      let* (loaded, _) =
        materialize_runtime_config_text ~config_path:path observation.source_text
        |> as_edit_error
      in
      let capped_api (rt : t) =
        match rt.execution, rt.binding.max_concurrent with
        | Runtime_execution.Agent_core api, Some _ -> Some (rt, api)
        | ( Agent_core _ | Codex_app_server _ | Claude_code _
          | Acp _ ), _ -> None
      in
      let bindings = List.filter_map capped_api loaded.runtimes in
      match List.find_opt (fun ((rt : t), _) -> String.equal rt.id runtime_id) bindings with
      | None -> invalid "Select an HTTP runtime with a configured concurrency limit"
      | Some (_, target) ->
        let peers = List.filter_map (fun (rt, api) ->
          if Runtime_account_access.same_api_admission_endpoint api target
          then Some rt else None) bindings in
        let* tables = api_concurrency_tables observation.source_text peers |> as_edit_error in
        let* text =
          List.fold_left (fun result table ->
            let* text = result in
            Toml_line_editor.edit_table_int text ~path:table
              ~key:Runtime_number_key.(name Max_concurrent)
              ~value:max_concurrent
            |> Result.map_error (fun issue ->
              Config_edit_failed (Toml_line_editor.refusal_message issue)))
            (Ok observation.source_text) tables
        in
        let* parsed = Runtime_toml.parse_string text
          |> Result.map_error runtime_parse_errors_to_string
          |> as_edit_error in
        let reads_as_requested (rt : t) =
          List.exists (fun (binding : Runtime_schema.binding) ->
            String.equal rt.id (Runtime_schema.binding_key binding)
            && binding.max_concurrent = Some max_concurrent)
            parsed.bindings in
        if not (List.for_all reads_as_requested peers)
        then invalid "The selected bindings require explicit TOML tables for editing"
        else save_config_text_if_current ?runtime_config_path ~expected_source_path:path
          ~expected_source_revision text
;;

module For_testing = struct
  type snapshot =
    { loaded_state : loaded_state
    ; credential_refusals : Runtime_credential_refusal.For_testing.snapshot
    ; extra_config_commit_observers : (runtime_config_path:string -> unit) list
    }
  (* TEL-OK: this module only exposes pure state and validation test helpers. *)

  let copy_publication state =
    { state with
      person_bindings = Atomic.make (Atomic.get state.person_bindings)
    ; materialized = Atomic.make (Atomic.get state.materialized)
    }
  ;;

  let snapshot () =
    { loaded_state = copy_publication (runtime_state ())
    ; credential_refusals = Runtime_credential_refusal.For_testing.snapshot ()
    ; extra_config_commit_observers = Atomic.get extra_config_commit_observers
    }
  ;;

  let restore snapshot =
    Runtime_credential_refusal.For_testing.restore snapshot.credential_refusals;
    Atomic.set extra_config_commit_observers snapshot.extra_config_commit_observers;
    publish_loaded_state (copy_publication snapshot.loaded_state)
  ;;
  let with_config_lock_with_journal_sync_parent ~sync_parent ~runtime_config_path action =
    with_runtime_config_write_lock_using
      ~require_resolved:(Keeper_config_journal.For_testing.require_resolved_with_sync_parent ~sync_parent)
      File_lock_eio.with_durable_lock_observed runtime_config_path action
    |> Result.map (fun receipt -> receipt.value)
  ;;
  let save_config_text_with_sync_parent
      ?runtime_config_path
      ~sync_parent
      content
    =
    save_config_text_with_replace_file
      ?runtime_config_path
      ~replace_file:
        (Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
           ~sync_parent)
      content
  ;;
end
;;

let assignment_state_of_config (config : Runtime_schema.config) keeper_name =
  match List.assoc_opt keeper_name config.keeper_assignments with
  | None -> Assignment_missing
  | Some runtime_id -> Assignment_present runtime_id
;;

let assignment_transaction_of_source ~path ~source_text ~keeper_name =
  let* config =
    Runtime_toml.parse_string source_text
    |> Result.map_error (fun errors ->
      Printf.sprintf
        "runtime config parse failed (%s): %s"
        path
        (runtime_parse_errors_to_string errors))
  in
  let observation = config_observation ~path source_text in
  Ok
    (Present_runtime_config
       { path
       ; source_text
       ; keeper_name
       ; revision =
           Runtime_config_present
             { source_revision = observation.source_revision
             ; assignment = assignment_state_of_config config keeper_name
             }
       })
;;

let with_keeper_assignment_transaction_using ~with_lock ?runtime_config_path
    ~keeper_name f =
  let keeper_name = String.trim keeper_name in
  if String.equal keeper_name ""
  then Error "keeper_name must not be empty"
  else if contains_newline keeper_name
  then Error "keeper_name must not contain newlines"
  else
    (* Ask the condition, not the sentence: the old arm matched the error
       string exactly, so rewording the message would have silently turned
       every benign missing-config read into a hard error. *)
    match runtime_config_path_opt ?runtime_config_path () with
    | None ->
      Ok { value = f (Missing_runtime_config { keeper_name }); warnings = [] }
    | Some path ->
      let* locked =
        with_lock path (fun () ->
          if not (Fs_compat.file_exists path)
          then Ok (f (Missing_runtime_config { keeper_name }))
          else
            let* source_text = load_file_result path in
            let* transaction =
              assignment_transaction_of_source ~path ~source_text ~keeper_name
            in
            Ok (f transaction))
      in
      let* value = locked.value in
      Ok { value; warnings = locked.warnings }
;;

let with_keeper_assignment_transaction ?runtime_config_path ~keeper_name f =
  with_keeper_assignment_transaction_using
    ~with_lock:with_runtime_config_write_lock
    ?runtime_config_path ~keeper_name f
;;

let keeper_assignment_revision = function
  | Missing_runtime_config _ -> Runtime_config_missing
  | Present_runtime_config transaction -> transaction.revision

let keeper_assignment_transaction_path = function
  | Missing_runtime_config _ -> None
  | Present_runtime_config transaction -> Some transaction.path

let normalized_assignment = function
  | None -> Ok Assignment_missing
  | Some runtime_id ->
    let runtime_id = String.trim runtime_id in
    if String.equal runtime_id ""
    then Error "runtime_id must not be empty"
    else if contains_newline runtime_id
    then Error "runtime_id must not contain newlines"
    else Ok (Assignment_present runtime_id)
;;

(* A text writer refused the file or the key, and changed nothing. *)
let closed_edit result = Result.map_error Toml_line_editor.refusal_message result

let commit_keeper_assignment_using ?egress_allow ~commit_text transaction ~runtime_id =
  let* requested = normalized_assignment runtime_id in
  match transaction with
  | Missing_runtime_config _ ->
    (match requested, egress_allow with
     | Assignment_missing, None -> Ok (Assignment_unchanged Runtime_config_missing)
     | Assignment_present _, _ | Assignment_missing, Some _ -> Error runtime_config_path_missing_message)
  | Present_runtime_config transaction ->
  let current_assignment =
    match transaction.revision with
    | Runtime_config_present { assignment; _ } -> assignment
    | Runtime_config_missing -> Assignment_missing
  in
  let* assigned_source =
    if requested = current_assignment then Ok transaction.source_text
    else
      let runtime_id = match requested with
        | Assignment_missing -> None
        | Assignment_present runtime_id -> Some runtime_id
      in
      edit_runtime_assignment_text transaction.source_text
        ~keeper_name:transaction.keeper_name ~runtime_id
  in
  let* next = match egress_allow with
    | None -> Ok assigned_source
    | Some allow ->
      update_egress_allow_text assigned_source ~keeper_name:transaction.keeper_name ~allow
      |> closed_edit
  in
  if String.equal next transaction.source_text
  then Ok (Assignment_unchanged transaction.revision)
  else
    let* receipt = commit_text ~path:transaction.path next in
    Ok
      (Assignment_committed
         { receipt
         ; revision =
             Runtime_config_present
               { source_revision = receipt.observation.source_revision
               ; assignment = requested
               }
         })
;;

let commit_keeper_assignment ?egress_allow transaction ~runtime_id =
  commit_keeper_assignment_using ?egress_allow
    ~commit_text:(fun ~path content -> commit_runtime_config_text ~path content)
    transaction ~runtime_id
;;

let keeper_endpoint_removal_to_string = function
  | Keeper_endpoint_not_named -> "no endpoint named"
  | Keeper_endpoint_undeclared endpoint ->
    Printf.sprintf "endpoint %s is not declared in [exec.ssh.endpoints]" endpoint
  | Keeper_endpoint_removed endpoint -> Printf.sprintf "removed endpoint %s" endpoint
  | Keeper_endpoint_kept { endpoint; reason } ->
    Printf.sprintf "kept endpoint %s: %s" endpoint (own_endpoint_kept_to_string reason)
  | Keeper_endpoint_not_released { endpoint; detail } ->
    Printf.sprintf "kept endpoint %s: what only it used was not released: %s" endpoint detail
;;

(* The registry is read from the text the assignment and egress edits left,
   so the endpoint's table is located in the same bytes it is removed from. *)
let remove_own_endpoint ~path ~release_endpoint content = function
  | None -> Ok (content, Keeper_endpoint_not_named)
  | Some endpoint ->
    let* config =
      Runtime_toml.parse_string content
      |> Result.map_error (fun errors ->
        Printf.sprintf
          "runtime config parse failed (%s): %s"
          path
          (runtime_parse_errors_to_string errors))
    in
    let* edit =
      remove_own_exec_ssh_endpoint_text content config ~endpoint_name:endpoint |> closed_edit
    in
    (match edit with
     | Own_endpoint_undeclared -> Ok (content, Keeper_endpoint_undeclared endpoint)
     | Own_endpoint_kept reason -> Ok (content, Keeper_endpoint_kept { endpoint; reason })
     | Own_endpoint_removed { text; endpoint = leaving; remaining } ->
       (* Validated before anything is let go: the commit validates the
          same text, and a refusal there would come after the release. *)
       let* _ = validate_save_text ~config_path:path text in
       (match release_endpoint leaving ~remaining with
        | Ok () -> Ok (text, Keeper_endpoint_removed endpoint)
        | Error detail -> Ok (content, Keeper_endpoint_not_released { endpoint; detail })))
;;

let commit_keeper_removal ~own_endpoint ~release_endpoint transaction =
  match transaction with
  | Missing_runtime_config _ ->
    let endpoint_removal =
      match own_endpoint with
      | None -> Keeper_endpoint_not_named
      | Some endpoint -> Keeper_endpoint_undeclared endpoint
    in
    Ok { assignment_write = Assignment_unchanged Runtime_config_missing; endpoint_removal }
  | Present_runtime_config transaction ->
    let* unassigned =
      edit_runtime_assignment_text transaction.source_text
        ~keeper_name:transaction.keeper_name ~runtime_id:None
    in
    let* without_egress =
      remove_egress_allow_text unassigned ~keeper_name:transaction.keeper_name |> closed_edit
    in
    let* next, endpoint_removal =
      remove_own_endpoint ~path:transaction.path ~release_endpoint without_egress own_endpoint
    in
    if String.equal next transaction.source_text
    then
      Ok { assignment_write = Assignment_unchanged transaction.revision; endpoint_removal }
    else
      let* receipt = commit_runtime_config_text ~path:transaction.path next in
      Ok
        { assignment_write =
            Assignment_committed { receipt;
              revision = Runtime_config_present {
                source_revision = receipt.observation.source_revision;
                assignment = Assignment_missing } }
        ; endpoint_removal
        }
;;

let restore_keeper_assignment_transaction_using ~commit_text transaction =
  match transaction with
  | Missing_runtime_config _ -> Ok (Assignment_unchanged Runtime_config_missing)
  | Present_runtime_config transaction ->
  let* current = load_file_result transaction.path in
  if String.equal current transaction.source_text
  then Ok (Assignment_unchanged transaction.revision)
  else
    let* receipt =
      commit_text ~path:transaction.path transaction.source_text
    in
    Ok
      (Assignment_committed
         { receipt
         ; revision = transaction.revision
         })
;;

let restore_keeper_assignment_transaction transaction =
  restore_keeper_assignment_transaction_using
    ~commit_text:(fun ~path content -> commit_runtime_config_text ~path content)
    transaction
;;

let observe_keeper_assignment ?runtime_config_path ~keeper_name () =
  (* Observation remains available for reconciliation diagnostics. Only the
     mutation boundary rejects a journal; this callback cannot write. *)
  with_keeper_assignment_transaction_using
    ~with_lock:(with_runtime_config_lock_using File_lock_eio.with_durable_lock_observed)
    ?runtime_config_path ~keeper_name
    keeper_assignment_revision
;;

let set_keeper_assignment_if_revision_using ~with_transaction ?runtime_config_path
    ~keeper_name ~runtime_id ~expected () =
  match
    with_transaction ?runtime_config_path ~keeper_name (fun transaction ->
      let observed = keeper_assignment_revision transaction in
      if expected <> observed
      then Error (Assignment_revision_conflict observed)
      else
        match commit_keeper_assignment transaction ~runtime_id with
        | Error detail -> Error (Assignment_io_error detail)
        | Ok write -> Ok write)
  with
  | Error detail -> Error (Assignment_io_error detail)
  | Ok { value = Error error; _ } -> Error error
  | Ok { value = Ok value; warnings } ->
    let value =
      match value with
      | Assignment_unchanged _ -> value
      | Assignment_committed committed ->
        Assignment_committed
          { committed with
            receipt = attach_lock_warnings warnings committed.receipt
          }
    in
    Ok { value; warnings }
;;

let set_keeper_assignment_if_revision ?runtime_config_path ~keeper_name ~runtime_id
    ~expected () =
  set_keeper_assignment_if_revision_using
    ~with_transaction:with_keeper_assignment_transaction
    ?runtime_config_path ~keeper_name ~runtime_id ~expected ()
;;

module Assignment_for_testing = struct
  let commit_with_replace_file ~replace_file transaction ~runtime_id =
    commit_keeper_assignment_using
      ~commit_text:(fun ~path text -> commit_runtime_config_text ~replace_file ~path text)
      transaction ~runtime_id
  ;;

  let restore_with_replace_file ~replace_file transaction =
    restore_keeper_assignment_transaction_using
      ~commit_text:(fun ~path text -> commit_runtime_config_text ~replace_file ~path text)
      transaction
  ;;

  let set_with_release_failure ~release_failure ~runtime_config_path ~keeper_name
      ~runtime_id ~expected () =
    let with_lock path f =
      let observe ~lock_path body =
        File_lock_eio.For_testing.with_durable_lock_observed_with_release_failure
          ~release_failure ~lock_path body
      in
      with_runtime_config_write_lock_using observe path f
    in
    let with_transaction ?runtime_config_path ~keeper_name f =
      with_keeper_assignment_transaction_using ~with_lock ?runtime_config_path
        ~keeper_name f
    in
    set_keeper_assignment_if_revision_using ~with_transaction
      ~runtime_config_path ~keeper_name ~runtime_id ~expected ()
  ;;
end

let set_runtime_id_for_keeper ?runtime_config_path ~keeper_name ~runtime_id () =
  match
    with_keeper_assignment_transaction ?runtime_config_path ~keeper_name
      (fun transaction ->
        commit_keeper_assignment transaction ~runtime_id:(Some runtime_id))
  with
  | Error _ as error -> error
  | Ok locked ->
    locked.value
    |> Result.map (fun value -> { value; warnings = locked.warnings })
;;

let clear_runtime_id_for_keeper ?runtime_config_path ~keeper_name () =
  match
    with_keeper_assignment_transaction ?runtime_config_path ~keeper_name
      (fun transaction -> commit_keeper_assignment transaction ~runtime_id:None)
  with
  | Error _ as error -> error
  | Ok locked ->
    locked.value
    |> Result.map (fun value -> { value; warnings = locked.warnings })
;;

(* The text with [[runtime]].[key] set to [runtime_id], or removed for [None].
   Kept apart from the write so a caller that saves through the running server
   (RFC-0482 §3.2) makes the same edit to the server's text. *)
let runtime_scalar_text ~key ~runtime_id content =
  let key = String.trim key in
  let runtime_id = Option.map String.trim runtime_id in
  if String.equal key ""
  then Error "runtime key must not be empty"
  else if contains_newline key
  then Error "runtime key must not contain newlines"
  else
    match runtime_id with
    | Some runtime_id when String.equal runtime_id "" ->
      Error (Printf.sprintf "[%s].%s must not be empty" runtime_table key)
    | Some runtime_id when contains_newline runtime_id ->
      Error (Printf.sprintf "[%s].%s must not contain newlines" runtime_table key)
    | Some _ | None ->
      update_runtime_scalar_text content ~key ~runtime_id
      |> Result.map_error Toml_line_editor.nested_edit_error_message
;;

let set_runtime_scalar ?runtime_config_path ~key ~runtime_id () =
  let* path = runtime_config_path_result ?runtime_config_path () in
  let* locked =
    with_runtime_config_write_lock path (fun () ->
      let* content = load_file_result path in
      let* next = runtime_scalar_text ~key ~runtime_id content in
      commit_runtime_config_text ~path next)
  in
  let* receipt = locked.value in
  Ok (attach_lock_warnings locked.warnings receipt)
;;

let runtime_default_text ~runtime_id content =
  runtime_scalar_text ~key:"default" ~runtime_id:(Some runtime_id) content
;;

let set_runtime_default ?runtime_config_path ~runtime_id () =
  set_runtime_scalar ?runtime_config_path ~key:"default" ~runtime_id:(Some runtime_id) ()
;;

let set_runtime_spare ?runtime_config_path ~lane_id () =
  set_runtime_scalar ?runtime_config_path ~key:"spare" ~runtime_id:lane_id ()
;;

(* The text with the first-run runtime selected: [[runtime]].default, the
   lane named after it, and the exact-output lanes, as {!set_first_run_runtime}
   documents. Kept apart from the write so a caller that saves through the
   running server (RFC-0482 §3.2) makes the same edit to the server's text. *)
let first_run_runtime_text ?(fallback_runtime_ids = []) ~runtime_id content =
  let runtime_id = String.trim runtime_id in
  let fallback_ids = List.map String.trim fallback_runtime_ids in
  let candidate_ids = runtime_id :: fallback_ids in
  if String.equal runtime_id "" || contains_newline runtime_id
  then Error "runtime_id must be non-empty and must not contain newlines"
  else if List.exists (fun id -> String.equal id "" || contains_newline id) candidate_ids
  then Error "fallback runtime IDs must be non-empty and must not contain newlines"
  else if List.length (List.sort_uniq String.compare candidate_ids) <> List.length candidate_ids
  then Error "primary and fallback runtime IDs must be distinct"
  else
    let* config =
      Runtime_toml.parse_string content
      |> Result.map_error runtime_parse_errors_to_string
    in
    let runtimes, _ = partition_bindings config config.bindings in
    let bindings = index_runtimes runtimes in
    let require id =
      match Index.find bindings id with
      | Some runtime -> Ok runtime
      | None -> Error (Printf.sprintf "runtime %S is not an enabled, materialized runtime" id)
    in
    let* runtime = require runtime_id in
    let* () =
      List.fold_left (fun result id ->
        let* () = result in
        let* _ = require id in
        Ok ()) (Ok ()) fallback_ids
    in
    let slots =
      match exact_slot_kind_of_runtime runtime with
      | Runtime_schema.Exact_http -> [ runtime_id ]
      (* A CLI slot runs within the seats its binding declares, and only the
         operator knows how many client processes the account takes, so an
         official client whose binding declares no [max-concurrent] becomes
         the default without being written into any slot, as below. *)
      | Runtime_schema.Exact_cli ->
        (match runtime.binding.Runtime_schema.max_concurrent with
         | Some (_ : int) -> [ runtime_id ]
         | None -> [])
    in
    let* next =
      update_runtime_scalar_text content ~key:"default" ~runtime_id:(Some runtime_id)
      |> Result.map_error Toml_line_editor.nested_edit_error_message
    in
    (* The HTTP runtime chosen here becomes an exact-output slot below, and
       a slot whose provider declares no [exact-body-timeout-s] cannot be
       saved (rule 3, #38779). A connection an older setup wrote has none,
       and rendering it again yields the same id, so the batch keeps the
       old table as it is. Setup is what points the lanes at it, so setup
       writes the key, with the value it writes on a new connection. *)
    let* next =
      match
        runtime.execution,
        runtime.provider.Runtime_schema.exact_body_timeout_s
      with
      | Runtime_execution.Agent_core _, None ->
        Toml_line_editor.edit_table_float next
          ~path:(table_path_under providers_table runtime.provider.Runtime_schema.id)
          ~key:Runtime_schema.exact_body_timeout_s_key
          ~value:Runtime_setup_spec.setup_exact_body_timeout_s
        |> closed_edit
      | Runtime_execution.Agent_core _, Some (_ : float)
      | ( Runtime_execution.Codex_app_server _
        | Runtime_execution.Claude_code _
        | Runtime_execution.Acp _ ), (Some _ | None) -> Ok next
    in
    let* next =
      Toml_line_editor.edit_table_multiline_array next
        ~path:(lane_table_path runtime_id) ~key:"candidates" ~values:candidate_ids
      |> closed_edit
    in
    (* [verifier_exact] dispatches each slot as a judge, so a slot it cannot
       judge through is written once and then refuses every completion
       review (#37179). Setup writes this lane only with what it can
       actually run: the chosen runtime when that runtime can judge —
       pointing the lanes at the selected runtime is what [--setup-lanes]
       means — otherwise whatever the file already declares that still
       can, because there is nothing to point it at, in their declared order.
       The declared slots are kept because [--setup-lanes] also runs against
       an operator's existing config, where erasing them would delete the only
       working judge.

       With nothing left the lane is not written at all: it is not a
       mandatory lane, and a declared lane with no slot is a publication
       error that would stop the whole registry from loading. *)
    let declared_verifier_lane =
      List.find_opt
        (fun (lane : Runtime_schema.exact_output_lane_decl) ->
           Runtime_schema.equal_exact_lane_owner lane.owner (Runtime_schema.Builtin Verifier))
        config.exact_output_lane_decls
    in
    let judgeable_declared_verifier_slots =
      match declared_verifier_lane with
      | None -> []
      | Some lane ->
        List.filter
          (fun slot_id ->
             match Index.find bindings slot_id with
             | None -> false
             | Some candidate ->
               Result.is_ok
                 (match exact_slot_kind_of_runtime candidate with
                  | Runtime_schema.Exact_http -> verifier_runtime_admission candidate
                  | Runtime_schema.Exact_cli -> verifier_cli_runtime_admission candidate))
          lane.slot_ids
    in
    let lane_slot_values lane =
      match lane, verifier_runtime_admission runtime with
      | Verifier, Ok () -> slots
      | Verifier, Error _ -> judgeable_declared_verifier_slots
      | ( Librarian | Hitl_auto_judge | Board_attention | Candle_appraiser | Librarian_memory
        | Workspace_memory_curator ), _ ->
        slots
    in
    let* next =
      List.fold_left
        (fun content lane ->
          let* content = content in
          let path = Runtime_schema.exact_lane_table_name (Runtime_schema.Builtin lane) in
          match lane_slot_values lane with
          | [] -> Ok content
          | lane_slots ->
            Toml_line_editor.edit_table_multiline_array
              content ~path ~key:Runtime_schema.exact_lane_slots_key ~values:lane_slots
            |> closed_edit)
        (Ok next)
        (* Candle appraisal, the Librarian's Memory lane and the World Memory
           curator's lane are explicitly configured, not enabled by
           provisioning a general-purpose runtime: the operator declares the
           Librarian's slots and their windows before the cut, and a curator
           table is what starts the curator's model calls. *)
        (List.filter
           (function
             | Candle_appraiser | Librarian_memory | Workspace_memory_curator -> false
             | Librarian | Hitl_auto_judge | Board_attention | Verifier -> true)
           Standalone_lane.all)
    in
    Ok next
;;

let set_first_run_runtime ?runtime_config_path ?fallback_runtime_ids ~runtime_id () =
  let* path = runtime_config_path_result ?runtime_config_path () in
  let* locked =
    with_runtime_config_write_lock path (fun () ->
      let* content = load_file_result path in
      let* next = first_run_runtime_text ?fallback_runtime_ids ~runtime_id content in
      commit_runtime_config_text ~path next)
  in
  let* receipt = locked.value in
  Ok (attach_lock_warnings locked.warnings receipt)
;;

(* Input preparation precedes path/lock effects. Declaration decisions use the
   same fresh text and parsed config under the writer lock, and the commit
   validates the whole edited file before writing it. *)
let edit_runtime_lanes ?runtime_config_path prepared =
  let* edit = prepared |> Result.map_error Lane_edit.error_to_string in
  let* path = runtime_config_path_result ?runtime_config_path () in
  let* locked =
    with_runtime_config_write_lock path (fun () ->
      let* content = load_file_result path in
      let* config =
        Runtime_toml.parse_string content
        |> Result.map_error runtime_parse_errors_to_string
      in
      let* next = Lane_edit.plan ~content config edit |> Result.map_error Lane_edit.error_to_string in
      commit_runtime_config_text ~path next)
  in
  let* receipt = locked.value in
  Ok (attach_lock_warnings locked.warnings receipt)
;;

let edit_runtime_lane_source ?runtime_config_path ?expected_source_revision edit =
  let invalid detail = Lane_set_invalid detail in
  let* path = runtime_config_path_result ?runtime_config_path () |> Result.map_error invalid in
  let* locked =
    with_runtime_config_lock_using File_lock_eio.with_durable_lock_observed path
      (fun () ->
         let* () =
           Keeper_config_journal.require_resolved ~runtime_config_path:path
           |> Result.map_error invalid
         in
         let* content = load_file_result path |> Result.map_error invalid in
         let observed =
           config_source_revision_to_string
             (config_observation ~path content).source_revision
         in
         let* () =
           match expected_source_revision with
           | Some expected when not (String.equal expected observed) ->
             Error (Lane_set_revision_conflict { expected; observed })
           | Some _ | None -> Ok ()
         in
         let* config =
           Runtime_toml.parse_string content
           |> Result.map_error (fun errors -> invalid (runtime_parse_errors_to_string errors))
         in
         let* next = edit ~content config |> Result.map_error invalid in
         commit_runtime_config_text ~path next |> Result.map_error invalid)
    |> Result.map_error invalid
  in
  let* receipt =
    match locked.value with
    | Ok receipt -> Ok receipt
    | Error error ->
      List.iter
        (function Config_lock_release_unconfirmed detail ->
          Log.Misc.warn "runtime lane source edit lock release unconfirmed: %s" detail)
        locked.warnings;
      Error error
  in
  Ok (attach_lock_warnings locked.warnings receipt)
;;

let set_runtime_lane_candidates ?runtime_config_path ?expected_source_revision ~lane_id ~runtime_ids () =
  let invalid detail = Lane_set_invalid detail in
  let* lane_id = validated_lane_id lane_id |> Result.map_error invalid in
  let* runtime_ids = validated_lane_candidates runtime_ids |> Result.map_error invalid in
  edit_runtime_lane_source ?runtime_config_path ?expected_source_revision
    (fun ~content _ ->
       write_lane_candidates ~content ~lane_id ~runtime_ids |> closed_edit)
;;

let remove_runtime_lane_if_revision ?runtime_config_path ~expected_source_revision ~lane_id () =
  let* edit =
    Lane_edit.remove ~lane_id
    |> Result.map_error (fun error -> Lane_set_invalid (Lane_edit.error_to_string error))
  in
  edit_runtime_lane_source ?runtime_config_path ~expected_source_revision
    (fun ~content config ->
      Lane_edit.plan ~content config edit
      |> Result.map_error Lane_edit.error_to_string)
;;

type models_edit =
  { receipt : config_commit_receipt
  ; undo : Runtime_models_edit.change list option
  ; comments_lost : bool
  ; unapplied : string list
  ; before : Runtime_schema.config
  ; after : Runtime_schema.config
  }

type models_edit_error =
  | Models_refused of Runtime_models_edit.refusal list
  | Models_source_conflict of config_observation
  | Models_edit_failed of string

(* Jobs may call several models of one account, and one number of the account
   answers for all of them. *)
let refused_once_an_account ~account ~refusal lacking =
  match
    List.sort_uniq (fun left right -> String.compare (account left) (account right)) lacking
  with
  | [] -> Ok ()
  | _ :: _ as lacking -> Error (Models_refused (List.map refusal lacking))
;;

(* What the catalog and the runtimes say of the new settings, where a screen can
   point at it: a step with its fault, an order with nobody left, or an account
   that does not say what a job needs of it. The commit judges the rest. *)
let admit_change ~on_disk ~order_names (config : Runtime_schema.config) =
  let runtimes, _ = partition_bindings config config.bindings in
  let* (passed : Runtime_order_admission.passed) =
    Runtime_order_admission.check_change
      ~on_disk:(fun () -> Runtime_order_admission.under_names order_names (judged_orders on_disk))
      config
      runtimes
    |> Result.map_error (fun (stop : Runtime_order_admission.stop) ->
      Models_refused
        (match stop with
         | More_faults refusals ->
           List.map (fun refusal -> Runtime_models_edit.Step_at_fault refusal) refusals
         | Orders_emptied orders ->
           List.concat_map
             (fun (order, refusals) ->
                Runtime_models_edit.Nobody_answers { place = Order order; step = None }
                :: List.map (fun refusal -> Runtime_models_edit.Step_at_fault refusal) refusals)
             orders))
  in
  let runtimes = still_called passed runtimes in
  (* The loader refuses a client without a number whoever asks for the file, so
     one the file on disk has already is named here like a new one. Of an account
     nothing can call it asks no number. *)
  let* () =
    refused_once_an_account
      ~account:(fun (lack : exact_lane_cli_slot_seats_undeclared) -> lack.provider_id)
      ~refusal:(fun lack -> Runtime_models_edit.Count_missing lack)
      (undeclared_seats ~runtimes:(of_read_accounts runtimes) passed.jobs)
  in
  let known =
    let runtimes, _ = partition_bindings on_disk on_disk.bindings in
    exact_slot_body_deadline_gaps_of runtimes on_disk.exact_output_lane_decls
  in
  exact_slot_body_deadline_gaps_of runtimes passed.jobs
  |> List.filter (fun gap -> not (List.exists (same_exact_slot_body_deadline_gap gap) known))
  |> refused_once_an_account
       ~account:(fun (gap : exact_slot_body_deadline_gap) -> gap.provider_id)
       ~refusal:(fun gap -> Runtime_models_edit.Deadline_missing gap)
;;

type asked_step =
  { account : string
  ; runtime : t
  ; in_use : t list
  }

type unasked_step =
  | Cannot_be_asked of Runtime_models_edit.refusal list
  | Account_unread of
      { account : string
      ; why : Runtime_account_fault.unread
      }

let runtimes_in_use (config : Runtime_schema.config) ~account step =
  List.concat_map snd (Runtime_schema.steps_by_place config)
  |> List.concat_map (fun (answered : Runtime_schema.answered_step) ->
    if Runtime_schema.same_question step answered.step then answered.calls else [])
  |> List.filter_map (fun (call : Runtime_schema.step_call) ->
    if String.equal call.account account then get_runtime_by_id call.runtime_id else None)
;;

let runtime_of_step ~content config step =
  let refused refusals = Cannot_be_asked refusals in
  let* account, alone =
    Runtime_models_edit.trial ~content config step |> Result.map_error refused
  in
  let runtimes, _ = partition_bindings alone alone.bindings in
  let* () =
    match List.find_map Runtime_instance.unread runtimes with
    | None -> Ok ()
    | Some why -> Error (Account_unread { account; why })
  in
  let* () =
    Runtime_order_admission.check alone runtimes
    |> Result.map_error (fun refusals ->
      refused (List.map (fun refusal -> Runtime_models_edit.Step_at_fault refusal) refusals))
  in
  let invalid message = refused [ Runtime_models_edit.Invalid { path = ""; message } ] in
  match runtimes_of_config alone with
  | Ok [ runtime ] -> Ok { account; runtime; in_use = runtimes_in_use config ~account step }
  | Ok ([] | _ :: _ :: _) -> Error (invalid "the step comes to no runtime")
  | Error failure -> Error (invalid (to_diagnostic_text ~config_path:"the step" failure))
;;

(* A step may wait in the file for its account or for a catalog that takes it,
   and a save that writes such a step is refused. So the changes that take a
   save back can be ones the server refuses. A save is judged against the file
   on disk, and [text] has to be there by now. *)
let undo_that_saves ~path ~text config undo =
  match undo with
  | None | Some [] -> undo
  | Some (_ :: _ as changes) ->
    let tried =
      let* { Runtime_models_edit.text = back; order_names; _ } =
        Runtime_models_edit.plan ~content:text config changes |> Result.map_error ignore
      in
      prepare_config_text ~runtime_config_path:path ~order_names back |> Result.map_error ignore
    in
    if Result.is_ok tried then undo else None
;;

(* [plan] also answers with what only it knows of the change. *)
let commit_models_plan ?replace_file ?runtime_config_path ~expected_source_revision plan =
  let failed detail = Models_edit_failed detail in
  let* path = runtime_config_path_result ?runtime_config_path () |> Result.map_error failed in
  let* locked =
    with_runtime_config_lock_using File_lock_eio.with_durable_lock_observed path (fun () ->
      let* content = load_file_result path |> Result.map_error failed in
      let current = config_observation ~path content in
      let* () =
        if String.equal
             expected_source_revision
             (config_source_revision_to_string current.source_revision)
        then Ok ()
        else Error (Models_source_conflict current)
      in
      let* () =
        Keeper_config_journal.require_resolved ~runtime_config_path:path
        |> Result.map_error failed
      in
      let* config =
        Runtime_toml.parse_string content
        |> Result.map_error (fun errors -> failed (runtime_parse_errors_to_string errors))
      in
      let* { Runtime_models_edit.text; config = after; undo; comments_lost; order_names }, made =
        plan ~content config |> Result.map_error (fun refusals -> Models_refused refusals)
      in
      let* () = admit_change ~on_disk:config ~order_names after in
      let+ receipt =
        commit_checked_text_locked
          ?replace_file
          ~called:(Filename.basename path)
          ~order_names
          ~runtime_config_path:path
          text
        |> Result.map_error (function
          | Config_commit_refused message ->
            Models_refused [ Runtime_models_edit.Invalid { path = ""; message } ]
          | Config_commit_write_failed failure ->
            failed (Fs_compat.atomic_replace_failure_to_string failure))
      in
      ( { receipt
        ; undo = undo_that_saves ~path ~text after undo
        ; comments_lost
        ; unapplied = unapplied_exact_lanes receipt.exact_output_registry
        ; before = config
        ; after
        }
      , made ))
    |> Result.map_error failed
  in
  match locked.value with
  | Ok (edit, made) ->
    Ok ({ edit with receipt = attach_lock_warnings locked.warnings edit.receipt }, made)
  | Error error ->
    List.iter
      (function Config_lock_release_unconfirmed detail ->
        Log.Misc.warn "model settings edit lock release unconfirmed: %s" detail)
      locked.warnings;
    Error error
;;

let edit_models ?replace_file ?runtime_config_path ~expected_source_revision changes =
  commit_models_plan ?replace_file ?runtime_config_path ~expected_source_revision (fun ~content config ->
    Runtime_models_edit.plan ~content config changes |> Result.map (fun plan -> plan, ()))
  |> Result.map fst
;;

let connect_accounts ?runtime_config_path ~expected_source_revision connections changes =
  commit_models_plan ?runtime_config_path ~expected_source_revision (fun ~content config ->
    Runtime_models_edit.connect ~content config connections changes)
;;

let create_runtime_lane ?runtime_config_path ~lane_id ~runtime_ids () =
  edit_runtime_lanes ?runtime_config_path (Lane_edit.create ~lane_id ~runtime_ids)
;;

let rename_runtime_lane ?runtime_config_path ~lane_id ~new_lane_id () =
  edit_runtime_lanes ?runtime_config_path (Lane_edit.rename ~lane_id ~new_lane_id)
;;

let remove_runtime_lane ?runtime_config_path ~lane_id () =
  edit_runtime_lanes ?runtime_config_path (Lane_edit.remove ~lane_id)
;;

let set_exact_output_lane_slots ?runtime_config_path ~lane ~slots () =
  edit_runtime_lanes ?runtime_config_path (Lane_edit.set_exact_slots ~lane ~slots)
;;

let append_exact_output_lane_slot ?runtime_config_path ~lane ~slot () =
  edit_runtime_lanes ?runtime_config_path (Lane_edit.append_exact_slot ~lane ~slot)
;;

type exact_slot_move = Lane_edit.exact_slot_move =
  | Move_slot_up
  | Move_slot_down
  | Move_slot_first

let drop_exact_output_lane_slot ?runtime_config_path ~lane ~slot () =
  edit_runtime_lanes ?runtime_config_path (Lane_edit.drop_exact_slot ~lane ~slot)
;;

let move_exact_output_lane_slot ?runtime_config_path ~lane ~slot ~move () =
  edit_runtime_lanes ?runtime_config_path (Lane_edit.move_exact_slot ~lane ~slot ~move)
;;

let replace_exact_output_lane_slot ?runtime_config_path ~lane ~slot ~replacement () =
  edit_runtime_lanes ?runtime_config_path (Lane_edit.replace_exact_slot ~lane ~slot ~replacement)
;;
