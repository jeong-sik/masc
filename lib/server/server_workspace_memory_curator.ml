module Context = Workspace_memory_context
module Commits = Keeper_memory_commit_notifications
module Operator = Workspace_memory_operator
module Ledger = Workspace_memory_ledger
module Request = Workspace_memory_request
module Inputs = Workspace_memory_inputs
module Search = Workspace_memory_search_plan
module Decision = Workspace_memory_decision
module Log_store = Workspace_memory_log
module Exact = Agent_core.Exact_output
module Registry = Runtime_exact_output_registry
module Slots = Exact_lane_slots
module Narrowing = Workspace_memory_narrowing
module Outcome = Exact_lane_slot_outcome
module Visit = Exact_lane_slot_visit
open Result.Syntax

(* Writes, short file calls, and the read of every Keeper's Memory files, which
   is hundreds of them: from a pool worker each would be handed back to a
   system thread. A system thread runs them to their end, also when the pass is
   cancelled. *)
let io work = Systhread_host.run ~label:"workspace-curator-io" work

(* Work that parses the whole shared ledger or compares it. The ledger holds
   thousands of entries: on the caller's fiber this kept the server's own
   domain from every request, for 3.6 s by the clock in one pass (2026-12-22,
   load average about 700), and under {!io} it keeps the domain that all other
   file calls share. A cancelled pass drops it, so it must not write. *)
let compute work =
  Domain_pool_ref.submit_cpu_or_inline ~name:"workspace-curator-compute" work
let raw_excerpt = Keeper_exact_flow_detail.raw_response_excerpt

type withdrawal = Read_scope_changed | Pass_retired | Lane_changed | Input_committed of Inputs.losses

type callback_error = Superseded of withdrawal | Reader_unavailable of string

type lane_stage =
  | Choosing_slot
  | Waiting_for_slot of string Exact_lane_walk.wait
  | Measuring_input of string
  | Dispatching_http of string
  | Running_client of string

let callback_error_to_string = function
  | Superseded _ -> "curator pass superseded"
  | Reader_unavailable detail -> detail

let iso8601_now () = Masc_domain.iso8601_of_unix_seconds (Time_compat.now ())

type resolved_lane_execution =
  { generation : string
  ; resolved : Registry.resolved_lane
  }

type lane_standing =
  | Not_published of Registry.publication_error
  | Not_resolved of Registry.lane_resolution_error
  | Replacement_in_progress

let lane_standing_to_string = function
  | Not_published err -> Registry.publication_error_to_string err
  | Not_resolved err -> Registry.lane_resolution_error_to_string err
  | Replacement_in_progress -> "exact-output registry replacement in progress"
;;

type lane_resolve_outcome =
  | Lane_ready of resolved_lane_execution
  | Lane_unready of lane_standing

(* The curator's own table. The Librarian's Memory lane starts no curator
   call: the two share no declaration, slot order or limit evidence. *)
let lane_id = Standalone_lane.to_id Standalone_lane.Workspace_memory_curator

let resolve_lane_execution () =
  match Registry.current () with
  | Error Registry.Publication_busy -> Lane_unready Replacement_in_progress
  | Error
      (( Registry.Registry_not_published
       | Replacement_base_changed
       | Duplicate_lane_id _
       | Empty_lane _
       | Blank_lane_slot _
       | Duplicate_lane_slot _
       | Invalid_lane_slot _
       | Required_lane_unavailable _
       | Required_lane_disabled _
       | Resolver_snapshot_rejected _
       | Targets_refused _ ) as err) -> Lane_unready (Not_published err)
  | Ok registry ->
    (match Registry.resolve_lane registry ~lane_id with
     | Ok resolved ->
       let generation = Registry.catalog_generation_fingerprint registry in
       Lane_ready { generation; resolved }
     | Error err -> Lane_unready (Not_resolved err))
;;

let flow_detail cause =
  Exact.flow_execution_error_to_string
    ~callback_error_to_string
    ~raw_response_to_string:raw_excerpt
    cause
;;

let stop_detail
  : ('rejection, callback_error, callback_error) Slots.stop -> string
  = function
  | Http_unstartable { slot_id; reason } -> slot_id ^ ": " ^ reason
  | Http_stopped { slot_id = _; error = Flow_execution_terminal { cause; prior_rejections = _ } } ->
    flow_detail cause
  | Http_stopped { slot_id; error = Flow_semantic_candidates_exhausted _ } ->
    slot_id ^ ": every answer was rejected"
  | Record_failed err | Wait_ended err -> callback_error_to_string err
;;

(* One walk over [slots], HTTP and CLI alike
   (RFC exact-lane-walks-one-slot-list). *)
let walk_slots ~base_path ~check ~changed ~observe ~schema ~rendered_prompt ~validate slots =
  match Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
  | None, _ | _, None -> Error "server Eio net/clock context unavailable"
  | Some net, Some clock ->
    let proceed stage =
      Eio.Fiber.check ();
      let+ () = check () in
      observe stage
    in
    let await_stop () =
      Eio.Condition.loop_no_mutex changed (fun () ->
        match check () with Ok () -> None | Error why -> Some why)
    in
    Ok
      (Slots.walk
         ~codex_tools:`None
         ~await_stop
         ~on_wait:(fun wait -> observe (Waiting_for_slot (Exact_lane_walk.map_wait Slots.id wait)))
         ~net
         ~clock
         ~base_dir:base_path
         ~admission_class:(Standalone_lane.admission_class Standalone_lane.Workspace_memory_curator)
         ~messages:
           [ Llm_provider.Types.make_message
               ~role:Llm_provider.Types.User
               [ Llm_provider.Types.text_block rendered_prompt ]
           ]
         ~requirement:(Exact.make_output_requirement ~schema ~minimum_guarantee:Exact.Json_syntax)
         ~cli_request:(Some { Slots.system_prompt = ""; prompt = rendered_prompt })
         ~before_measurement_dispatch:(fun receipt ->
           proceed (Measuring_input (Exact.flow_measurement_receipt_snapshot receipt).candidate_id))
         ~on_measurement_terminal:(fun _ -> proceed Choosing_slot)
         ~before_dispatch:(fun receipt ->
           proceed (Dispatching_http receipt.visit.identity.candidate_id))
         ~validate_http:(fun success ->
           match validate (Exact.flow_success_output success).output with
           | Ok accepted -> Exact.Accept accepted
           | Error rejection -> Exact.Reject_and_advance rejection)
         ~validate_cli:validate
         ~before_cli_visit:(fun ~runtime_id -> proceed (Running_client runtime_id))
         ~on_failed:(fun ~failed:_ -> proceed Choosing_slot)
         ~on_advance:(fun ~failed:_ ~next:_ -> proceed Choosing_slot)
         slots)
;;

(* A decoder can mention the model's output. The walk needs only the
   kind of refusal. Never retain the decoder text in a search plan. *)
let bodies : Search.rejection Visit.bodies =
  { Visit.empty_or_partial = Search.Empty_or_partial; not_json = Search.Not_json }
;;

(* Only the host's refusal to send an oversized input can still
   admit a shorter frame. A provider's 413 has the same outcome, but
   the request has already left and the refusal must stand. *)
type reply = Before_dispatch_overflow | Final of Narrowing.word

let reply ~before_dispatch : Search.rejection Outcome.unanswered -> reply = function
  | Outcome.Refused (Sized Input_too_large) ->
    if before_dispatch then Before_dispatch_overflow else Final Sized
  | Outcome.Refused (Sized (Output_over_reserve | Window_reached)) -> Final Sized
  | Outcome.Refused Unsized -> Final Unsized
  | Outcome.Silent (Unusable _) -> Final Unusable
  | Outcome.Silent Overdue -> Final Overdue
  | Outcome.Silent (Not_called | Unavailable | Busy | Lost) -> Final Quiet
;;

let outcome one =
  let+ visit = Visit.of_passed one in
  let id, before_dispatch, visit = match visit with
    | Visit.Http_visit (id, http) ->
      let before = match http with
        | Rejected_before_dispatch _ -> true
        | Held | Execution_failed _ | Answer_rejected _ -> false
      in
      id, before, Visit.Http http
    | Visit.Cli_visit (id, cli) -> id, false, Visit.Cli cli
  in
  id, before_dispatch, Visit.classify_unanswered bodies visit
;;

let heard one =
  let+ id, before_dispatch, result = outcome one in
  id, reply ~before_dispatch result, one
;;

type answer = Searches of Search.t | Assignments of Ledger.plan
type ask_error = Interrupted of callback_error | Lane_unavailable of string

let ask_step ~base_path ~check ~changed ~observe ~slots (batch : Request.batch) step =
  let contract shape wrap =
    let decode json = Argument_shape.read shape "workspace curator" json |> Result.map wrap in
    Argument_shape.schema shape, decode
  in
  let operation, rendered_prompt, (schema, decode) =
    match step with
    | Request.Plan_search prompt ->
      let selected = Request.selected_ids batch in
      Memory_lane_usage.Plan_search, prompt, contract (Search.response ~selected) (fun plans -> Searches plans)
    | Classify ->
      Memory_lane_usage.Classify, batch.rendered_prompt,
      contract (Decision.response ~batch) (fun plan -> Assignments plan)
  in
  let ready () = Result.map_error (fun reason -> Interrupted reason) (check ()) in
  let* () = ready () in
  observe Choosing_slot;
  let reply =
    Memory_lane_usage.observe operation (fun () ->
      walk_slots ~base_path ~check ~changed ~observe ~schema ~rendered_prompt
        ~validate:(fun json -> decode json |> Result.map_error (fun _ -> Search.Invalid_plan))
        slots)
  in
  Eio.Fiber.check ();
  let* () = ready () in
  Result.map_error (fun detail -> Lane_unavailable detail) reply
;;

type log_commit = { changes : int; committed_at : string }

let commit_two_phase_log ~base_path ~author ~expected_changes ~apply_and_entries =
  if expected_changes <= 0 then
    Result.map (fun (value, _) -> value, None) (apply_and_entries ())
  else
    let log_path = Log_store.log_path ~base_path in
    let now_iso = iso8601_now () in
    let* (prepared : Log_store.prepared) =
      Log_store.prepare_batch
        ~path:log_path
        ~author
        ~started_at:now_iso
        ~expected_changes
      |> Result.map_error Log_store.error_to_string
    in
    let batch_id = prepared.header.batch_id in
    let try_abort reason =
      match
        Log_store.abort_prepared_batch
          ~path:log_path
          prepared
          ~aborted_at:(iso8601_now ())
          ~reason
      with
      | Ok () -> ()
      | Error abort_err ->
        Log.Server.warn "workspace curator abort batch %s failed: %s" batch_id
          (Log_store.error_to_string abort_err)
    in
    match apply_and_entries () with
    | Error detail ->
      try_abort detail;
      Error detail
    | Ok (value, entries) ->
      let changes =
        List.mapi
          (fun idx (fact_id, summary, payload) : Log_store.change_entry ->
             { seq = prepared.after_seq + 1 + idx
             ; batch_id
             ; fact_id
             ; summary
             ; payload
             ; recorded_at = now_iso
             })
          entries
      in
      let committed_at = iso8601_now () in
      (match
         Log_store.commit_prepared_batch
           ~path:log_path
           prepared
           ~changes
           ~committed_at
       with
       | Ok (_final_seq : int) -> Ok (value, Some { changes = expected_changes; committed_at })
       | Error commit_err ->
         let detail = Log_store.error_to_string commit_err in
         try_abort ("commit failed after state save: " ^ detail);
         Log.Server.warn
           "workspace curator log commit failed after ledger save (batch %s; ledger ahead of log): %s"
           batch_id
           detail;
         Error detail)
;;

let log_entries_of_reconciliation (detailed : Ledger.detailed_reconciliation) =
  let retracted =
    List.map
      (fun claim_id ->
         ( "claim:" ^ claim_id
         , Printf.sprintf "Claim %s retracted after losing all supporting Keepers" claim_id
         , `Assoc [ "kind", `String "claim_retracted"; "claim_id", `String claim_id ] ))
      detailed.retracted_claims
  in
  let shrank =
    List.map
      (fun (c : Ledger.provenance_change) ->
         ( "claim:" ^ c.provenance.claim_id
         , Printf.sprintf
             "Claim %s support shrank (%d -> %d; stage %s -> %s)"
             c.provenance.claim_id
             c.prior_support_count
             c.provenance.support_count
             (Ledger.corroboration_stage_to_string c.prior_stage)
             (Ledger.corroboration_stage_to_string c.provenance.stage)
         , `Assoc
             [ "kind", `String "claim_shrank"
             ; "claim_id", `String c.provenance.claim_id
             ; "prior_support_count", `Int c.prior_support_count
             ; "support_count", `Int c.provenance.support_count
             ; "prior_stage", `String (Ledger.corroboration_stage_to_string c.prior_stage)
             ; "stage", `String (Ledger.corroboration_stage_to_string c.provenance.stage)
             ; "vanished_keepers", `List (List.map (fun k -> `String k) c.vanished_keepers)
             ] ))
      detailed.shrank_claims
  in
  let dissolved =
    List.map
      (fun conflict_id ->
         ( "conflict:" ^ conflict_id
         , Printf.sprintf "Conflict %s dissolved below two members" conflict_id
         , `Assoc [ "kind", `String "conflict_dissolved"; "conflict_id", `String conflict_id ] ))
      detailed.dissolved_conflicts
  in
  let carried =
    List.map
      (fun (c : Ledger.carried_support) ->
         ( "claim:" ^ c.claim_id
         , Printf.sprintf "Claim %s support moved to a revised fact of %s" c.claim_id c.keeper_id
         , `Assoc
             [ "kind", `String "claim_support_moved"
             ; "claim_id", `String c.claim_id
             ; "keeper_id", `String c.keeper_id
             ] ))
      detailed.carried
  in
  retracted @ shrank @ dissolved @ carried
;;

let log_entries_of_assignments ~ledger (assignments : Ledger.assignment list) =
  let find_claim_id fact =
    match Ledger.disposition ledger fact with
    | Some (Ledger.Claim_member id) -> Some id
    | Some (Ledger.Conflict_member _ | Ledger.Excluded _) | None -> None
  in
  let find_conflict_id fact =
    match Ledger.disposition ledger fact with
    | Some (Ledger.Conflict_member id) -> Some id
    | Some (Ledger.Claim_member _ | Ledger.Excluded _) | None -> None
  in
  let claim_entry ~kind_label ~summary_fn ~extra_fields (a : Ledger.assignment) =
    let fact_json = Ledger.fact_ref_to_json a.fact in
    let claim_id_opt = find_claim_id a.fact in
    let target_id = Option.value ~default:"claim" claim_id_opt in
    let stage_fields =
      match Option.bind claim_id_opt (fun id -> Ledger.claim_provenance ledger ~claim_id:id) with
      | Some (p : Ledger.claim_provenance) ->
        [ "stage", `String (Ledger.corroboration_stage_to_string p.stage) ]
      | None -> []
    in
    ( "claim:" ^ target_id
    , summary_fn target_id
    , `Assoc
        ([ "kind", `String kind_label
         ; "claim_id", `String target_id
         ; "fact", fact_json
         ]
         @ stage_fields
         @ extra_fields) )
  in
  let conflict_entry ~kind_label ~summary_fn ~extra_fields (a : Ledger.assignment) =
    let fact_json = Ledger.fact_ref_to_json a.fact in
    let target_id = Option.value ~default:"conflict" (find_conflict_id a.fact) in
    ( "conflict:" ^ target_id
    , summary_fn target_id
    , `Assoc
        ([ "kind", `String kind_label
         ; "conflict_id", `String target_id
         ; "fact", fact_json
         ]
         @ extra_fields) )
  in
  List.map
    (fun (a : Ledger.assignment) ->
       match a.decision with
       | Ledger.Create_claim text ->
         claim_entry
           ~kind_label:"claim_created"
           ~summary_fn:(fun id -> Printf.sprintf "Created claim %s: %s" id text)
           ~extra_fields:[ "claim", `String text ]
           a
       | Ledger.Join_claim _ | Ledger.Join_new_claim _ ->
         claim_entry
           ~kind_label:"claim_joined"
           ~summary_fn:(fun id -> Printf.sprintf "Joined claim %s" id)
           ~extra_fields:[]
           a
       | Ledger.Create_conflict desc ->
         conflict_entry
           ~kind_label:"conflict_created"
           ~summary_fn:(fun id -> Printf.sprintf "Created conflict %s: %s" id desc)
           ~extra_fields:[ "description", `String desc ]
           a
       | Ledger.Join_conflict _ | Ledger.Join_new_conflict _ ->
         conflict_entry
           ~kind_label:"conflict_joined"
           ~summary_fn:(fun id -> Printf.sprintf "Joined conflict %s" id)
           ~extra_fields:[]
           a
       | Ledger.Exclude reason ->
         ( "excluded"
         , Printf.sprintf "Excluded fact (%s)" reason
         , `Assoc
             [ "kind", `String "fact_excluded"
             ; "reason", `String reason
             ; "fact", Ledger.fact_ref_to_json a.fact
             ] ))
    assignments
;;

type idle_checkpoint = unit ref
type idle_result = Owner_idle of idle_checkpoint | Owner_stopped | Owner_missing

(* The step of a classification pass at which masc itself failed. *)
type host_step =
  | Reading
  | Preparing
  | Walking
  | Recording
  | Deciding

let host_step_to_string = function
  | Reading -> "reading the Keepers' stores and the ledger"
  | Preparing -> "preparing the request"
  | Walking -> "walking the lane"
  | Recording -> "recording the answer"
  | Deciding -> "deciding the next request"
;;

(* How a classification pass ended (RFC curator §4.6). *)
type step_end =
  | Nothing_pending
  | Not_asked of lane_standing
  | Drained
  | Withdrawn of withdrawal
  | Lane_silent
  | Host_failed of host_step * string

(* Whether the maintenance tick wakes the owner after the pass (RFC curator
   §4.4). A lane with no table, or one turned off, waits for its lane
   change. *)
let awaits_tick = function
  | Nothing_pending | Drained | Not_asked (Not_published _ | Not_resolved _) -> false
  | Withdrawn _ | Lane_silent | Not_asked Replacement_in_progress | Host_failed _ -> true
;;

(* What the owner is doing, from when. A projection for operators: the
   curator's own flow never reads it, so it decides nothing. *)
type coverage =
  { original_only : int
  ; omitted_neighbors : int
  ; search_problems : Search.Problems.t
  }
let complete = { original_only = 0; omitted_neighbors = 0; search_problems = Search.Problems.empty }

let add_coverage a b =
  { original_only = a.original_only + b.original_only
  ; omitted_neighbors = a.omitted_neighbors + b.omitted_neighbors
  ; search_problems = Search.Problems.union a.search_problems b.search_problems }
;;

let coverage (batch : Request.batch) =
  List.fold_left (fun total (row : Request.row) ->
    add_coverage total
      { original_only = Bool.to_int (not (Search.Problems.is_empty row.search_problems))
      ; omitted_neighbors = row.omitted_neighbors
      ; search_problems = row.search_problems }) complete batch.rows
;;

type visit = Choosing_queries | Classifying of { other_sources : int; coverage : coverage }

type activity =
  | Waiting
  | Reading_stores of { since : float }
  | Preparing_request of { since : float; facts : int }
  | Walking_lane of { since : float; facts : int; visit : visit; stage : lane_stage }
  | Recording_answer of { since : float; facts : int }

(* How the last classification pass ended: with its own end, or by an
   exception raised while the owner did [during]. The drain loop logs the
   exception and the tick retries; this only keeps it visible. *)
type pass_end =
  | Ended of step_end
  | Raised of { during : activity; detail : string }

type inventory =
  | Not_collected
  | Collected
  | Partial of
      { ordinary : int; source_bound : int; departures : int
      ; causes : (Context.gap_reason * int) list
      }

(* The scope comes from the operator's reconciliation, before any
   narrowing. Confirm only assignments whose ledger and log both returned
   success. A log failure can leave the ledger ahead of this count. *)
type progress = { subjects : int; confirmed : int }

(* Only a successful record_answer supplies a receipt. Recovery and
   reconciliation may also advance the log, without classifying anything. *)
type confirmations =
  | No_assignments
  | Confirmed of { total : int; batches : int; last : log_commit }

type assignment_history = { since : float; confirmations : confirmations }

let add_confirmation history last =
  let total, batches = match history.confirmations with
    | No_assignments -> 0, 0
    | Confirmed { total; batches; _ } -> total, batches
  in
  { history with confirmations = Confirmed { total = total + last.changes; batches = batches + 1; last } }
;;

(* The last classification pass that ended, and when it ran. *)
type pass =
  { started_at : float
  ; ended_at : float
  ; inventory : inventory
  ; progress : progress option
  ; coverage : coverage
  ; outcome : pass_end
  }

(* The maintenance tick and the operator see the same finished pass.
   A drained batch can still leave unread stores to revisit. *)
let observation_retry = function
  | None -> false
  | Some pass ->
    (match pass.inventory with
     | Not_collected | Partial _ -> true
     | Collected ->
       (match pass.outcome with
        | Raised _ -> true
        | Ended step -> awaits_tick step))
;;

(* [pending] is why the next pass runs; two wakes before one pass combine.
   [memory] is the classification's narrowing memory: what it narrowed, which
   slots refused a fact alone, which facts wait for the tick, and the kept
   size. [requests] counts the asks to start over the owner took. *)
type owner =
  { mutex : Stdlib.Mutex.t
  (* Hold this guard across durable answer publication or reset only.
     Acquire it before [mutex]. No system mutex spans I/O or a lane walk. *)
  ; publication : Cross_context_mutex.t
  ; mutable pending : Narrowing.wake option
  ; mutable in_flight : bool
  ; mutable stopped : bool
  ; mutable wake : unit Eio.Promise.u option
  ; changed : Eio.Condition.t
  ; status_changed : unit -> unit
  ; mutable idle_checkpoint : idle_checkpoint
  ; mutable idle_waiters : idle_result Eio.Promise.u list
  ; mutable memory : Narrowing.memory
  ; mutable requests : int
  ; mutable activity : activity
  ; mutable current_inventory : inventory option
  ; mutable current_progress : progress option
  ; mutable assignment_history : assignment_history
  ; mutable last_pass : pass option
  ; mutable recorded : coverage
  ; in_flight_revisions : (string * Commits.store, int * Commits.rewrite option) Hashtbl.t
  ; mutable inputs : Inputs.t
  ; mutable lane_changed : bool
  }

(* Under the owner's mutex. Only stores that can no longer vouch for
   their previous inputs invalidate a request. Ignore unrelated stores. *)
let invalidation (owner : owner) pass required =
  if not (Narrowing.live ~stopped:owner.stopped owner.memory pass) then Some Pass_retired
  else if owner.lane_changed then Some Lane_changed
  else Option.map (fun losses -> Input_committed losses) (Inputs.losses owner.inputs required)
;;

(* Report the check that stopped the request. Several changes may already
   have occurred by the time a waiting fiber gets to run. *)
let withdrawal owner pass required = function
  | Operator.Changed -> Some Read_scope_changed
  | Operator.Unchanged -> invalidation owner pass required
;;

let set_activity (owner : owner) activity =
  Stdlib.Mutex.protect owner.mutex (fun () -> owner.activity <- activity);
  owner.status_changed ()
;;

let run_reconciliation ~base_path keepers =
  let* initial_detailed =
    compute (fun () ->
      let* ledger = Ledger.load ~base_path in
      Ok (Ledger.reconcile_detailed ledger keepers))
  in
  if initial_detailed.reconciliation.vanished = [] then
    Ok initial_detailed.reconciliation
  else
    let latest_detailed = ref initial_detailed in
    let* updated_ledger =
      io (fun () ->
        let* updated =
          Ledger.update ~base_path (fun latest ->
            let d = Ledger.reconcile_detailed latest keepers in
            latest_detailed := d;
            Ok d.reconciliation.ledger)
        in
        let detailed = !latest_detailed in
        let entries = log_entries_of_reconciliation detailed in
        let* (), _ =
          commit_two_phase_log
            ~base_path
            ~author:"workspace-memory-curator"
            ~expected_changes:(List.length entries)
            ~apply_and_entries:(fun () -> Ok ((), entries))
        in
        Ok updated)
    in
    let detailed = !latest_detailed in
    if detailed.reconciliation.vanished <> [] then
      Mcp_server_eio_resource.notify_world_memory_updated ();
    Ok { detailed.reconciliation with ledger = updated_ledger }
;;

(* Write a classification answer into the ledger and its log. Gives the
   ledger the answer went into, which the pass's next request is made from. *)
let record_answer ~base_path plan =
  let assignments = Ledger.assignments plan in
  io (fun () ->
    commit_two_phase_log
      ~base_path
      ~author:"workspace-memory-curator"
      ~expected_changes:(List.length assignments)
      ~apply_and_entries:(fun () ->
        let* applied_ledger =
          Ledger.update ~base_path (fun latest ->
            Ledger.apply_plan latest plan
            |> Result.map_error Ledger.apply_error_to_string)
        in
        Ok (applied_ledger, log_entries_of_assignments ~ledger:applied_ledger assignments)))
;;

(* Keep the first refusal across the seat race, dispatch and return. A
   later grant cannot revive an obsolete request, and an unavailable
   authority cannot turn into an ordinary search fallback. *)
let request_check ~owner ~pass ~required ~scope =
  let stopped = Atomic.make None in
  let refuse why = ignore (Atomic.compare_and_set stopped None (Some why)) in
  fun () ->
    if Option.is_none (Atomic.get stopped) then (
      match Operator.confirm scope with
      | Error detail -> refuse (Reader_unavailable detail)
      | Ok readers ->
        Stdlib.Mutex.protect owner.mutex (fun () ->
          Option.iter (fun why -> refuse (Superseded why)) (withdrawal owner pass required readers)));
    match Atomic.get stopped with None -> Ok () | Some why -> Error why
;;

(* Validate the exact prefix and the issued revision before preparing
   even the first log record. Admission is atomic with respect to a prompt
   reset. Install the new memory only after durable publication succeeds. *)
let record_current_answer ~base_path ~(owner : owner) ~scope ~pass ~required ~sent ~batch plan =
  Cross_context_mutex.with_durable_lock owner.publication (fun () ->
    let* readers = Operator.confirm scope |> Result.map_error (fun detail -> Reading, detail) in
    let* proposed =
      Stdlib.Mutex.protect owner.mutex (fun () ->
        match withdrawal owner pass required readers with
        | Some why -> Ok (Either.Left why)
        | None ->
          Narrowing.answered owner.memory pass ~sent
          |> Result.map (fun proposal -> Either.Right proposal)
          |> Result.map_error (fun err -> Deciding, Narrowing.error_to_string err))
    in
    match proposed with
    | Either.Left why -> Ok (Either.Left why)
    | Either.Right (memory, continuation) ->
      let* ledger, receipt =
        record_answer ~base_path plan
        |> Result.map_error (fun detail -> Recording, detail)
      in
      Stdlib.Mutex.protect owner.mutex (fun () ->
        owner.memory <- memory;
        Option.iter (fun commit ->
          owner.assignment_history <- add_confirmation owner.assignment_history commit;
          owner.current_progress <- Option.map
              (fun progress -> { progress with confirmed = progress.confirmed + commit.changes })
              owner.current_progress) receipt;
        owner.recorded <- add_coverage owner.recorded (coverage batch));
      Ok (Either.Right (ledger, continuation)))
;;

type step_result =
  | Retired of withdrawal
  | Planned of Search.t
  | Classified of Request.batch * Ledger.plan
  | Unanswered of (string * Narrowing.word) list * Exact_lane_walk.standing

(* One final result for each eligible slot. Earlier preflight failures
   cannot veto a subject after a shorter input was admitted. Conversely
   no slot that was sent a generation request is offered another input. *)
let finish_walk replies =
  let said (id, reply, _) =
    match reply with
    | Before_dispatch_overflow -> id, Narrowing.Sized
    | Final result -> id, result
  in
  let passed = List.map (fun (_, _, one) -> one) replies in
  Unanswered (List.map said replies, Exact_lane_walk.standing ~rests:Slots.rests passed)
;;

(* An HTTP slot's flow is for this candidate only. Use the same receipt
   projection as usage, never account standing or a counter delta. *)
let search_http_429 (failure : (_, _) Slots.failure) =
  match failure with
  | Http_failed { error; _ } ->
    Exact_lane_slot_observation.of_result (Error error)
    |> List.exists (fun receipt ->
      match Memory_lane_usage.http_refusal receipt with
      | Some Too_many_requests -> true
      | Some Other_status | None -> false)
  | Cli_failed _ | Cli_rejected _ | Cli_unfit _ | Cli_seats_unpublished _ | Http_unfit _ -> false
;;

let search_problem one =
  match one with
  | Exact_lane_walk.Failed { failure; _ } when search_http_429 failure -> Search.Http_429
  | Held _ | Failed _ ->
    (match outcome one with
     | Ok (_, _, result) -> Search.Candidate result
     | Error _ -> Search.Walk_stopped)
;;

let run_step ~base_path ~owner ~check ~render ~ledger ~candidates batch step =
  (* Keep the first read guard for the whole operation, including the
     sources already seen at measurement. Only the classifier's actual
     input supplies its reply decoder and recorded coverage. *)
  let rec offer prior slots (batch : Request.batch) =
    let visit = match step with
      | Request.Plan_search _ -> Choosing_queries
      | Classify -> Classifying { other_sources = Request.other_sources batch; coverage = coverage batch }
    in
    let facts = List.length batch.selected in
    let observe stage =
      set_activity owner (Walking_lane { since = Time_compat.now (); facts; visit; stage })
    in
    let response = ask_step ~base_path ~check ~changed:owner.changed ~observe ~slots batch step in
    (* Search failures say nothing about classification capacity. Never
       take this path for a cancellation or a lost read authority. *)
    let originals first rest =
      Ok (Planned (Search.originals ~because:(first, rest) batch.selected))
    in
    match step, response with
    | _, Error (Interrupted (Superseded why)) -> Ok (Retired why)
    | _, Error (Interrupted (Reader_unavailable detail)) -> Error (Reading, detail)
    | Request.Plan_search _, Error (Lane_unavailable _) -> originals Search.Walk_unavailable []
    | Request.Plan_search _, Ok (Stopped _) -> originals Search.Walk_stopped []
    | Request.Plan_search _, Ok (Exhausted { passed = []; _ }) -> originals Search.No_candidate []
    | Request.Plan_search _, Ok (Exhausted { passed = first :: rest; _ }) ->
      originals (search_problem first) (List.map search_problem rest)
    | Classify, Error (Lane_unavailable detail) -> Error (Walking, detail)
    | Classify, Ok (Stopped { slot = _; stop; passed = _ }) -> Error (Walking, stop_detail stop)
    | _, Ok (Answered { slot = _; value; passed = _ }) ->
      let answer = match value with
        | Http_answered { slot_id = _; success } -> success.accepted
        | Cli_answered { runtime_id = _; accepted } -> accepted
      in
      (match answer with
       | Searches added -> Ok (Planned added)
       | Assignments plan -> Ok (Classified (batch, plan)))
    | Classify, Ok (Exhausted { passed; standing = _ }) ->
      let* replies = Masc_result_list.map heard passed
        |> Result.map_error (fun stopped -> Walking, flow_detail stopped) in
      let over, final = List.partition_map (fun ((id, reply, _) as observation) ->
        match reply with
        | Before_dispatch_overflow -> Either.Left id
        | Final _ -> Either.Right observation) replies in
      let* shorter =
        if over = [] then Ok None
        else Request.reduce_evidence ~render ~ledger batch
          |> Result.map_error (fun error -> Preparing, Request.error_to_string error)
      in
      match shorter with
      | None -> Ok (finish_walk (prior @ replies))
      | Some smaller ->
        let eligible = List.filter (fun slot -> List.mem (Slots.id slot) over) slots in
        offer (prior @ final) eligible smaller
  in
  offer [] candidates batch
;;

(* One classification pass (RFC curator §4.1 to §4.4). The owner's memory
   names each request and reads what the slots said; the pass asks until the
   memory names none. A failure of masc's own ends the pass: what the memory
   took so far stays, and the requests the pass had not asked are made again
   by the next pass. *)
let classify ~base_path ~(owner : owner) ~scope ~woken_by ~unavailable ~bases
    ~(reconciliation : Ledger.reconciliation) (lane : resolved_lane_execution) =
  let slots = Slots.of_resolved_lane lane.resolved in
  let pending_of, captured =
    compute (fun () ->
      let pending = List.fold_left
          (fun map (fact : Ledger.pending_fact) -> Ledger.Fact_map.add fact.fact fact map)
          Ledger.Fact_map.empty reconciliation.new_facts in
      pending, Inputs.capture ~bases reconciliation)
  in
  let pass =
    Stdlib.Mutex.protect owner.mutex (fun () ->
      owner.inputs <- Inputs.install ~during_read:owner.inputs captured;
      let memory, pass =
        Narrowing.start
          ~unavailable
          owner.memory
          ~generation:{ Narrowing.lane = lane.generation; requests = owner.requests }
          ~slots:(List.map Slots.id slots)
          ~wake:woken_by
          ~pending:
            (List.map (fun (fact : Ledger.pending_fact) -> fact.fact) reconciliation.new_facts)
      in
      owner.memory <- memory;
      pass)
  in
  let capture key variable =
    let resolution = Prompt_registry.resolve_prompt key in
    fun input ->
      Prompt_registry.render_resolved_prompt_template ~required_variables:[ variable ]
        key resolution [ variable, Yojson.Safe.to_string input ]
  in
  let render = capture Prompt_names.workspace_memory_curator "workspace_memory_changes" in
  let render_search = capture Prompt_names.workspace_memory_search "workspace_memory_subjects" in
  let decide step =
    Stdlib.Mutex.protect owner.mutex (fun () ->
      match step owner.memory with
      | Ok (memory, pass) ->
        owner.memory <- memory;
        Ok pass
      | Error err -> Error (Deciding, Narrowing.error_to_string err))
  in
  (* A singleton can veto slots still available to the next group.
     A walk covers only the slots that request could actually use. *)
  let resting slot =
    Option.is_some
      (Runtime_candidate_standing.stated_until ~now:(Time_compat.now ())
         ~quota_scope_of:Slots.quota_scope_of ~candidate_backpressure_of:Slots.candidate_backpressure_of
         slot)
  in
  (* [Narrowing.next] is empty for both a finished and a replaced pass.
     Read the revision and its remaining work under one lock. *)
  let next pass =
    Stdlib.Mutex.protect owner.mutex (fun () ->
      match invalidation owner pass Inputs.none with
      | Some why -> Either.Left (Withdrawn why)
      | None ->
        (match Narrowing.next owner.memory pass with
         | None -> Either.Left (if Narrowing.waiting owner.memory then Lane_silent else Drained)
         | Some request -> Either.Right request))
  in
  let rec ask ledger plans pass =
    match next pass with
    | Either.Left ending -> Ok ending
    | Either.Right _ when Narrowing.lane_at_rest ~exhausted:(fun _ -> false) ~held:resting slots ->
      Ok Lane_silent
    | Either.Right (request : Narrowing.request) ->
      let eligible slot = List.mem (Slots.id slot) request.slots in
      (* A refusal on this fact can rule out the largest target. Pack
         against the same slots that will walk this request. Only the
         walk can measure the tokens and decide admission. *)
      let candidates = List.filter eligible slots in
      let window_tokens =
        match List.filter_map Slots.input_budget candidates with
        | [] -> None
        | first :: rest -> Some (Llm_provider.Input_budget.to_int (List.fold_left max first rest))
      in
      let pending =
        List.filter_map (fun fact -> Ledger.Fact_map.find_opt fact pending_of) request.facts
      in
      set_activity owner (Preparing_request { since = Time_compat.now (); facts = List.length pending });
      (match
         Request.next
           ~plans
           ~render_search
           ~render
           ~ledger
           ~current:reconciliation.current_facts
           ~previous_claims:reconciliation.previous_claims
           ~pending
           ~size:request.size
           ~window_tokens
       with
       | Error err -> Error (Preparing, Request.error_to_string err)
       | Ok None -> Error (Preparing, "the request named no pending fact")
       | Ok (Some (batch, step)) ->
         let sent = List.map (fun (fact : Ledger.pending_fact) -> fact.fact) batch.selected in
         let withdraw = function
           | Input_committed _ as why ->
             (* Inspect the immutable read outside the lock. This only
                groups the next inventory. The original refusal stands. *)
             let read = Stdlib.Mutex.protect owner.mutex (fun () -> owner.inputs) in
             let affected = compute (fun () -> Inputs.affected_subjects read ~ledger batch) in
             let+ _ended = decide (fun memory -> Narrowing.input_changed memory pass ~sent ~affected) in
             Withdrawn why
           | (Read_scope_changed | Lane_changed | Pass_retired) as why -> Ok (Withdrawn why)
         in
         let required = compute (fun () -> Inputs.required ~ledger batch) in
         let check = request_check ~owner ~pass ~required ~scope in
         let* result =
           run_step ~base_path ~owner ~check ~render ~ledger ~candidates batch step
         in
         match result with
         | Retired why -> withdraw why
         | Planned added ->
           let plans = Ledger.Fact_map.union (fun _ _ fresh -> Some fresh) plans added in
           ask ledger plans pass
         | Classified (batch, plan) ->
           set_activity owner
             (Recording_answer { since = Time_compat.now (); facts = List.length sent });
           let* result = record_current_answer ~base_path ~owner ~scope ~pass ~required ~sent ~batch plan in
           (match result with
            | Either.Left why -> withdraw why
            | Either.Right (ledger, continuation) ->
              owner.status_changed ();
              Mcp_server_eio_resource.notify_world_memory_updated ();
              World_memory.fold_shared_claims ~base_path;
              let plans = List.fold_left (Fun.flip Ledger.Fact_map.remove) plans sent in
              let shown = compute (fun () -> Operator.ledger scope ledger) in
              ask shown plans continuation)
         | Unanswered (said, standing) ->
           let* pass =
             decide (fun memory -> Narrowing.unanswered memory pass ~sent ~heard:said)
           in
           (match standing with
            | Exact_lane_walk.Every_slot_resting
              when Narrowing.lane_at_rest ~exhausted:eligible ~held:resting slots ->
              Ok Lane_silent
            | Exact_lane_walk.Every_slot_resting
            | Exact_lane_walk.Not_every_slot_resting -> ask ledger plans pass))
  in
  match ask reconciliation.ledger Ledger.Fact_map.empty pass with
  | Error (step, detail) -> Host_failed (step, detail)
  | Ok ending -> ending
;;

module Keeper_ids = Set.Make (String)
module Causes = Map.Make (struct
  type t = Context.gap_reason
  let compare = Stdlib.compare
end)

(* Discovery can succeed while a single store is unreadable. Missing is
   a positive observation of absence. Retry missing evidence about
   departures independently of the current facts used for narrowing. *)
let unreadable_stores keepers =
  (* A failed snapshot can prevent verifying the history too. Count the
     Keeper once for that reason, and once in each affected store. *)
  let add id state set causes =
    match state with
    | Context.Unavailable { reason; _ } ->
      let remember before = Some (Keeper_ids.add id (Option.value before ~default:Keeper_ids.empty)) in
      Keeper_ids.add id set, Causes.update reason remember causes
    | Context.Missing | Context.Available _ -> set, causes
  in
  let ordinary, bound, history, causes =
    List.fold_left
      (fun (ordinary, bound, history, causes) (keeper : Context.keeper) ->
        let ordinary, causes = add keeper.keeper_id keeper.ordinary ordinary causes in
        let bound, causes = add keeper.keeper_id keeper.source_bound bound causes in
        let history, causes = add keeper.keeper_id keeper.departures history causes in
        ordinary, bound, history, causes)
      (Keeper_ids.empty, Keeper_ids.empty, Keeper_ids.empty, Causes.empty)
      keepers
  in
  let unavailable = function
    | Ledger.Ordinary { keeper_id; _ } -> Keeper_ids.mem keeper_id ordinary
    | Ledger.Source_bound { keeper_id; _ } -> Keeper_ids.mem keeper_id bound
  in
  let inventory =
    match Keeper_ids.cardinal ordinary, Keeper_ids.cardinal bound, Keeper_ids.cardinal history with
    | 0, 0, 0 -> Collected
    | ordinary, source_bound, departures ->
      let causes = Causes.map Keeper_ids.cardinal causes |> Causes.bindings in
      Partial { ordinary; source_bound; departures; causes }
  in
  unavailable, inventory
;;

let run_classification ~base_path ~(owner : owner) ~woken_by ~unavailable ~bases keepers =
  let capture () =
    let* raw = run_reconciliation ~base_path keepers in
    compute (fun () ->
      let+ scope, reconciliation = Operator.capture raw in
      scope, reconciliation, List.length reconciliation.new_facts)
  in
  match capture () with
  | Error detail -> Host_failed (Reading, detail)
  | Ok (scope, reconciliation, subjects) ->
    Stdlib.Mutex.protect owner.mutex (fun () ->
      owner.current_progress <- Some { subjects; confirmed = 0 });
    (* A successful observation can retire old refusals even if this pass
       cannot issue a request. A read error gives no such evidence. *)
    let without_walk result =
      let pending = List.map (fun (f : Ledger.pending_fact) -> f.fact) reconciliation.new_facts in
      Stdlib.Mutex.protect owner.mutex (fun () ->
        owner.memory <- Narrowing.reconcile_pending ~unavailable owner.memory ~pending);
      result
    in
    (match reconciliation.new_facts with
     | [] -> without_walk Nothing_pending
     | _ :: _ ->
       (match resolve_lane_execution () with
        | Lane_unready standing -> without_walk (Not_asked standing)
        | Lane_ready lane ->
          classify ~base_path ~owner ~scope ~woken_by ~unavailable ~bases ~reconciliation lane))
;;

(* Keep the observation even if the subsequent ledger read, authorization
   check or model visit fails. Only the counts outlive this pass. *)
let run_pass ~base_path ~(owner : owner) ~woken_by =
  let started_at = Time_compat.now () in
  set_activity owner (Reading_stores { since = started_at });
  let run () =
    match io (fun () -> Context.collect ~base_path) with
    | Error detail -> Host_failed (Reading, detail)
    | Ok context ->
      let keepers = Context.keepers context in
      let unavailable, observed = unreadable_stores keepers in
      Stdlib.Mutex.protect owner.mutex (fun () -> owner.current_inventory <- Some observed);
      owner.status_changed ();
      run_classification ~base_path ~owner ~woken_by ~unavailable
        ~bases:(Context.ordinary_bases context) keepers
  in
  let finish outcome =
    Stdlib.Mutex.protect owner.mutex (fun () ->
      let inventory = Option.value ~default:Not_collected owner.current_inventory in
      let progress = owner.current_progress in
      owner.current_inventory <- None;
      owner.current_progress <- None;
      owner.last_pass <- Some
        { started_at; ended_at = Time_compat.now (); inventory; progress
        ; coverage = owner.recorded; outcome = outcome owner.activity })
  in
  let classified =
    match run () with
    | step -> finish (fun _ -> Ended step); step
    | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      let detail = Printexc.to_string exn in
      finish (fun during -> Raised { during; detail });
      Printexc.raise_with_backtrace exn backtrace
  in
  (match classified with
   | Host_failed (step, detail) ->
     Log.Server.error
       "workspace curator classification failed %s: %s"
       (host_step_to_string step)
       detail
   | Not_asked standing ->
     Log.Server.debug
       "workspace curator classification not asked: %s"
       (lane_standing_to_string standing)
   | Nothing_pending | Drained | Withdrawn _ | Lane_silent -> ())
;;

(* The caller holds [owner.mutex]. Resolving promises happens after releasing
   it: an idle observation is not a lease against a subsequent wake. *)
let take_idle_waiters owner =
  if owner.stopped || (Option.is_none owner.pending && not owner.in_flight) then (
    let result = if owner.stopped then Owner_stopped else Owner_idle owner.idle_checkpoint in
    let waiters = owner.idle_waiters in
    owner.idle_waiters <- [];
    List.map (fun waiter -> waiter, result) waiters)
  else []
;;

let resolve_idle_waiters waiters =
  List.iter (fun (waiter, result) -> ignore (Eio.Promise.try_resolve waiter result)) waiters
;;

let owners_mutex = Stdlib.Mutex.create ()
let owners : (string, owner) Hashtbl.t = Hashtbl.create 4

type refresh = Workspace_memory_refresh.t = Queued | No_owner | Unavailable of string

(* The caller holds [owner.mutex]. A wake queued before the pass runs combines
   with this one (RFC curator §4.4). *)
let queue owner (reason : Narrowing.wake) =
  let prior = owner.pending in
  owner.pending
  <- Some
       (match prior with
        | None -> reason
        | Some queued -> Narrowing.combine_wake queued reason);
  let resolver = owner.wake in
  owner.wake <- None;
  Some (reason, Option.is_none prior, resolver)
;;

(* Publish after releasing the owner lock. Only the first queued wake
   changes the visible pending flag. Later writes can still invalidate
   different inputs to the request waiting for capacity. *)
let signal_wake owner = function
  | None -> No_owner
  | Some (reason, first, resolver) ->
    Option.iter (fun resolver -> Eio.Promise.resolve resolver ()) resolver;
    (match reason with
     | Narrowing.Commit -> Eio.Condition.broadcast owner.changed
     | Tick -> ());
    if first then owner.status_changed ();
    Queued
;;

let wake ?(lane_changed = false) owner reason =
  let queued =
    Stdlib.Mutex.protect owner.mutex (fun () ->
      if owner.stopped then None
      else (
        if lane_changed && owner.in_flight then owner.lane_changed <- true;
        queue owner reason))
  in
  signal_wake owner queued
;;

(* Recovery can repeat a revision. Only identical notices are redundant
   in the current pass. A bare recovery wake cannot certify continuity. *)
let wake_for_commit owner (event : Commits.event) rewrite =
  let key = event.keeper_id, event.store in
  let notice = event.revision, rewrite in
  let queued =
    Stdlib.Mutex.protect owner.mutex (fun () ->
      if owner.stopped then None
      else if owner.in_flight
              && Hashtbl.find_opt owner.in_flight_revisions key = Some notice
      then None
      else (
        if owner.in_flight then (
          Hashtbl.replace owner.in_flight_revisions key notice;
          owner.inputs <- Inputs.observe event rewrite owner.inputs);
        queue owner Narrowing.Commit))
  in
  signal_wake owner queued
;;

let realpath_offloaded path = io (fun () -> Unix.realpath path)

let reset_and_wake ~base_path =
  match realpath_offloaded base_path with
  | base_path ->
    let owner =
      Stdlib.Mutex.protect owners_mutex (fun () -> Hashtbl.find_opt owners base_path)
    in
    (match owner with
     | None -> No_owner
     | Some owner ->
       (* A new generation (RFC curator §4.3): the memory starts empty, and a
          pass in flight writes nothing more. *)
       Cross_context_mutex.with_lock owner.publication (fun () ->
         Stdlib.Mutex.protect owner.mutex (fun () ->
           owner.requests <- owner.requests + 1;
           owner.memory <- Narrowing.restart owner.memory ~requests:owner.requests));
       wake owner Narrowing.Commit)
  | exception Unix.Unix_error (error, operation, _) ->
    Unavailable (operation ^ ": " ^ Unix.error_message error)
;;

(* A prompt override is already durable when it asks for this reset.
   Protect waiting for publication as well as the mutation and wake. *)
let request ~base_path =
  match Eio_guard.execution_context () with
  | Eio_fiber -> Eio.Cancel.protect (fun () -> reset_and_wake ~base_path)
  | Non_eio -> reset_and_wake ~base_path
;;

let retry_pending_observations ~base_path =
  match realpath_offloaded base_path with
  | base_path ->
    let owner =
      Stdlib.Mutex.protect owners_mutex (fun () -> Hashtbl.find_opt owners base_path)
    in
    (match owner with
     | None -> ()
     | Some owner ->
       let pending =
         Stdlib.Mutex.protect owner.mutex (fun () ->
           observation_retry owner.last_pass && not owner.stopped)
       in
       if pending then ignore (wake owner Narrowing.Tick))
  | exception Unix.Unix_error (error, operation, _) ->
    Log.Server.warn
      "workspace curator retry identity %s: %s: %s"
      base_path
      operation
      (Unix.error_message error)
;;

(* What an operator reads to tell a pass that is working from one that waits.
   It reads the owner's state and changes nothing. *)
module Status = struct
  type t =
    { pending : bool
    ; in_flight : bool
    ; observation_retry : bool
    ; set_aside : int
    ; activity : activity
    ; current_inventory : inventory option
    ; current_progress : progress option
    ; assignment_history : assignment_history
    ; last_pass : pass option
    }

  let read ~base_path =
    match realpath_offloaded base_path with
    | exception Unix.Unix_error (error, operation, _) ->
      Error (operation ^ ": " ^ Unix.error_message error)
    | base_path ->
      let owner = Stdlib.Mutex.protect owners_mutex (fun () -> Hashtbl.find_opt owners base_path) in
      Ok
        (Option.map
           (fun (owner : owner) ->
              Stdlib.Mutex.protect owner.mutex (fun () ->
                { pending = Option.is_some owner.pending
                ; in_flight = owner.in_flight
                ; observation_retry = observation_retry owner.last_pass
                ; set_aside = List.length (Narrowing.set_aside owner.memory)
                ; activity = owner.activity
                ; current_inventory = owner.current_inventory
                ; current_progress = owner.current_progress
                ; assignment_history = owner.assignment_history
                ; last_pass = owner.last_pass
                }))
           owner)
  ;;

  let time seconds = `String (Masc_domain.iso8601_of_unix_seconds seconds)

  let cause_json ((reason : Context.gap_reason), keepers) =
    let kind = match reason with
      | Snapshot_read_failed -> "snapshot_read_failed"
      | History_read_failed -> "history_read_failed"
      | History_incomplete -> "history_incomplete"
      | Store_mismatch -> "store_mismatch"
      | Writer_busy -> "writer_busy"
      | Writer_changed -> "writer_changed"
      | Writer_stopped -> "writer_stopped"
      | Writer_offline -> "writer_offline"
      | Writer_not_started -> "writer_not_started"
      | Writer_booting -> "writer_booting"
      | Writer_retired -> "writer_retired"
      | Writer_snapshot_mismatch -> "writer_snapshot_mismatch"
      | Writer_history_mismatch -> "writer_history_mismatch"
      | Unconfirmed -> "unconfirmed"
    in
    `Assoc [ "kind", `String kind; "keepers", `Int keepers ]
  ;;

  let inventory_json = function
    | Not_collected -> `Assoc [ "kind", `String "not_collected" ]
    | Collected -> `Assoc [ "kind", `String "collected" ]
    | Partial { ordinary; source_bound; departures; causes } ->
      `Assoc
        [ "kind", `String "partial"
        ; "ordinary", `Int ordinary
        ; "source_bound", `Int source_bound
        ; "departures", `Int departures
        ; "causes", `List (List.map cause_json causes)
        ]
  ;;

  let search_problem_code : Search.problem -> string = function
    | Template_unavailable -> "template"
    | Walk_unavailable -> "walk_unavailable"
    | Walk_stopped -> "walk_stopped"
    | No_candidate -> "no_candidate"
    | Http_429 -> "http_429"
    | Candidate (Refused (Sized Input_too_large)) -> "input_limit"
    | Candidate (Refused (Sized Output_over_reserve)) -> "output_limit"
    | Candidate (Refused (Sized Window_reached)) -> "context_limit"
    | Candidate (Refused Unsized) -> "refused"
    | Candidate (Silent Not_called) -> "not_called"
    | Candidate (Silent Unavailable) -> "unavailable"
    | Candidate (Silent Busy) -> "busy"
    | Candidate (Silent Overdue) -> "timeout"
    | Candidate (Silent Lost) -> "lost"
    | Candidate (Silent (Unusable Empty_or_partial)) -> "incomplete"
    | Candidate (Silent (Unusable Not_json)) -> "not_json"
    | Candidate (Silent (Unusable Invalid_plan)) -> "invalid_plan"
  ;;

  let progress_json { subjects; confirmed } =
    `Assoc [ "subjects", `Int subjects; "confirmed", `Int confirmed ]
  ;;

  let assignment_history_json { since; confirmations } =
    let total, batches, latest = match confirmations with
      | No_assignments -> 0, 0, `Null
      | Confirmed { total; batches; last } ->
        total, batches, `Assoc [ "confirmed", `Int last.changes; "committed_at", `String last.committed_at ]
    in
    `Assoc [ "since", time since; "confirmed", `Int total; "batches", `Int batches; "latest", latest ]
  ;;

  let coverage_json (coverage : coverage) =
    let details = match Search.Problems.elements coverage.search_problems with
      | [] -> []
      | problems ->
        [ "search_problems", `List (List.map (fun p -> `String (search_problem_code p)) problems) ]
    in
    `Assoc (("original_only", `Int coverage.original_only)
            :: ("omitted_neighbors", `Int coverage.omitted_neighbors) :: details)
  ;;

  let activity_to_json = function
    | Waiting -> `Assoc [ "kind", `String "waiting" ]
    | Reading_stores { since } -> `Assoc [ "kind", `String "reading_stores"; "since", time since ]
    | Preparing_request { since; facts } ->
      `Assoc [ "kind", `String "preparing_request"; "since", time since; "facts", `Int facts ]
    | Walking_lane { since; facts; visit; stage } ->
      let stage =
        let at kind slot_id =
          `Assoc [ "kind", `String kind; "slot_id", `String slot_id ]
        in
        match stage with
        | Choosing_slot -> `Assoc [ "kind", `String "choosing" ]
        | Waiting_for_slot { queues; held_count; postponed_count } ->
          let queue (ids, (snapshot : Llm_provider.Slot_scheduler.wait_snapshot)) =
            `Assoc
              [ "slot_ids", `List (List.map (fun id -> `String id) ids)
              ; "active", `Int snapshot.usage.active
              ; "max_slots", `Int snapshot.usage.max_slots
              ; "already_waiting", `Int snapshot.usage.queue_length
              ; "queue_class", `String (Llm_provider.Admission_class.to_string snapshot.queue_class)
              ; "same_class", `Int snapshot.same_class
              ; "priority_run_limit", (match snapshot.priority_run_limit with
                  | None -> `Null
                  | Some limit -> `Int limit)
              ]
          in
          `Assoc
            [ "kind", `String "waiting_for_slot"
            ; "at_start", `Assoc
                [ "queues", `List (List.map queue queues)
                ; "held", `Int held_count
                ; "postponed", `Int postponed_count
                ]
            ]
        | Measuring_input id -> at "measuring" id
        | Dispatching_http id -> at "http" id
        | Running_client id -> at "client" id
      in
      let visit = match visit with
        | Choosing_queries -> `Assoc [ "kind", `String "search" ]
        | Classifying { other_sources; coverage } ->
          `Assoc [ "kind", `String "classify"; "other_sources", `Int other_sources;
                   "coverage", coverage_json coverage ]
      in
      `Assoc [ "kind", `String "walking_lane"; "since", time since; "facts", `Int facts;
               "visit", visit; "stage", stage ]
    | Recording_answer { since; facts } ->
      `Assoc [ "kind", `String "recording_answer"; "since", time since; "facts", `Int facts ]
  ;;

  let standing_reason = function
    | Not_resolved (Registry.Exact_lane_off _) -> "off"
    | Not_resolved (Registry.Exact_lane_unconfigured _) -> "not_configured"
    | Not_resolved (Registry.No_admitted_lane_slots _) -> "no_slots"
    | Not_published _ -> "not_published"
    | Replacement_in_progress -> "replacing"
  ;;

  let interruption = function
    | Inputs.Read_unverified -> `String "read_unverified"
    | Notice_without_proof -> `String "notice_without_proof"
    | Disconnected_notices -> `String "disconnected_notices"
    | Read_outside_chain -> `String "read_outside_chain"
    | Predecessor_mismatch -> `String "predecessor_mismatch"
  ;;

  (* The set of failed checks already contains each distinct interruption
     once. Older readers see one continuity check regardless of the count. *)
  let input_checks (first, rest) =
    let add loss (checks, breaks) =
      let simple code = `String code :: checks, breaks in
      match loss with
      | Inputs.Subject_affected -> simple "subject"
      | Neighbor_affected -> simple "neighbor"
      | Conflict_unconfirmed -> simple "conflict"
      | Previous_claims_unconfirmed -> simple "previous_claims"
      | Source_bound_committed -> simple "source_bound"
      | Continuity_unconfirmed why ->
        let checks = if List.is_empty breaks then `String "continuity" :: checks else checks in
        checks, interruption why :: breaks
    in
    let checks, breaks = List.fold_right add (first :: rest) ([], []) in
    let details = if List.is_empty breaks then [] else ["continuity_checks", `List breaks] in
    ("input_checks", `List checks) :: details
  ;;

  let step_end_to_json = function
    | Nothing_pending -> `Assoc [ "kind", `String "nothing_pending" ]
    | Not_asked standing ->
      `Assoc
        [ "kind", `String "not_asked"
        ; "reason", `String (standing_reason standing)
        ; "detail", `String (lane_standing_to_string standing)
        ]
    | Drained -> `Assoc [ "kind", `String "drained" ]
    | Withdrawn why ->
      let reason, detail = match why with
        | Read_scope_changed -> "read_scope_changed", []
        | Pass_retired -> "pass_retired", []
        | Lane_changed -> "lane_changed", []
        | Input_committed losses -> "input_committed", input_checks losses
      in
      `Assoc (("kind", `String "withdrawn") :: ("reason", `String reason) :: detail)
    | Lane_silent -> `Assoc [ "kind", `String "lane_silent" ]
    | Host_failed (step, detail) ->
      `Assoc
        [ "kind", `String "host_failed"
        ; "step", `String (host_step_to_string step)
        ; "detail", `String detail
        ]
  ;;

  let to_json (status : t) =
    `Assoc
      [ "pending", `Bool status.pending
      ; "in_flight", `Bool status.in_flight
      ; "observation_retry", `Bool status.observation_retry
      ; "set_aside", `Int status.set_aside
      ; "activity", activity_to_json status.activity
      ; "current_inventory", Json_encode.option inventory_json status.current_inventory
      ; "current_progress", Json_encode.option progress_json status.current_progress
      ; "assignment_history", assignment_history_json status.assignment_history
      ; ( "last_pass"
        , match status.last_pass with
          | None -> `Null
          | Some pass ->
            `Assoc
              [ "started_at", time pass.started_at
              ; "ended_at", time pass.ended_at
              ; "inventory", inventory_json pass.inventory
              ; "progress", Json_encode.option progress_json pass.progress
              ; "coverage", coverage_json pass.coverage
              ; ( "outcome"
                , match pass.outcome with
                  | Ended step_end ->
                    `Assoc [ "kind", `String "ended"; "classification", step_end_to_json step_end ]
                  | Raised { during; detail } ->
                    `Assoc
                      [ "kind", `String "raised"
                      ; "during", activity_to_json during
                      ; "detail", `String detail
                      ] )
              ] )
      ]
  ;;
end

(* The replay decodes every line the log holds, so it goes through {!compute}.
   The abort writes, so it stays in {!io}; it replays the log again under its
   lock. *)
let recover_startup_log ~base_path =
  let log_path = Log_store.log_path ~base_path in
  match compute (fun () -> Log_store.recover_file ~path:log_path) with
  | Error err ->
    Log.Server.warn
      "workspace curator startup log recovery read %s: %s"
      log_path
      (Log_store.error_to_string err)
  | Ok report when report.incomplete_batches = [] -> ()
  | Ok report ->
    (match
       io (fun () ->
         Log_store.abort_incomplete_batches
           ~path:log_path
           ~aborted_at:(iso8601_now ())
           ~reason:"aborted incomplete batch on curator startup recovery"
           report)
     with
     | Ok _ -> ()
     | Error err ->
       Log.Server.warn
         "workspace curator startup log abort %s: %s"
         log_path
         (Log_store.error_to_string err))
;;

(* The authorization writer cannot take the owner's mutex or suspend.
   Wake on grants too, so a newly shared store needs no further write.
   [Operator.confirm] makes the actual judgment before each dispatch. *)
let listen_for_readers ~sw owner =
  let pending = Atomic.make false and changed = Eio.Semaphore.make 0 in
  let signal () =
    if not (Atomic.exchange pending true) then Eio.Semaphore.release changed
  in
  let unsubscribe = Personal_keepers_view.subscribe_reader_changes signal in
  Eio.Switch.on_release sw unsubscribe;
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec wait () =
      Eio.Semaphore.acquire changed;
      Atomic.set pending false;
      match wake owner Narrowing.Commit with
      | Queued -> wait ()
      | No_owner | Unavailable _ -> `Stop_daemon
    in
    wait ())
;;

let start ~sw ~config =
  Eio.Switch.check sw;
  let base_path, keepers_dir =
    io (fun () ->
      let base = Unix.realpath config.Workspace.base_path in
      let raw_keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
      (* A missing directory is an inventory failure, not an empty workspace.
         Creating it here could reconcile every durable ledger member away. *)
      let keepers =
        try Unix.realpath raw_keepers with
        | Unix.Unix_error (Unix.ENOENT, _, _) -> raw_keepers
      in
      base, keepers)
  in
  let owner =
    { mutex = Stdlib.Mutex.create ()
    ; publication = Cross_context_mutex.create ()
    ; pending = Some Narrowing.Commit
    ; in_flight = false
    ; stopped = false
    ; wake = None
    ; changed = Eio.Condition.create ()
    ; status_changed = (fun () ->
        Dashboard_observation_commit.written ~base_path ~scope:`Workspace `Memory_curator)
    ; idle_checkpoint = ref ()
    ; idle_waiters = []
      (* No lane is read yet: the first pass's lane generation differs and
         starts the memory over. *)
    ; memory = Narrowing.empty { Narrowing.lane = ""; requests = 0 } ~slots:[]
    ; requests = 0
    ; activity = Waiting
    ; current_inventory = None
    ; current_progress = None
    ; assignment_history = { since = Time_compat.now (); confirmations = No_assignments }
    ; last_pass = None
    ; recorded = complete
    ; in_flight_revisions = Hashtbl.create 8
    ; inputs = Inputs.empty
    ; lane_changed = false
    }
  in
  let admitted =
    Stdlib.Mutex.protect owners_mutex (fun () ->
      if Hashtbl.mem owners base_path then false
      else (
        Hashtbl.add owners base_path owner;
        true))
  in
  if admitted then (
    listen_for_readers ~sw owner;
    let unsubscribe_commits =
      Commits.subscribe_with_rewrites (fun event rewrite ->
        if String.equal event.keepers_dir keepers_dir then ignore (wake_for_commit owner event rewrite))
    in
    let unsubscribe_lane =
      Registry.subscribe_lane_changes ~lane_id (fun () ->
        ignore (wake ~lane_changed:true owner Narrowing.Commit))
    in
    Eio.Switch.on_release sw (fun () ->
      let waiters =
        Stdlib.Mutex.protect owner.mutex (fun () ->
          owner.stopped <- true;
          owner.wake <- None;
          take_idle_waiters owner)
      in
      Eio.Condition.broadcast owner.changed;
      resolve_idle_waiters waiters;
      unsubscribe_commits ();
      unsubscribe_lane ();
      Stdlib.Mutex.protect owners_mutex (fun () -> Hashtbl.remove owners base_path);
      owner.status_changed ());
    owner.status_changed ();
    Eio.Fiber.fork_daemon ~sw (fun () ->
      (* Only the admitted owner can classify a prepared batch as abandoned.
         Run recovery in the owner's switch. Cancellation of the starter
         must not strand a registered owner between admission and fork. *)
      recover_startup_log ~base_path;
      let rec drain () =
        let next =
          Stdlib.Mutex.protect owner.mutex (fun () ->
            if owner.stopped then `Stop
            else
              match owner.pending with
              | Some woken_by ->
                owner.pending <- None;
                owner.recorded <- complete;
                owner.in_flight <- true;
                `Run woken_by
              | None ->
                let promise, resolver = Eio.Promise.create () in
                owner.wake <- Some resolver;
                `Wait promise)
        in
        match next with
        | `Stop -> ()
        | `Wait promise ->
          Eio.Promise.await promise;
          drain ()
        | `Run woken_by ->
          (try run_pass ~base_path ~owner ~woken_by
           with
           | Eio.Cancel.Cancelled _ as error -> raise error
           | exn ->
             Log.Server.error "workspace curator owner %s: %s" base_path (Printexc.to_string exn));
          let waiters =
            Stdlib.Mutex.protect owner.mutex (fun () ->
              owner.in_flight <- false;
              owner.activity <- Waiting;
              Hashtbl.clear owner.in_flight_revisions;
              owner.inputs <- Inputs.empty;
              owner.lane_changed <- false;
              if Option.is_none owner.pending then owner.idle_checkpoint <- ref ();
              take_idle_waiters owner)
          in
          owner.status_changed ();
          resolve_idle_waiters waiters;
          drain ()
      in
      drain ();
      `Stop_daemon))
;;

module For_testing = struct
  type nonrec idle_checkpoint = idle_checkpoint
  type nonrec idle_result = idle_result =
    | Owner_idle of idle_checkpoint
    | Owner_stopped
    | Owner_missing
  type snapshot =
    { pending : bool
    ; in_flight : bool
    ; observation_retry : bool
    ; stopped : bool
    ; idle_waiters : int
    ; classification : step_end option
    ; set_aside : Ledger.fact_ref list
    }

  let find ~base_path =
    let base_path = realpath_offloaded base_path in
    Stdlib.Mutex.protect owners_mutex (fun () -> Hashtbl.find_opt owners base_path)
  ;;

  let is_idle ~base_path =
    match find ~base_path with
    | None -> true
    | Some (owner : owner) ->
      Stdlib.Mutex.protect owner.mutex (fun () ->
        Option.is_none owner.pending && not owner.in_flight)
  ;;

  let publication_available ~base_path =
    match find ~base_path with
    | None -> false
    | Some (owner : owner) ->
      Option.is_some (Cross_context_mutex.try_with_lock owner.publication ignore)
  ;;

  let snapshot ~base_path =
    Option.map
      (fun (owner : owner) ->
         Stdlib.Mutex.protect owner.mutex (fun () ->
           { pending = Option.is_some owner.pending
           ; in_flight = owner.in_flight
           ; observation_retry = observation_retry owner.last_pass
           ; stopped = owner.stopped
           ; idle_waiters = List.length owner.idle_waiters
           ; classification =
               (match owner.last_pass with
                | Some { outcome = Ended step; _ } -> Some step
                | Some { outcome = Raised _; _ } | None -> None)
           ; set_aside = Narrowing.set_aside owner.memory
           }))
      (find ~base_path)
  ;;

  let await_idle ?after ~base_path () =
    Eio.Fiber.check ();
    match find ~base_path with
    | None -> Owner_missing
    | Some (owner : owner) ->
      let promise, resolver = Eio.Promise.create () in
      let ready =
        Stdlib.Mutex.protect owner.mutex (fun () ->
          if owner.stopped then Some Owner_stopped
          else if
            Option.is_none owner.pending
            && not owner.in_flight
            && match after with None -> true | Some previous -> previous != owner.idle_checkpoint
          then Some (Owner_idle owner.idle_checkpoint)
          else (
            owner.idle_waiters <- resolver :: owner.idle_waiters;
            None))
      in
      (match ready with
       | Some result -> result
       | None ->
         Fun.protect
           ~finally:(fun () ->
             Stdlib.Mutex.protect owner.mutex (fun () ->
               owner.idle_waiters <-
                 List.filter (fun waiter -> waiter != resolver) owner.idle_waiters))
           (fun () -> Eio.Promise.await promise))
  ;;

  let stop ~base_path =
    Option.iter
      (fun owner ->
         let resolver, waiters =
           Stdlib.Mutex.protect owner.mutex (fun () ->
             owner.stopped <- true;
             let resolver = owner.wake in
             owner.wake <- None;
             resolver, take_idle_waiters owner)
         in
         Eio.Condition.broadcast owner.changed;
         resolve_idle_waiters waiters;
         Option.iter (fun resolver -> Eio.Promise.resolve resolver ()) resolver)
      (find ~base_path)
  ;;
end
