open Runtime_config_projection
open Runtime_schema
open Runtime_config_error
open Runtime_instance
open Runtime_config_validation
open Result.Syntax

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
  | Workspace_memory_reader

(* One [runtime.exact_output_lanes.<lane>].<key> reference, named the way
   every reference-list builder in this file names one. *)
let exact_lane_reference ~owner ~key id =
  { site = Printf.sprintf "[%s].%s" (Runtime_schema.exact_lane_table_name owner) key
  ; shape = List_entry
  ; id
  }
;;

(* The runtimes the steps of a job call. A slot the job walks past is left out
   and shown as dropped, whatever its kind: turning one provider off, or an
   account that the catalog of a newer build has no call for, must not refuse the
   whole file. Any other that is not in the table is refused here by name. *)
let exact_lane_slot_references
    ~dropped_bindings
    (decls : Runtime_schema.exact_output_lane_decl list)
  =
  List.concat_map
    (fun (lane : Runtime_schema.exact_output_lane_decl) ->
       lane.slot_ids
       |> List.filter (fun id -> not (walked_past ~dropped_bindings id))
       |> List.map
            (exact_lane_reference ~owner:lane.owner ~key:Runtime_toml_orders.steps_key))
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
   gap. *)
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

(* A lane left empty: it is on, names a model, and every slot is a gap or is in
   [turned_off_ids]. One whose steps no account answers has no slot and is empty
   as well. A CLI slot is never a gap, so a lane holding one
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
  List.filter
    (fun (lane : Runtime_schema.exact_output_lane_decl) ->
       lane.enabled
       && (not (Runtime_schema.names_no_model lane))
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

(** Resolved runtime.toml values carried from validation to publication. *)
type materialized_config =
  { runtimes : t list
  ; default_runtime : t
  ; default_route : string
  ; spare_lane_id : string option
        (* [\[runtime\].spare], checked to name an order. *)
  ; keeper_assignments : (string * string) list
  ; media : Runtime_schema.media_overrides
  ; lanes : Runtime_lane.t list
  ; lsp_servers : (string * (string * string list)) list
  ; browser : Browser_configuration.t
  ; machines : Machine_configuration.t
  ; media_readers : Runtime_schema.media_reader_decl list
  ; admission_allowances : Llm_provider.Provider_admission.published_allowances
      (** One agreed allowance per provider account, published to provider
          admission by [set_loaded]. *)
  ; official_client_seats : (string * int) list
      (** The [max-concurrent] of each official client account, by its provider
          id, published by [set_loaded]. *)
  ; source_config : Runtime_schema.config
  ; turned_off_ids : string list
      (** The bindings of the accounts the file turns off ([enabled = false]),
          the ones of the steps this server came up past, and the ones of
          [account_faults]. An exact-lane slot naming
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

(* Who asks for the file. [Strict] refuses whatever cannot run. A server that
   comes up goes past a step that cannot run and a job nobody answers. A save
   goes past the ones the file on disk has already, and refuses the ones it
   adds. An account that is called and that nothing can call stays in the table
   for both, and [validate_account_change] refuses the save that adds one. *)
type purpose =
  | Strict
  | Save of { on_disk : unit -> Runtime_order_admission.judgement }
  | Boot

(* What its turns and its jobs go past: a job that is off calls nobody. *)
let gone_past ~jobs refusals =
  List.filter
    (fun (refusal : order_refusal) ->
       match refusal with
       | Step_refused { place; _ } | Account_of_step_refused { place; _ } ->
         not (Runtime_schema.is_job_turned_off jobs place)
       | Job_unanswered _ | Service_table_unknown _ -> true)
    refusals
;;

let still_called (passed : Runtime_order_admission.passed) runtimes =
  List.filter (fun (r : t) -> not (List.mem r.id passed.runtime_ids)) runtimes
;;

(* The runtimes the walks call, and the steps gone past. *)
let runtimes_that_answer ~purpose ~dropped cfg runtimes =
  let* passed =
    (match purpose with
     | Strict ->
       Runtime_order_admission.check ~dropped cfg runtimes
       |> Result.map (fun () -> Runtime_order_admission.nothing_passed cfg runtimes)
     | Save { on_disk } ->
       Runtime_order_admission.check_change ~on_disk ~dropped cfg runtimes
       |> Result.map_error Runtime_order_admission.stop_refusals
     | Boot ->
       Runtime_order_admission.pass_over ~dropped cfg runtimes
       |> Result.map_error (List.concat_map snd))
    |> Result.map_error (fun refusals -> Orders_refused refusals)
  in
  Ok (still_called passed runtimes, passed)
;;

(* An address only jobs cannot use stops no chat, so a strict load
   rejects only unreadable accounts in use. *)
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

let materialize_config
    ~purpose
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
  let account_faults = Runtime_account_admission.faults cfg runtimes in
  let* () =
    match purpose with
    | Strict -> refuse_unread_accounts account_faults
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
    runtimes_that_answer ~purpose ~dropped:dropped_bindings cfg runtimes
  in
  let dropped_bindings =
    List.map (fun id -> id, Passed_over) runtime_ids @ dropped_bindings
  in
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
  let* () = validate_order_names cfg in
  let* default_route =
    if Runtime_schema.has_no_model_yet cfg
    then Error No_model_yet
    else Option.to_result ~none:Default_runtime_absent cfg.default_runtime_id
  in
  (* The default is two facts. [default_route] is the order the file names, and
     it is what a keeper with no assignment is routed by. [rt] is the runtime
     that order enters on, and it is what every reader asking for "the default
     runtime" gets. *)
  let* rt =
    let entry =
      Option.bind (find_declared_lane lanes default_route) (fun lane ->
        List.nth_opt (Runtime_lane.ordered_candidates lane) 0)
    in
    Option.bind entry (fun id -> List.find_opt (fun (r : t) -> String.equal r.id id) runtimes)
    (* [lanes_of_decls] refuses an order with no runtime to call. *)
    |> Option.to_result
         ~none:
           (Lane_candidate_unresolved
              { lane_id = default_route
              ; resolution =
                  resolution_of
                    ~dropped_bindings
                    ~runtime_count:(List.length runtimes)
                    (Option.value entry ~default:default_route)
              })
  in
  let* () =
    validate_runtime_references ~dropped_bindings runtimes
      (media_override_references ~dropped_bindings cfg.media)
  in
  let active_exact_output_lanes =
    List.filter (fun (lane : Runtime_schema.exact_output_lane_decl) -> lane.enabled) jobs
  in
  let* () =
    validate_runtime_references ~dropped_bindings runtimes
      (exact_lane_slot_references
         ~dropped_bindings
         active_exact_output_lanes)
  in
  let read_accounts = of_read_accounts runtimes in
  let* () =
    validate_exact_lane_cli_slot_seats ~runtimes:read_accounts active_exact_output_lanes
  in
  let* () = validate_runtime_thinking_requests read_accounts in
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
  let official_client_seats =
    List.filter_map
      (fun (runtime : t) ->
         match Runtime_execution.checkpoint_owner runtime.execution with
         | Runtime_execution.Official_client ->
           Option.map
             (fun number -> runtime.provider.id, number)
             runtime.provider.max_concurrent
         | Runtime_execution.Masc_agent_core -> None)
      read_accounts
  in
  let loaded : materialized_config =
    { runtimes
    ; default_runtime = rt
    ; default_route
    ; spare_lane_id = cfg.spare_lane_id
    ; keeper_assignments = cfg.keeper_assignments
    ; media = cfg.media
    ; lanes
    ; lsp_servers = cfg.lsp_servers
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
    |> Result.map_error (fun unread -> File_unread unread)
  in
  let* materialized = materialize_config ~purpose cfg in
  Ok (config_observation ~path:config_path text, materialized)
;;

let load_observation (observation : Runtime_config_projection.config_observation) ~purpose =
  let* cfg =
    Runtime_toml.read_text observation.source_text
    |> Result.map_error (fun unread -> File_unread unread)
  in
  let* materialized = materialize_config ~purpose cfg in
  Ok (observation, materialized)
;;

(* The public five-tuple stays as its callers destructure it. The remaining
   runtime.toml settings travel in the named materialization to [set_loaded]. *)
let load_list ~config_path =
  load_file ~config_path ~purpose:Strict
  |> Result.map
       (fun ((_ : Runtime_config_projection.config_observation), ((loaded : materialized_config), _)) ->
         ( loaded.runtimes
         , loaded.default_runtime
         , loaded.keeper_assignments
         , loaded.media
         , loaded.lanes ))
;;

type as_server =
  { loaded : materialized_config
  ; source_revision : Runtime_config_projection.config_source_revision
  ; goes_past : Runtime_toml.parse_error list
  }

let load_as_server ~config_path =
  let+ (observation : Runtime_config_projection.config_observation), ((loaded : materialized_config), jobs) =
    load_file ~config_path ~purpose:Boot
  in
  let accounts =
    List.filter_map
      (fun (at_fault : Runtime_account_admission.at_fault) ->
         if at_fault.called
         then Some (error_of_account_fault (Runtime_account_admission.by_provider_id at_fault))
         else None)
      loaded.account_faults
  in
  let steps = List.map error_of_order_refusal (gone_past ~jobs loaded.order_refusals) in
  let calls_of_jobs =
    List.map error_of_absent_deadline (exact_slot_body_deadline_gaps_of loaded.runtimes jobs)
  in
  { loaded; source_revision = observation.source_revision; goes_past = accounts @ steps @ calls_of_jobs }
;;

let ignored_acp_file_credential_warnings loaded =
  List.filter_map
    (fun (provider : Runtime_schema.provider) ->
       if Runtime_adapter.ignored_acp_file_credential provider then
         Some (Printf.sprintf
           "providers.%s.credentials is ignored: the ACP client uses its own login."
           provider.id)
       else None)
    loaded.source_config.providers
;;

let goes_past_text { goes_past; _ } =
  match goes_past with
  | [] -> None
  | _ :: _ ->
    Some ("The server goes past what it cannot use:\n" ^ lines_of_errors goes_past)
;;

let runtimes_of_config cfg =
  materialize_config ~purpose:Strict cfg
  |> Result.map (fun ((loaded : materialized_config), _) -> loaded.runtimes)
;;
