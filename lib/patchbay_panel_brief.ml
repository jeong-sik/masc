module FC = Patchbay_first_class

type cause =
  | Record_absent
  | Record_unreadable
  | Kind_unread

let cause_to_string = function
  | Record_absent -> "no record is stored under this id"
  | Record_unreadable -> "the record could not be read"
  | Kind_unread -> "nothing reads this kind of pointer as text"

type unread = { pointer : FC.payload_ref; cause : cause }

(* What one pointer gives the prompt. *)
type part =
  | Text of string
  | Name_only

(* Project the same two lists a Task reader sees. The other contract
   fields describe internal checks, and a handoff is private to its reader. *)
let task_criteria (task : Masc_domain.task) =
  let lines name = function
    | [] -> []
    | items -> [ name, `List (List.map (fun item -> `String item) items) ]
  in
  match task.contract with
  | None -> []
  | Some contract ->
      lines "completion_contract" contract.completion_contract
      @ lines "required_evidence" contract.required_evidence

(* The Task holds the flaws. Its outbox row holds the reason, even when
   the reviewer did not enumerate any flaws. Join only the named verdict. *)
let task_rejection ~(event : Patchbay_signal.trigger_envelope)
    ~(pointer : FC.payload_ref) ~(rejection : Patchbay_task_input.rejection option)
    (task : Masc_domain.task) =
  let verification_id = pointer.revision_digest in
  let names_verification (reference : FC.payload_ref) =
    reference.kind = FC.Verification_ref
    && String.equal reference.id verification_id
    && String.equal reference.revision_digest
         (Patchbay_signal.verdict_to_string Patchbay_signal.Verdict_rejected)
  in
  if Patchbay_signal.out_port_matches_fact FC.Out_verdict_rejected event.fact
     && String.equal event.subject_key task.id
     && List.exists names_verification event.refs
  then
    let reason =
      match rejection with
      | Some row when String.equal row.rejected_task task.id
                      && String.equal row.verification_id verification_id
                      && String.equal event.event_id verification_id ->
          [ "reason", `String row.reason ]
      | Some _ | None -> []
    in
    let flaws =
      match
        List.find_opt
          (fun (row : Masc_domain.Flaw_rejection.t) ->
            String.equal row.verification_id verification_id)
          task.flaw_rejections
      with
      | Some row -> [ "flaws", Rejection_flaws.to_yojson row.flaws ]
      | None -> []
    in
    (match reason @ flaws with
     | [] -> []
     | fields -> [ "rejection", `Assoc (("verification_id", `String verification_id) :: fields) ])
  else []

let task_text ~event ~pointer ~rejection (task : Masc_domain.task) =
  let summary =
    Printf.sprintf "Task %s: %s\nStatus: %s\n%s" task.id task.title
      (Masc_domain.task_status_to_string task.task_status)
      task.description
  in
  match task_criteria task @ task_rejection ~event ~pointer ~rejection task with
  | [] -> summary
  | facts -> summary ^ "\nTask review\n" ^ Yojson.Safe.to_string (`Assoc facts)

(* The verdict on the criterion the Goal has now. A request still waiting and a
   verdict on an earlier criterion say nothing here. *)
let goal_proof_text ~config (goal : Goal_store.goal) =
  match Goal_verification.get_record_authoritative config ~goal_id:goal.id with
  | Error detail -> "\nProof verdict could not be read: " ^ detail
  | Ok None -> ""
  | Ok (Some (record : Goal_verification.record)) -> (
      match Goal_verification.relation_for_goal ~goal record with
      | Goal_verification.Stale_criterion -> ""
      | Goal_verification.Current -> (
          match record.completion with
          | Goal_verification.Completion_idle
          | Goal_verification.Proof_pending _ ->
              ""
          | Goal_verification.Proof_proven verdict
          | Goal_verification.Proof_refuted verdict
          | Goal_verification.Human_confirmed (verdict, _) -> (
              match verdict.outcome with
              | Goal_verification.Proven ->
                  "\nProof verdict: passed at " ^ verdict.recorded_at
              | Goal_verification.Refuted { reason } ->
                  Printf.sprintf
                    "\nProof verdict: refuted at %s\nVerifier's reason: %s"
                    verdict.recorded_at reason)))

let goal_text ~config (goal : Goal_store.goal) =
  let note =
    match goal.last_review_note with
    | Some note -> "\nLatest transition note: " ^ note
    | None -> ""
  in
  Printf.sprintf "Goal %s: %s\nPhase: %s\nMeasure: %s\nProcedure: %s%s%s"
    goal.id goal.title
    (Goal_phase.to_string goal.phase)
    (Yojson.Safe.to_string (Goal_measure.to_yojson goal.measure))
    goal.procedure note
    (goal_proof_text ~config goal)

let post_text ~post_id (post : Board.post) (comments : Board.comment list) =
  let comment_text (comment : Board.comment) =
    Printf.sprintf "Comment by %s:\n%s"
      (Board.Agent_id.to_string comment.author)
      comment.content
  in
  let page = Board.Comment_page.newest comments in
  let left_out =
    if page.offset = 0 then []
    else
      [ Printf.sprintf
          "The %d oldest of %d comments are not included here. \
           masc_board_post_get reads them."
          page.offset page.total ]
  in
  String.concat "\n\n"
    (Printf.sprintf "Board post %s by %s: %s\n%s" post_id
       (Board.Agent_id.to_string post.author)
       post.title post.body
    :: (left_out @ List.map comment_text page.items))

let webhook_text ~(pointer : FC.payload_ref) record =
  Printf.sprintf "Webhook %s received:\n%s" pointer.id
    (Yojson.Safe.pretty_to_string record)

let addon_text ~(pointer : FC.payload_ref) record =
  Printf.sprintf "Add-on output %s:\n%s" pointer.id
    (Yojson.Safe.pretty_to_string record)

(* The question as the add-on asked it. The reader answers in free text, so the
   schema the host checks the answer against is part of the question. *)
let exact_request_text ~(pointer : FC.payload_ref)
    ({ request; schema } : Patchbay_addon_evidence.asked) =
  let turn = function
    | Lane_addon_exact.User { text; images = [] } -> Ok ("user:\n" ^ text)
    | Lane_addon_exact.User { text = _; images = _ :: _ } ->
        (* A reader given text alone would answer about a picture it never
           saw. *)
        Error "a message holds images, and only text is given here"
    | Lane_addon_exact.Assistant text -> Ok ("assistant:\n" ^ text)
  in
  let open Result.Syntax in
  let+ turns =
    List.fold_left
      (fun turns message ->
        let* turns = turns in
        let+ turn = turn message in
        turn :: turns)
      (Ok []) request.messages
    |> Result.map List.rev
  in
  let system =
    match request.system with
    | None -> []
    | Some system -> [ "system:\n" ^ system ]
  in
  String.concat "\n\n"
    (Printf.sprintf "Exact request %s asks for %s." pointer.id request.output
     :: system
    @ turns
    @ [ "The answer is one JSON value of this schema:\n"
        ^ Yojson.Safe.pretty_to_string schema ])

let walk_text (answer : Patch_walk_answer_store.answer) =
  Printf.sprintf "Answer of walk %s:\n%s"
    (FC.slug_to_string answer.answer_ref.key.walk_id)
    answer.body

let check_text (run : Keeper_check_run_record.run)
    (completion : Keeper_check_run_record.completion) =
  Printf.sprintf "%s\nIt checked: %s"
    (Keeper_check_run_wake.sentence run completion)
    (String.concat ", " run.registration.artifacts)

let board_reader = Masc_board_handlers.Board_access.Anonymous

let board_cause ~(pointer : FC.payload_ref) = function
  | Board.Read_post_not_found (_ : string)
  | Board.Read_invalid_id (_ : string)
  | Board.Read_comment_not_found (_ : string) ->
      Record_absent
  | Board.Read_source_unavailable (_ : Board.board_error) as error ->
      Log.Keeper.warn "patchbay_panel_brief: board post %s not read: %s"
        pointer.id
        (Board.show_board_read_error error);
      Record_unreadable

let panel_result ~masc_dir (event:Patchbay_signal.trigger_envelope) (pointer:FC.payload_ref) =
  let open Result.Syntax in
  let* terminal = Patchbay_panel_delivery.of_event event
    |> Option.to_result ~none:"the event is not a model flow result" in
  if event.refs <> [pointer] then Error "the result pointer does not belong to the event"
  else
    let* recorded = Patchbay_panel_delivery.read ~masc_dir terminal in
    match recorded with
    | None -> Ok None
    | Some body ->
        let+ answer = Panel_evidence_store.selected_text body in
        Some answer

let read_pointer ~(config : Workspace.config) ~rejection
    ~(event : Patchbay_signal.trigger_envelope) (pointer : FC.payload_ref) :
    (part, cause) result =
  match pointer.kind with
  | FC.Task_ref -> (
      (* A queued event can outlive the Task's stay in the backlog. *)
      match Workspace.read_task_inspection_r config ~task_id:pointer.id with
      | Ok (Workspace.Inspected_task { task; _ }) ->
          Ok (Text (task_text ~event ~pointer ~rejection task))
      | Ok (Workspace.Task_unobserved | Workspace.Task_deletion_recorded _) ->
          Error Record_absent
      | Error detail ->
          Log.Keeper.warn "patchbay_panel_brief: Task %s not read: %s"
            pointer.id detail;
          Error Record_unreadable)
  | FC.Goal_ref -> (
      match Goal_store.find_goal config ~goal_id:pointer.id with
      | Goal_store.Goal_found goal -> Ok (Text (goal_text ~config goal))
      | Goal_store.Goal_absent -> Error Record_absent
      | Goal_store.Store_unavailable unavailable ->
          Log.Keeper.warn "patchbay_panel_brief: goal %s not read: %s"
            pointer.id
            (Goal_store.unavailable_to_string unavailable);
          Error Record_unreadable)
  | FC.Board_post_ref -> (
      let post_id = Patchbay_producer.board_pointer_post_id pointer.id in
      match Board_dispatch.read_post ~reader:board_reader ~post_id with
      | Error error -> Error (board_cause ~pointer error)
      | Ok post -> (
          match Board_dispatch.read_comments ~reader:board_reader ~post_id with
          | Error error -> Error (board_cause ~pointer error)
          | Ok comments -> Ok (Text (post_text ~post_id post comments))))
  | FC.Panel_run_ref -> (
      match panel_result ~masc_dir:(Workspace.masc_dir config) event pointer with
      | Ok (Some answer) -> Ok (Text answer)
      | Ok None -> Error Record_absent
      | Error detail ->
          Log.Keeper.warn "patchbay_panel_brief: panel run %s not read: %s" pointer.id detail;
          Error Record_unreadable)
  (* A signed webhook's event points at the body it received. An output an
     Add-on committed and an action it finished point at a record of the
     Lane store. *)
  | FC.Addon_output_ref -> (
      match
        Lane_webhook_ingress_store.read_event_ref
          ~decode:Lane_webhook_wire.payload ~config ~event pointer
      with
      | Ok (Some record) -> Ok (Text (webhook_text ~pointer record))
      | Error detail ->
          Log.Keeper.warn "patchbay_panel_brief: webhook %s not read: %s"
            pointer.id detail;
          Error Record_unreadable
      | Ok None -> (
          match Patchbay_addon_evidence.read ~config ~event pointer with
          | Ok (Some record) -> Ok (Text (addon_text ~pointer record))
          | Ok None -> Ok Name_only
          | Error (Patchbay_addon_evidence.Absent detail) ->
              Log.Keeper.info
                "patchbay_panel_brief: add-on output %s has no record: %s"
                pointer.id detail;
              Error Record_absent
          | Error (Patchbay_addon_evidence.Unreadable detail) ->
              Log.Keeper.warn
                "patchbay_panel_brief: add-on output %s not read: %s"
                pointer.id detail;
              Error Record_unreadable))
  | FC.Exact_request_ref -> (
      let unreadable detail =
        Log.Keeper.warn "patchbay_panel_brief: exact request %s not read: %s"
          pointer.id detail;
        Error Record_unreadable
      in
      match
        Patchbay_addon_evidence.read_exact_request ~config ~event pointer
      with
      | Ok (Some asked) -> (
          match exact_request_text ~pointer asked with
          | Ok text -> Ok (Text text)
          | Error detail -> unreadable detail)
      | Ok None -> Ok Name_only
      | Error (Patchbay_addon_evidence.Absent _) -> Error Record_absent
      | Error (Patchbay_addon_evidence.Unreadable detail) -> unreadable detail)
  | FC.Walk_result_ref -> (
      match
        Patch_walk_receipt.read_pointed_answer
          ~masc_dir:(Workspace.masc_dir config) ~receipt_id:pointer.id
          ~digest:pointer.revision_digest
      with
      | Ok (Some answer) -> Ok (Text (walk_text answer))
      | Ok None -> Error Record_absent
      | Error error ->
          Log.Keeper.warn "patchbay_panel_brief: walk answer %s not read: %s"
            pointer.id
            (Patch_walk_store_error.to_string error);
          Error Record_unreadable)
  | FC.Check_ref -> (
      match Keeper_check_run_service.global () with
      | None ->
          Log.Keeper.warn "patchbay_panel_brief: check run %s not read: %s"
            pointer.id Keeper_check_run_service.not_installed;
          Error Record_unreadable
      | Some service -> (
          match
            Keeper_check_run_record.find
              (Keeper_check_run_service.record service)
              ~run_id:pointer.id
          with
          | Some ({ status = Ended completion; _ } as run) ->
              Ok (Text (check_text run completion))
          | Some { status = Running; _ } | None -> Error Record_absent))
  | FC.Verification_ref | FC.Schedule_occurrence_ref -> Ok Name_only

let name_only (pointer : FC.payload_ref) =
  Printf.sprintf "%s %s (revision %s)"
    (FC.payload_ref_kind_to_string pointer.kind)
    pointer.id pointer.revision_digest

let read ~config ~headline ~event ?rejection first rest =
  let rec gather texts names = function
    | [] -> Ok (List.rev texts, List.rev names)
    | pointer :: more -> (
        match read_pointer ~config ~event ~rejection pointer with
        | Ok (Text text) -> gather (text :: texts) names more
        | Ok Name_only -> gather texts (name_only pointer :: names) more
        | Error cause -> Error { pointer; cause })
  in
  match gather [] [] (first :: rest) with
  | Error (_ : unread) as unread -> unread
  | Ok ([], (_ : string list)) -> Error { pointer = first; cause = Kind_unread }
  | Ok ((_ :: _ as texts), names) ->
      let named =
        match names with
        | [] -> []
        | _ :: _ -> [ "Also named: " ^ String.concat ", " names ]
      in
      Ok (String.concat "\n\n" ((headline :: texts) @ named))
