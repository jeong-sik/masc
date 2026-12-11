open Result.Syntax
module R = Patchbay_fusion_receipt
module Evidence = Fusion_evidence_store
module Source = Patchbay_goal_source
module FC = Patchbay_first_class

type matching_row = No_row | One_row of Yojson.Safe.t | Conflicting_rows

let add_row previous json = match previous with
  | No_row -> One_row json
  | One_row prior when prior = json -> previous
  | One_row _ | Conflicting_rows -> Conflicting_rows

(* Recover the immutable Goal ledger row that produced this Goal ref. A
   present-day goals.json projection can describe a different criterion. *)
let goal_input ~config ~event_id (pointer : FC.payload_ref) =
  let visit current line =
    let* memory, direct, matching = current in
    let* row = Goal_event_row.ledger_row_of_line line in
    if row.goal_id <> pointer.id then Ok (memory, direct, matching) else
      let routed = Source.route ~memory row in
      let next = match routed.memory with Remember state -> state | Forget -> Source.no_memory in
      match routed.signal with
      | Some signal when signal.revision_digest = pointer.revision_digest ->
          let json = Yojson.Safe.from_string line in
          Ok (next, (if row.event_id = event_id then add_row direct json else direct), add_row matching json)
      | Some _ | None -> Ok (next, direct, matching)
  in
  match Fs_compat.fold_private_jsonl_locked_result (Goal_store.goal_events_path config)
          ~init:(Ok (Source.no_memory, No_row, No_row)) ~f:visit with
  | Private_file_succeeded window | Private_file_succeeded_with_cleanup_failure {value=window;_} ->
      (match window with
       | Fs_compat.Private_jsonl_fold.Missing -> Error "the Goal ledger is absent"
       | Present {value; _} ->
           let* _, direct, matching = value in
           (match direct, matching with
            | One_row json, _ | No_row, One_row json -> Ok json
            | Conflicting_rows, _ -> Error "the ledger contains conflicting rows for this Goal event"
            | No_row, Conflicting_rows -> Error "several Goal occurrences share this revision without a unique source event"
            | No_row, No_row -> Error "the Goal ledger has no matching revision"))
  | Private_file_failed error | Private_file_failed_with_cleanup_failure {error; _} ->
      (match error with
       | Fs_compat.Private_jsonl_fold.Snapshot_changed -> Error "the Goal ledger changed during the read"
       | Read_error why -> Error (Fs_compat.Private_jsonl_rows.error_to_string why))

let addon_action_input ~config ~event_id (pointer : FC.payload_ref) =
  let module A = Patchbay_addon_chain in
  let* request_id = A.request_of_completed_event ~event_id in
  let* row = A.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id in
  match row with
  | None -> Error "the native Add-on action receipt is absent"
  | Some r ->
      let* () = match r.phase with
        | A.Settled_pending_emit (Action_confirmed {result_revision_digest})
        | A.Emitted (Action_confirmed {result_revision_digest}) ->
            if result_revision_digest = pointer.revision_digest then Ok ()
            else Error "the confirmed Add-on action has a different revision"
        | A.Preparing_dispatch | Dispatched_to_worker
        | Settled_pending_emit (Action_aborted _) | Emitted (Action_aborted _) ->
            Error "the Add-on chain has no confirmed output at this revision" in
      let* expected = A.make_action_completed_ref ~run_id:r.run_id ~installation_id:r.installation_id
        ~action_id:r.action_id ~revision_digest:pointer.revision_digest in
      if not (FC.equal_payload_ref expected pointer) then Error "the effect targets another Add-on output"
      else
        let* json = Lane_addon_store.load_action (Lane_addon_store.of_config config)
          ~instance_id:r.instance_id ~request_id in
        match json with
        | None -> Error "the native worker result is absent"
        | Some json ->
            let* state = A.decode_lane_action_receipt ~expected_instance_id:r.instance_id ~expected_request_id:request_id json in
            (match state with
             | A.Worker_confirmed {result_json; result_revision_digest} when result_revision_digest = pointer.revision_digest -> Ok result_json
             | Worker_confirmed _ | Worker_queued | Worker_running | Worker_failed_before_effect _ | Worker_outcome_unknown _ ->
                 Error "the worker has no confirmed result with this revision")

let verification_record ~config id =
  if String.trim id = "" || Filename.basename id <> id || id = "." || id = ".."
     || String.contains id '\000' then Error "invalid verification record identity"
  else
    let* row = Verification.load_request config.Workspace.base_path id in
    if row.id = id then Ok row else Error "the retained verification request has another identity"

let find_task_record ~config ~task_id match_row =
  let field = Json_util.assoc_member_opt in
  let rec search cursor =
    match Task.History_page.read ~config ~task_id ~max_events:1 ?cursor () with
    | Error _ -> Error "the authoritative Task history cannot be read"
    | Ok page ->
        let* found = match page.events with
          | [] -> Ok None
          | [wrapped] ->
              let* event = Option.to_result ~none:"Task history has no source event" (field "event" wrapped) in
              let candidates = event :: List.filter_map (fun name -> field name event) ["details";"payload"] in
              Ok (List.find_map (match_row ~source:event) candidates)
          | _ :: _ :: _ -> Error "Task history returned more than the requested row" in
        (match found, page.next_cursor with
         | Some value, _ -> Ok value
         | None, Some next -> search (Some next)
         | None, None -> Error "the exact revision was not retained in Task history")
  in search None

let verification_input ~config (pointer : FC.payload_ref) =
  let* request = verification_record ~config pointer.id in
  let* expected = Option.to_result ~none:"unrecognized verification revision"
    (Patchbay_signal.verdict_of_string pointer.revision_digest) in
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

let task_input ~config (pointer : FC.payload_ref) =
  (* A transition revision names its closed action and a digest of that
     move's contents. A verdict instead points to its immutable submission. *)
  match String.index_opt pointer.revision_digest ':' with
  | None ->
      let* request = verification_record ~config pointer.revision_digest in
      if request.task_id = pointer.id then Ok (Verification.request_to_yojson request)
      else Error "the immutable submission belongs to another Task"
  | Some pos ->
      let action = String.sub pointer.revision_digest 0 pos in
      let* transition = Types_core.task_action_of_string action in
      let action_tag = Types_core.task_action_to_string transition in
      find_task_record ~config ~task_id:pointer.id (fun ~source:_ -> function
        | `Assoc fields when List.assoc_opt "event_family" fields = Some (`String "task_transition")
                        && List.assoc_opt "transition" fields = Some (`String action_tag)
                        && List.assoc_opt "task_id" fields = Some (`String pointer.id) ->
            let details = `Assoc (List.filter (fun (key,_) ->
              not (List.mem key ["event_family";"transition";"task_id";"agent_id"])) fields) in
            if Patchbay_revision.task_transition_revision_digest ~task_id:pointer.id ~action_tag ~details = pointer.revision_digest
            then Some (`Assoc ["task_id",`String pointer.id;"transition",`String action_tag;
                              "details",Patchbay_revision.canonicalize_json_for_digest details]) else None
        | _ -> None)

let resolve ~config ~event_id (pointer : FC.payload_ref) =
  if FC.equal_payload_ref_kind pointer.kind FC.Goal_ref then goal_input ~config ~event_id pointer
  else if FC.equal_payload_ref_kind pointer.kind FC.Fusion_run_ref then
    let+ evidence = Evidence.read_terminal ~masc_dir:(Workspace.masc_dir config)
        ~run_id:pointer.id ~expected_digest:pointer.revision_digest () in
    Evidence.terminal_record_to_yojson evidence.record
  else if FC.equal_payload_ref_kind pointer.kind FC.Verification_ref then verification_input ~config pointer
  else if FC.equal_payload_ref_kind pointer.kind FC.Task_ref then task_input ~config pointer
  else if FC.equal_payload_ref_kind pointer.kind FC.Addon_output_ref then
    addon_action_input ~config ~event_id pointer
  else Error (Printf.sprintf "the %s source exposes no retained content verified at revision %s"
    (FC.payload_ref_kind_to_string pointer.kind) pointer.revision_digest)

type prepared = Invocation of R.patchbay_fusion_invocation | Refused of Evidence.degrade_reason

let prepare ~config ~(receipt : R.receipt) (event : Patchbay_signal.trigger_envelope) =
  let rec assemble inputs = function
    | [] ->
        let prompt = Yojson.Safe.to_string (`Assoc
          ["subject", `String event.subject_key; "evidence", `List (List.rev inputs)]) in
        let+ prepared = R.build_invocation ~request_id:receipt.request_id ~patch_id:receipt.patch_id
          ~cable_id:receipt.cable_id ~preset_slug:receipt.preset_slug ~prompt in
        Invocation prepared
    | (pointer : FC.payload_ref) :: rest ->
        let kind = FC.payload_ref_kind_to_string pointer.kind in
        let resolved = try resolve ~config ~event_id:event.event_id pointer with
          | Sys_error detail -> Error detail
          | Unix.Unix_error (err, fn, arg) -> Error (fn ^ " " ^ arg ^ ": " ^ Unix.error_message err)
          | Eio.Io _ as exn -> Error (Printexc.to_string exn) in
        (match resolved with
         | Ok record ->
             let value = `Assoc ["kind", `String kind; "id", `String pointer.id;
               "revision_digest", `String pointer.revision_digest; "record", record] in
             assemble (value :: inputs) rest
         | Error detail -> Ok (Refused (Evidence.Ref_resolution_failed
               {ref_kind=kind; ref_id=pointer.id; detail})))
  in
  match event.refs with [] -> Ok (Refused Evidence.Empty_payload_refs) | refs -> assemble [] refs

type compute = base_dir:string -> sw:Eio.Switch.t -> net:Eio_context.eio_net ->
  policy:Fusion_policy.t -> invocation:R.patchbay_fusion_invocation -> Fusion_orchestrator.compute_outcome

let compute_key : compute Eio.Fiber.key = Eio.Fiber.create_key ()

let run ~config ~sw ~net ~masc_dir ~compute ~request_id =
  let* held = R.with_run_claim ~masc_dir ~request_id (fun () ->
    let* current = R.read_receipt ~masc_dir ~request_id in
    match current with
    | None -> Error ("native Fusion request disappeared: " ^ request_id)
    | Some {phase = R.Emitted _ | R.Terminal_pending_emit _; _} -> Ok ()
    | Some {phase=R.Dispatched; _} ->
        (* The execution lock is free. The previous worker did not survive,
           and the receipt/evidence pair determines its true terminal state. *)
        let+ _ = R.recover_under_claim ~masc_dir ~request_id in ()
    | Some ({phase=R.Queued event; _} as row) ->
        let* input = prepare ~config ~receipt:row event in
        let* policy = Fusion_config_loader.load ~base_path:config.Workspace.base_path in
        let* admission = R.acquire_dispatch ~masc_dir ~patch_id:row.patch_id ~cable_id:row.cable_id
          ~preset_slug:row.preset_slug ~subject_key:row.subject_key ~input_revision_digest:row.input_revision_digest in
        (match admission with
         | R.Admit_new_dispatch _ ->
             let degraded reason = let+ _ = R.record_degraded ~masc_dir ~request_id ~reason in () in
             (match input with
              | Refused reason -> degraded reason
              | Invocation invocation ->
                  (match compute ~base_dir:config.base_path ~sw ~net ~policy ~invocation with
                   | Fusion_orchestrator.Compute_denied reason -> degraded (Evidence.Gate_denied reason)
                   | Computed evidence ->
                       (match evidence.Fusion_types.judge with
                        | Ok _ -> let+ _ = R.record_settled ~masc_dir ~request_id ~evidence in ()
                        | Error (Panels_unavailable reason) -> degraded (Evidence.Panel_quorum_skipped reason)
                        | Error ((Timeout | Provider_error _ | Empty_response _ | Empty_result | Build_error _
                                 | Parse_error _ | Unknown_route _ | Route_unavailable _ | Internal_error _) as why) ->
                            degraded (Evidence.Judge_failed_terminal why))))
         | R.Skip_already_emitted _ | R.Needs_signal_reemit _ | R.Interrupted_during_prior_run _ ->
             Error ("native Fusion admission changed under its execution claim: " ^ request_id))) in
  match held with Some () | None -> Ok ()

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

let offer ~config ~patch_id ~cable_id ~preset_slug ~revision_digest event =
  let masc_dir = Workspace.masc_dir config in
  let subject_key = event.Patchbay_signal.subject_key in
  let* request_id = R.make_request_id ~patch_id ~cable_id ~preset_slug ~subject_key
      ~input_revision_digest:revision_digest in
  let* state = R.enqueue ~masc_dir ~patch_id ~cable_id ~preset_slug ~subject_key
      ~input_revision_digest:revision_digest ~event in
  match state with
  | Some {phase=R.Terminal_pending_emit _ | Emitted _; _} -> Ok (Terminal request_id)
  | Some {phase=R.Queued _ | Dispatched; _} -> wake ~config ~request_id; Ok (Pending request_id)
  | None -> Ok (Pending request_id)

let recover ~config =
  let masc_dir = Workspace.masc_dir config in
  let* ids = R.request_ids ~masc_dir in
  let rec next failure = function
    | [] -> (match failure with None -> Ok () | Some detail -> Error detail)
    | request_id :: rest ->
        let failure = match R.read_receipt ~masc_dir ~request_id with
          | Error detail -> Some (Option.value ~default:detail failure)
          | Ok (Some {phase=R.Queued _ | Dispatched; _}) -> wake ~config ~request_id; failure
          | Ok (None | Some {phase=R.Terminal_pending_emit _ | Emitted _; _}) -> failure in
        next failure rest
  in next None ids

module For_testing = struct
  let with_compute compute f = Eio.Fiber.with_binding compute_key compute f
end
