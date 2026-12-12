open Result.Syntax
module R = Patchbay_fusion_receipt
module Evidence = Fusion_evidence_store
module FC = Patchbay_first_class

(* Why a pointer gave no input. [Unresolvable]: the store answered, and the
   record is absent or not at the pointer's revision; reading again changes
   nothing, so the request ends degraded. [Unreadable]: the store gave no
   answer now (an I/O failure, a file that changed or does not read), so the
   request stays queued and the next wake reads again. *)
type failure = Unreadable of string | Unresolvable of string

let unresolvable result = Result.map_error (fun detail -> Unresolvable detail) result
let unreadable result = Result.map_error (fun detail -> Unreadable detail) result

(* What a [goal] pointer names. A Goal ledger row's pointer names a Goal
   revision. A Task or verdict event carries one [goal] pointer per linked
   Goal at the revision of its own [task] pointer
   ([Patchbay_producer.goal_pointers]): it names the link, not a Goal
   revision, and the ledger has no row for it. *)
type goal_pointer = Goal_revision | Task_goal_link of { task_id : string }

let goal_pointer ~(event : Patchbay_signal.trigger_envelope) ~goal_inputs (pointer : FC.payload_ref) =
  let frozen = List.exists (fun input -> Patchbay_goal_input.matches_ref input pointer) goal_inputs in
  let from_goal = FC.equal_module_addr event.source (FC.Mod_goal (Specific_goal pointer.id)) in
  let linking_task = List.find_opt (fun (other : FC.payload_ref) ->
      FC.equal_payload_ref_kind other.kind FC.Task_ref
      && String.equal other.revision_digest pointer.revision_digest) event.refs in
  match frozen || from_goal, linking_task with
  | true, (Some _ | None) | false, None -> Goal_revision
  | false, Some task -> Task_goal_link { task_id = task.id }

(* The producer froze these rows before acknowledging its ledger cursor.
   Direct delivery selects that occurrence; a Join supplies its retained
   contributing occurrences for the exact semantic reference. The rows travel
   in the receipt, so a failure here is never a read that could succeed
   later. *)
let goal_input ~event_id ~direct ~goal_inputs (pointer:FC.payload_ref) =
  unresolvable (
  let matching = List.filter (fun input -> Patchbay_goal_input.matches_ref input pointer) goal_inputs in
  let chosen = if direct then
      List.filter (fun (input:Patchbay_goal_input.t) -> input.event_id=event_id) matching
    else matching in
  let* chosen = Patchbay_goal_input.merge chosen in
  let* records = List.fold_left (fun result (input:Patchbay_goal_input.t) ->
    let* records = result in
    let* row = Goal_event_row.ledger_row_of_line input.row in
    if row.event_id<>input.event_id || row.goal_id<>pointer.id then Error "frozen Goal row identity changed"
    else Ok (Yojson.Safe.from_string input.row::records)) (Ok []) chosen in
  match List.rev records with
  | [] -> Error "the receiver has no producer-validated occurrence for this Goal revision"
  | [record] -> Ok record
  | records -> Ok (`Assoc ["occurrences",`List records]))

let addon_action_input ~config ~event_id (pointer : FC.payload_ref) =
  let module A = Patchbay_addon_chain in
  let* request_id = unresolvable (A.request_of_completed_event ~event_id) in
  let* row = unreadable (A.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id) in
  match row with
  | None -> Error (Unresolvable "the native Add-on action receipt is absent")
  | Some r ->
      let* () = match r.phase with
        | A.Settled_pending_emit (Action_confirmed {result_revision_digest})
        | A.Emitted (Action_confirmed {result_revision_digest}) ->
            if result_revision_digest = pointer.revision_digest then Ok ()
            else Error (Unresolvable "the confirmed Add-on action has a different revision")
        | A.Waiting_for_worker | Preparing_dispatch | Dispatched_to_worker
        | Settled_pending_emit (Action_aborted _) | Emitted (Action_aborted _) ->
            Error (Unresolvable "the Add-on chain has no confirmed output at this revision") in
      let* expected = unresolvable (A.make_action_completed_ref ~run_id:r.run_id
        ~installation_id:r.installation_id ~action_id:r.action_id ~revision_digest:pointer.revision_digest) in
      if not (FC.equal_payload_ref expected pointer) then Error (Unresolvable "the effect targets another Add-on output")
      else
        let* json = unreadable (Lane_addon_store.load_action (Lane_addon_store.of_config config)
          ~instance_id:r.instance_id ~request_id) in
        match json with
        | None -> Error (Unresolvable "the native worker result is absent")
        | Some json ->
            (* The publisher hashes the canonical result returned by Lane's
               retained-action decoder. A worker can write object keys in a
               different order. Verify its input and requester the same way. *)
            let* receipt = unresolvable (Lane_addon_action.of_json json) in
            let* () = if receipt.requester = Lane_addon_runtime.patchbay_action_requester then Ok ()
              else Error (Unresolvable "the worker receipt belongs to another requester") in
            let* state = unresolvable (A.decode_lane_action_receipt ~expected_instance_id:r.instance_id
              ~expected_request_id:request_id (Lane_addon_action.to_json receipt)) in
            (match state with
             | A.Worker_confirmed {result_json; result_revision_digest} when result_revision_digest = pointer.revision_digest -> Ok result_json
             | Worker_confirmed _ | Worker_queued | Worker_running | Worker_failed_before_effect _ | Worker_outcome_unknown _ ->
                 Error (Unresolvable "the worker has no confirmed result with this revision"))

(* The binding is the commit boundary and defines the selected lanes. Read
   the named immutable sequence, even when a newer observation is available.
   Sources can include private worker arguments and never enter the prompt. *)
let observation_input ~config ~instance_id ~sequence ~output_id (pointer : FC.payload_ref) =
  let module Store = Lane_addon_store in
  let module Types = Lane_addon_types in
  let store = Store.of_config config in
  (* Select the canonical file and authorize that same snapshot. A failed
     read of this binding or its directory leaves the request queued. *)
  let root = Store.root store in
  let path = Filename.concat root (Store.binding_path instance_id) in
  let inventory = Store.binding_inventory ~root in
  let* binding = match List.assoc_opt path inventory.issues,
                       List.assoc_opt (Filename.dirname path) inventory.issues with
    | Some detail, _ | None, Some detail -> Error (Unreadable detail)
    | None, None ->
        Option.to_result ~none:(Unresolvable "the observation has no Lane binding")
          (List.assoc_opt path inventory.records) in
  let* id,through,fields = unreadable (Store.binding_sequence binding) in
  let* () = if id = instance_id && sequence <= through then Ok ()
    else Error (Unresolvable "the Lane binding did not commit this observation") in
  let* () = unresolvable (Lane_addon_runtime.authorize_retained_read ~bindings:(List.map snd inventory.records)
      ~access:Lane_addon_sources.Operator_configuration binding) in
  let field fields key =
    match List.filter (fun (name,_) -> name = key) fields with
    | [_,value] -> Ok value
    | _ -> Error (Unresolvable ("missing or duplicate Lane binding field " ^ key)) in
  let object_field fields key =
    let* value = field fields key in
    match value with `Assoc obj -> Ok obj
    | _ -> Error (Unresolvable ("invalid Lane binding object " ^ key)) in
  let string_field fields key =
    let* value = field fields key in
    match value with `String text -> Ok text
    | _ -> Error (Unresolvable ("invalid Lane binding identifier " ^ key)) in
  let* run_id = string_field fields "run_id" in
  let* owner = object_field fields "configuration" in
  let* installation_id = string_field owner "id" in
  let* expected = unresolvable (Patchbay_addon_chain.make_observation_output_ref
      ~run_id ~installation_id ~output_id ~revision_digest:pointer.revision_digest) in
  let* () = if FC.equal_payload_ref expected pointer then Ok ()
    else Error (Unresolvable "the observation belongs to another Add-on output") in
  let* package = object_field fields "package" in
  let* ports = object_field package "outputs" in
  let* selection = field ports output_id in
  let* selection = unresolvable (Types.output_selection_of_json selection) in
  let* resources = object_field package "resources" in
  let* limit = field resources "max_reply_bytes" in
  let* max_bytes = match limit with
    | `Int bytes when bytes > 0 -> Ok bytes
    | _ -> Error (Unresolvable "invalid retained Lane output byte limit") in
  let* output = unreadable (Store.read_observation ~instance_id ~seq:sequence ~max_bytes store) in
  Ok (Types.output_to_json (Types.select_output ~instance_id selection output))

let addon_output_input ~config ~inputs ~(event:Patchbay_signal.trigger_envelope) pointer =
  let resolve (row : Patchbay_addon_input.t) =
    if row.event_id <> event.event_id && not (List.exists (fun (root:Patchbay_signal.causal_root) ->
        root.root_event_id = row.event_id) event.causes)
    then Error (Unresolvable "the Add-on occurrence is not an input of this event")
    else Eio_guard.run_in_systhread ~label:"patchbay-fusion-addon-input" (fun () ->
      match row.origin with
      | Completion -> addon_action_input ~config ~event_id:row.event_id pointer
      | Observation {instance_id;sequence;output_id} ->
          observation_input ~config ~instance_id ~sequence ~output_id pointer) in
  let matching = Patchbay_frozen_input.addons inputs |> List.filter
      (fun (row : Patchbay_addon_input.t) -> FC.equal_payload_ref row.pointer pointer) in
  match matching with
  | [] -> Error (Unresolvable "no original Add-on occurrence matches this reference")
  | [row] -> resolve row
  | rows ->
      let+ records = Lane_addon_json.traverse (fun (row : Patchbay_addon_input.t) ->
          let+ record = resolve row in
          `Assoc ["event_id",`String row.event_id; "record",record]) rows in
      `Assoc ["occurrences",`List records]

let verification_record ~config id =
  if String.trim id = "" || Filename.basename id <> id || id = "." || id = ".."
     || String.contains id '\000' then Error (Unresolvable "invalid verification record identity")
  else
    let* row = unreadable (Verification.load_request_opt config.Workspace.base_path id) in
    match row with
    | None -> Error (Unresolvable "the verification request is absent")
    | Some row when row.id = id -> Ok row
    | Some _ -> Error (Unresolvable "the retained verification request has another identity")

(* A read that did not finish, and a row or layout that does not read, give no
   answer now; the next wake reads again. A request the reader refuses is
   never answered. *)
let history_failure : Task.History_page.error -> failure = function
  | Task.History_page.Source_changed -> Unreadable "Task history changed during the read"
  | Task.History_page.Source_unavailable -> Unreadable "Task history is unavailable"
  | Task.History_page.Invalid_event { file; offset } ->
      Unreadable (Printf.sprintf "Task history row %s at %d does not read" file offset)
  | Task.History_page.Invalid_layout { entry } -> Unreadable ("Task history layout does not read at " ^ entry)
  | Task.History_page.Invalid_request -> Unresolvable "Task history refuses this Task"
  | Task.History_page.Invalid_cursor -> Unresolvable "Task history refuses its own continuation"

let find_task_record ~config ~task_id match_row =
  let field = Json_util.assoc_member_opt in
  let rec search cursor =
    match Task.History_page.read ~config ~task_id ~max_events:1 ?cursor () with
    | Error error -> Error (history_failure error)
    | Ok page ->
        let* found = match page.events with
          | [] -> Ok None
          | [wrapped] ->
              let* event = Option.to_result ~none:(Unreadable "Task history has no source event") (field "event" wrapped) in
              let candidates = event :: List.filter_map (fun name -> field name event) ["details";"payload"] in
              Ok (List.find_map (match_row ~source:event) candidates)
          | _ :: _ :: _ -> Error (Unreadable "Task history returned more than the requested row") in
        (match found, page.next_cursor with
         | Some value, _ -> Ok value
         | None, Some next -> search (Some next)
         | None, None -> Error (Unresolvable "the exact revision was not retained in Task history"))
  in search None

let verification_history ~config ~(request:Verification.verification_request) ~expected
    (pointer : FC.payload_ref) =
  let field = Json_util.assoc_member_opt in
  let authoritative source =
    match Workspace_task_loop_event.of_json source with
    | Event (Verdict {task_id; verdict; _}) ->
        task_id = request.task_id && Masc_domain.Completion_verdict_tag.to_string verdict = pointer.revision_digest
    | Event (Transition _) | Not_a_loop_row | Unreadable_loop_row ->
        let activity = match expected with
          | Patchbay_signal.Verdict_approved -> Event_kind.Task.Approved
          | Verdict_rejected -> Event_kind.Task.Rejected in
        field "kind" source = Some (`String (Event_kind.Task.to_string activity))
        && Option.bind (field "subject" source) (field "id") = Some (`String request.task_id)
  in
  find_task_record ~config ~task_id:request.task_id (fun ~source row ->
    match field "verification_id" row, field "verdict" row with
    | Some (`String id), Some (`String verdict) when id = request.id && authoritative source
          && Option.equal Patchbay_signal.equal_verdict (Patchbay_signal.verdict_of_string verdict) (Some expected) ->
        Some (`Assoc ["request",Verification.request_to_yojson request; "verdict",row])
    | _ -> None)

(* The Task commit precedes its activity and audit projections. A receiver
   already holding the decision must never depend on either projection. *)
let retained_decision ~(request:Verification.verification_request) ~expected
    (row:Patchbay_task_input.evidence) =
  let agrees producer verdict =
    String.equal producer request.worker
    && Option.fold ~none:true ~some:(Patchbay_signal.equal_verdict verdict) expected in
  let matches = match row.work with
    | Approved producer -> agrees producer Verdict_approved
    | Rejected producer -> agrees producer Verdict_rejected
    | Created | Claimed | Started | Submitted | Cancelled | Released | Completed -> false in
  if matches && row.task = request.task_id && row.occurrence = request.id && row.revision = request.id
  then Ok (`Assoc ["request",Verification.request_to_yojson request;
                   "verdict",Patchbay_task_input.contents row])
  else Error (Unresolvable "the retained verdict disagrees with its verification request")

let verification_input ~config ~inputs (pointer : FC.payload_ref) =
  let* request = verification_record ~config pointer.id in
  let* expected = Option.to_result ~none:(Unresolvable "unrecognized verification revision")
    (Patchbay_signal.verdict_of_string pointer.revision_digest) in
  match List.find_opt (fun (row:Patchbay_task_input.evidence) -> row.occurrence = request.id)
      (Patchbay_frozen_input.tasks inputs) with
  | None -> verification_history ~config ~request ~expected pointer
  | Some row -> retained_decision ~request ~expected:(Some expected) row

(* What a [task] pointer's revision names, read back from the forms
   [Patchbay_revision] writes: a verdict points to its immutable submission,
   a creation and a move each name a tag before their digest. *)
type task_revision =
  | Submission of string
  | Creation
  | Transition of Masc_domain.task_action

let task_revision (pointer : FC.payload_ref) =
  match String.index_opt pointer.revision_digest ':' with
  | None -> Ok (Submission pointer.revision_digest)
  | Some pos ->
      let tag = String.sub pointer.revision_digest 0 pos in
      if String.equal tag Patchbay_revision.task_created_action_tag then Ok Creation
      else Shared_types.Task_action.of_string tag
           |> Option.map (fun action -> Transition action)
           |> Option.to_result ~none:("unknown committed Task action: " ^ tag)

let task_input ~config ~(event:Patchbay_signal.trigger_envelope) ~inputs (pointer : FC.payload_ref) =
  let* revision = unresolvable (task_revision pointer) in
  let matching = List.filter (fun (row:Patchbay_task_input.evidence) ->
      Patchbay_frozen_input.matches_ref (Task row) pointer
      && (not (FC.equal_module_addr event.source Mod_tasks) || event.event_id=row.occurrence))
      (Patchbay_frozen_input.tasks inputs) in
  let* retained = match matching with
    | [] -> Ok None
    | first :: rest ->
        if List.for_all (fun (other:Patchbay_task_input.evidence) -> other.details=first.details) rest
        then Ok (Some first)
        else Error (Unresolvable "one Task revision has conflicting canonical evidence") in
  match revision with
  | Submission verification_id ->
      let* request = verification_record ~config verification_id in
      if request.task_id <> pointer.id then
        Error (Unresolvable "the immutable submission belongs to another Task")
      else
        (* A completed action carries just its Task subject. A direct verdict
           has a separate verification pointer that resolves the decision. *)
        let separate = List.exists (fun (p:FC.payload_ref) ->
            FC.equal_payload_ref_kind p.kind Verification_ref && p.id = verification_id) event.refs in
        (match retained with
         | Some row when not separate -> retained_decision ~request ~expected:None row
         | Some _ | None -> Ok (Verification.request_to_yojson request))
  | Creation ->
      if not (String.equal pointer.revision_digest
                (Patchbay_revision.task_created_revision_digest ~task_id:pointer.id))
      then Error (Unresolvable "the creation revision names another Task")
      else (match retained with
      | Some created -> Ok (`Assoc ["task_id", `String pointer.id; "created", Patchbay_task_input.contents created])
      | None ->
        let field = Json_util.assoc_member_opt in
        let created = `String (Event_kind.Task.to_string Event_kind.Task.Created) in
        find_task_record ~config ~task_id:pointer.id (fun ~source _ ->
          if field "kind" source = Some created
             && Option.bind (field "subject" source) (field "id") = Some (`String pointer.id)
          then Some (`Assoc ["task_id",`String pointer.id;"created",source]) else None))
  | Transition action ->
      (match retained with
       | Some record -> Ok (Patchbay_task_input.contents record)
       | None ->
           let action_tag = Masc_domain.task_action_to_string action in
           let accept details = Patchbay_revision.task_transition_revision_digest ~task_id:pointer.id
               ~action_tag ~details = pointer.revision_digest in
           let* found = unreadable (Audit_log.find_task_transition_details config ~task_id:pointer.id
                                       ~transition:action ~accept) in
           match found with
           | Some details -> Ok (`Assoc ["task_id", `String pointer.id; "transition", `String action_tag;
                                  "details", Patchbay_revision.canonicalize_json_for_digest details])
           | None -> Error (Unresolvable "no retained Task observation proves this transition revision"))

let resolve ~config ~(event:Patchbay_signal.trigger_envelope) ~inputs (pointer : FC.payload_ref) =
  let goal_inputs = Patchbay_frozen_input.goals inputs in
  let event_id = event.event_id in
  let kind = FC.payload_ref_kind_to_string pointer.kind in
  let item record = `Assoc ["kind", `String kind; "id", `String pointer.id;
    "revision_digest", `String pointer.revision_digest; "record", record] in
  match pointer.kind with
  | FC.Goal_ref ->
      (match goal_pointer ~event ~goal_inputs pointer with
       | Task_goal_link { task_id } ->
           Ok (`Assoc ["kind", `String kind; "id", `String pointer.id; "linked_task", `String task_id])
       | Goal_revision ->
           let+ record = goal_input ~event_id
               ~direct:(FC.equal_module_addr event.source (FC.Mod_goal (Specific_goal pointer.id))) ~goal_inputs pointer in
           item record)
  | FC.Fusion_run_ref ->
      let* evidence = unreadable (Evidence.read_terminal_opt ~masc_dir:(Workspace.masc_dir config)
          ~run_id:pointer.id ()) in
      (match evidence with
       | None -> Error (Unresolvable "the Fusion evidence is absent")
       | Some evidence when String.equal evidence.revision_digest pointer.revision_digest ->
           Ok (item (Evidence.terminal_record_to_yojson evidence.record))
       | Some _ -> Error (Unresolvable "the Fusion evidence has another revision"))
  | FC.Verification_ref -> Result.map item (verification_input ~config ~inputs pointer)
  | FC.Task_ref -> Result.map item (task_input ~config ~event ~inputs pointer)
  | FC.Addon_output_ref ->
      let* webhook = unreadable (Lane_webhook_ingress_store.read_event_ref
        ~decode:Lane_webhook_wire.payload ~config ~event pointer) in
      (match webhook with
       | Some record -> Ok (item record)
       | None -> Result.map item (addon_output_input ~config ~inputs ~event pointer))
  | FC.Board_post_ref | FC.Schedule_occurrence_ref ->
      Error (Unresolvable (Printf.sprintf "the %s source exposes no retained content verified at revision %s"
        kind pointer.revision_digest))

type prepared = Invocation of R.patchbay_fusion_invocation | Refused of Evidence.degrade_reason

(* [Error] leaves the request queued: a store gave no answer now, and the next
   wake reads again. [Refused] ends it degraded. *)
let prepare ~config ~inputs ~(receipt : R.receipt) (event : Patchbay_signal.trigger_envelope) =
  let rec assemble records = function
    | [] ->
        let prompt = Yojson.Safe.to_string (`Assoc
          ["subject", `String event.subject_key; "evidence", `List (List.rev records)]) in
        let+ prepared = R.build_invocation ~request_id:receipt.request_id ~patch_id:receipt.patch_id
          ~cable_id:receipt.cable_id ~preset_slug:receipt.preset_slug ~prompt in
        Invocation prepared
    | (pointer : FC.payload_ref) :: rest ->
        let kind = FC.payload_ref_kind_to_string pointer.kind in
        let resolved = try resolve ~config ~event ~inputs pointer with
          | Sys_error detail -> Error (Unreadable detail)
          | Unix.Unix_error (err, fn, arg) -> Error (Unreadable (fn ^ " " ^ arg ^ ": " ^ Unix.error_message err))
          | Eio.Io _ as exn -> Error (Unreadable (Printexc.to_string exn)) in
        (match resolved with
         | Ok value -> assemble (value :: records) rest
         | Error (Unreadable detail) ->
             Error (Printf.sprintf "the %s %s cannot be read now: %s" kind pointer.id detail)
         | Error (Unresolvable detail) -> Ok (Refused (Evidence.Ref_resolution_failed
               {ref_kind=kind; ref_id=pointer.id; detail})))
  in
  match event.refs with [] -> Ok (Refused Evidence.Empty_payload_refs) | refs -> assemble [] refs

type compute = base_dir:string -> sw:Eio.Switch.t -> net:Eio_context.eio_net ->
  policy:Fusion_policy.t -> invocation:R.patchbay_fusion_invocation -> Fusion_orchestrator.compute_outcome

let compute_key : compute Eio.Fiber.key = Eio.Fiber.create_key ()

type graph_compute = base_dir:string -> sw:Eio.Switch.t -> net:Eio_context.eio_net ->
  policy:Fusion_policy.t -> graph:Fusion_seat_graph.t -> invocation:R.patchbay_fusion_invocation ->
  (Fusion_orchestrator.compute_outcome, Fusion_seat_graph.error) result

let graph_compute_key : graph_compute Eio.Fiber.key = Eio.Fiber.create_key ()


type terminal_receiver = {
  receive : config:Workspace.config -> subject_inputs:Patchbay_frozen_input.t list ->
    Patchbay_signal.trigger_envelope -> (bool,string) result;
  forget : config:Workspace.config -> event_id:string -> (unit,string) result;
  after_release : config:Workspace.config -> event_id:string -> (unit,string) result;
}

let terminal_receiver = Atomic.make {
  receive=(fun ~config:_ ~subject_inputs:_ _ -> Error "Fusion terminal receiver is not installed");
  forget=(fun ~config:_ ~event_id:_ -> Error "Fusion terminal receiver is not installed");
  after_release=(fun ~config:_ ~event_id:_ -> Error "Fusion terminal receiver is not installed");
}
let install_terminal_receiver ~receive ~forget ~after_release = Atomic.set terminal_receiver {receive;forget;after_release}
let terminal_ack_key : (bool -> (unit,string) result) Eio.Fiber.key = Eio.Fiber.create_key ()
let observe_terminal_ack acknowledged =
  match Eio_guard.execution_context () with
  | Non_eio -> Ok ()
  | Eio_fiber ->
      match Eio.Fiber.get terminal_ack_key with
      | None -> Ok ()
      | Some observe -> observe acknowledged

let acknowledge_terminal ~config (event:Patchbay_signal.trigger_envelope) =
  let* pointer = match event.refs with
    | [pointer] when Patchbay_signal.is_fusion_terminal event
                    && FC.equal_payload_ref_kind pointer.kind FC.Fusion_run_ref -> Ok pointer
    | [] | [_] | _::_::_ -> Error "Fusion ACK requires one original terminal evidence reference" in
  let request_id = pointer.id in
  let* () = if event.event_id = R.terminal_event_id request_id then Ok ()
    else Error "Fusion ACK has another terminal event identity" in
  let masc_dir = Workspace.masc_dir config in
  let validate_terminal () =
    let* current = R.read_receipt ~masc_dir ~request_id in
    let* row = Option.to_result ~none:"Fusion ACK receipt is absent" current in
    let* preset = FC.validate_slug row.preset_slug in
    let* () = if event.subject_key = row.subject_key && FC.equal_module_addr event.source (FC.Mod_fusion preset)
      then Ok () else Error "Fusion ACK has another source or subject" in
    let* port,digest = match row.phase with
      | R.Terminal_pending_emit {port;evidence_revision_digest} | Emitted {port;evidence_revision_digest} ->
          Ok (port,evidence_revision_digest)
      | Queued _ | Dispatched -> Error "Fusion ACK precedes terminal evidence" in
    let output = match port with R.Emit_settled -> FC.Out_fusion_settled | Emit_degraded -> FC.Out_fusion_degraded in
    if pointer.revision_digest = digest && Patchbay_signal.out_port_matches_fact output event.fact
    then Ok () else Error "Fusion ACK has another result or evidence revision" in
  let commit () =
    let* () = validate_terminal () in
    let* _ = R.mark_emitted ~masc_dir ~request_id in
    (Atomic.get terminal_receiver).forget ~config ~event_id:event.event_id in
  let* claimed = R.with_run_claim ~masc_dir ~request_id commit in
  match claimed with Some () | None -> Ok ()

let publish_terminal ~config ~masc_dir ~request_id =
  let receiver = Atomic.get terminal_receiver in
  let* pending = R.recover_under_claim ~masc_dir ~request_id in
  let* current = R.read_receipt ~masc_dir ~request_id in
  match pending,current with
  | None,Some {phase=R.Emitted _;_} ->
      receiver.forget ~config ~event_id:(R.terminal_event_id request_id)
  | None,Some {phase=R.Queued _;_} -> Ok ()
  | Some terminal,Some row ->
      let subject_ref = Option.bind row.source_event Patchbay_engine.subject_pointer in
      let original_causes = Option.fold ~none:[] ~some:Patchbay_engine.roots_of_event row.source_event in
      let* preset = FC.validate_slug row.preset_slug in
      let result = match terminal.R.port with
        | R.Emit_settled -> Patchbay_signal.Fusion_settled
        | Emit_degraded -> Patchbay_signal.Fusion_degraded in
      let event_id = R.terminal_event_id request_id in
      let output_ref : FC.payload_ref = {kind=FC.Fusion_run_ref;id=request_id;
        revision_digest=terminal.evidence_revision_digest} in
      let event = Patchbay_producer.envelope (Patchbay_producer.Fusion_finished {
        event_id;preset;subject_key=row.subject_key;result;
        subject_ref;output_ref;
        causes=Patchbay_signal.derived_output_causes ~parents:original_causes
          ~event_id ~revision_digest:terminal.evidence_revision_digest}) in
      let* acknowledged = receiver.receive ~config ~subject_inputs:row.subject_inputs event in
      let* () = observe_terminal_ack acknowledged in
      if not acknowledged then Ok () else
      let* _ = R.mark_emitted ~masc_dir ~request_id in
      receiver.forget ~config ~event_id
  | Some _,None -> Error ("Fusion terminal receipt disappeared: " ^ request_id)
  | None,None -> Error ("Fusion terminal receipt disappeared: " ^ request_id)
  | None,Some {phase=R.Dispatched | R.Terminal_pending_emit _;_} ->
      Error ("Fusion terminal recovery returned no evidence: " ^ request_id)

let run ~config ~sw ~net ~masc_dir ~compute ~request_id =
  let* held = R.with_run_claim ~masc_dir ~request_id (fun () ->
    let* current = R.read_receipt ~masc_dir ~request_id in
    let* () = match current with
    | None -> Error ("native Fusion request disappeared: " ^ request_id)
    | Some {phase = R.Emitted _ | R.Terminal_pending_emit _; _} -> Ok ()
    | Some {phase=R.Dispatched; _} ->
        (* The execution lock is free. The previous worker did not survive,
           and the receipt/evidence pair determines its true terminal state. *)
        let+ _ = R.recover_under_claim ~masc_dir ~request_id in ()
    | Some ({phase=R.Queued {event;inputs}; _} as row) ->
        let* input = prepare ~config ~inputs ~receipt:row event in
        let* policy = Fusion_config_loader.load ~base_path:config.Workspace.base_path in
        let* admission = R.acquire_dispatch ~masc_dir ~patch_id:row.patch_id ~cable_id:row.cable_id
          ~preset_slug:row.preset_slug ~subject_key:row.subject_key ~input_revision_digest:row.input_revision_digest in
        (match admission with
         | R.Admit_new_dispatch _ ->
             let degraded reason = let+ _ = R.record_degraded ~masc_dir ~request_id ~reason in () in
             (match input with
              | Refused reason -> degraded reason
              | Invocation invocation ->
                  let outcome =
                    let selected = Result.bind (FC.validate_slug row.preset_slug)
                        (Patchbay_fusion_wiring.lookup_profile ~policy) in
                    match selected, row.graph with
                    | Error detail, _ -> Error (Fusion_seat_graph.Profile_unavailable detail)
                    | Ok None, Some _ ->
                        Error (Fusion_seat_graph.Profile_unavailable ("unknown Fusion profile: " ^ row.preset_slug))
                    | Ok resolved, graph ->
                        let invocation = match resolved with
                          | Some selected -> R.with_configured_preset invocation selected
                          | None -> invocation in
                        match graph with
                        | None -> Ok (compute ~base_dir:config.base_path ~sw ~net ~policy ~invocation)
                        | Some graph ->
                            let compute_graph = Eio.Fiber.get graph_compute_key
                              |> Option.value ~default:Fusion_orchestrator.compute_graph_for_patch in
                            compute_graph ~base_dir:config.base_path ~sw ~net ~policy ~graph ~invocation in
                  (match outcome with
                   | Error (Fusion_seat_graph.Policy_denied reason)
                   | Ok (Fusion_orchestrator.Compute_denied reason) -> degraded (Evidence.Gate_denied reason)
                   | Error ((Profile_unavailable _ | Unknown_seat _ | Invalid_cable _ | Duplicate_cable _ | Cycle _
                            | Missing_output | Multiple_outputs | Unreachable_output
                            | Panel_results_mismatch _) as reason) ->
                       degraded (Evidence.Invalid_seat_graph (Fusion_seat_graph.error_to_string reason))
                   | Ok (Computed evidence) ->
                       (match evidence.Fusion_types.judge with
                        | Ok _ -> let+ _ = R.record_settled ~masc_dir ~request_id ~evidence in ()
                        | Error (Panels_unavailable reason) -> degraded (Evidence.Panel_quorum_skipped reason)
                        | Error ((Timeout | Provider_error _ | Empty_response _ | Empty_result | Build_error _
                                 | Parse_error _ | Unknown_route _ | Route_unavailable _ | Internal_error _) as why) ->
                            degraded (Evidence.Judge_failed_terminal why))))
         | R.Skip_already_emitted _ | R.Needs_signal_reemit _ | R.Interrupted_during_prior_run _ ->
             Error ("native Fusion admission changed under its execution claim: " ^ request_id)) in
    publish_terminal ~config ~masc_dir ~request_id) in
  match held with
  | None -> Ok ()
  | Some () ->
      (* The last receiver may have completed while [receive] returned an
         earlier snapshot. Its durable ACK is checked after the actual claim
         release, including an ACK written by another process. No re-enqueue
         or model invocation is needed, and a live publisher never blocks it. *)
      (Atomic.get terminal_receiver).after_release ~config ~event_id:(R.terminal_event_id request_id)

let wake ~config ~request_id =
  let context = Eio_guard.execution_context () in
  let compute = match context with
    | Eio_guard.Eio_fiber ->
        Option.value ~default:Fusion_orchestrator.compute_for_patch (Eio.Fiber.get compute_key)
    | Non_eio -> Fusion_orchestrator.compute_for_patch in
  let start sw net =
    Eio.Fiber.yield ();
    match run ~config ~sw ~net ~masc_dir:(Workspace.masc_dir config) ~compute ~request_id with
    | Ok () -> ()
    | Error detail -> Log.Misc.warn "Patchbay Fusion %s remains recoverable: %s" request_id detail
    | exception exn ->
        Llm_provider.Reserved_exn.reraise_if_reserved exn;
        Log.Misc.warn "Patchbay Fusion %s interrupted: %s" request_id (Printexc.to_string exn) in
  match Eio_context.get_net_opt (), Eio_context.get_owner_root_switch_opt (), Eio_context.owner_post () with
  | Some net, Some sw, _ when context = Eio_guard.Eio_fiber ->
      Eio.Fiber.fork ~sw (fun () -> start sw net)
  | Some net, None, Some post ->
      post (fun () -> Option.iter (fun sw -> start sw net) (Eio_context.get_owner_root_switch_opt ()))
  | None, _, _ | Some _, Some _, _ | Some _, None, None -> ()

type delivery = Pending of string | Terminal of string

let offer ?graph ~config ~patch_id ~cable_id ~preset_slug ~revision_digest ~inputs event =
  let revision_digest = R.revision_for_wiring ~graph revision_digest in
  let masc_dir = Workspace.masc_dir config in
  let subject_key = event.Patchbay_signal.subject_key in
  let* request_id = R.make_request_id ~patch_id ~cable_id ~preset_slug ~subject_key
      ~input_revision_digest:revision_digest in
  let* state = R.enqueue_for_graph ~graph ~masc_dir ~patch_id ~cable_id ~preset_slug ~subject_key
      ~input_revision_digest:revision_digest ~inputs ~event in
  match state with
  | Some {phase=R.Emitted _; _} -> wake ~config ~request_id; Ok (Terminal request_id)
  | Some {phase=R.Queued _ | Dispatched | Terminal_pending_emit _; _} ->
      (* Keep the original engine obligation until the result has reached its
         receivers. A failed first publication can then resume on normal retry. *)
      wake ~config ~request_id;
      Ok (Pending request_id)
  | None -> Ok (Pending request_id)

let recover ~config =
  let masc_dir = Workspace.masc_dir config in
  let* ids = R.request_ids ~masc_dir in
  let rec next failure = function
    | [] -> (match failure with None -> Ok () | Some detail -> Error detail)
    | request_id :: rest ->
        let failure = match R.read_receipt ~masc_dir ~request_id with
          | Error detail -> Some (Option.value ~default:detail failure)
          | Ok (Some _) -> wake ~config ~request_id; failure
          | Ok None -> failure in
        next failure rest
  in next None ids

module For_testing = struct
  let with_terminal_ack observe f = Eio.Fiber.with_binding terminal_ack_key observe f
  let with_compute compute f = Eio.Fiber.with_binding compute_key compute f
  let with_graph_compute compute f = Eio.Fiber.with_binding graph_compute_key compute f

  let run_once ~config ~sw ~net ~compute ~request_id =
    run ~config ~sw ~net ~masc_dir:(Workspace.masc_dir config) ~compute ~request_id
end
