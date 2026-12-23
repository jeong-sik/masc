include Keeper_reaction_ledger_wire

module Event_id_set = Set.Make (String)

let state_change_observer :
  (base_path:string -> keeper_name:string -> stimulus_kind -> unit) Atomic.t =
  Atomic.make (fun ~base_path:_ ~keeper_name:_ _ -> ())
let install_state_change_observer observer = Atomic.set state_change_observer observer

let notify_state_change_observer ~base_path ~keeper_name stimulus_kind =
  Cancel_safe.observe
    ~on_exn:(fun exn ->
      Log.Keeper.warn
        "reaction ledger state-change observer failed keeper=%s: %s"
        keeper_name
        (Printexc.to_string exn))
    (fun () -> (Atomic.get state_change_observer) ~base_path ~keeper_name stimulus_kind)
;;

let board_stimulus_id ~post_id = "board:" ^ post_id

let stimulus_kind_of_event_queue (stimulus : Keeper_event_queue.stimulus) =
  match stimulus.payload with
  | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _ | Keeper_event_queue.Board_attention _ ->
    Board_signal
  | Keeper_event_queue.Bootstrap -> Bootstrap
  | Keeper_event_queue.Fusion_completed _ -> Fusion_completed
  | Keeper_event_queue.Schedule_due _ -> Schedule_due
  | Keeper_event_queue.Connector_attention _ -> Connector_attention
  | Keeper_event_queue.Hitl_resolved _ -> Hitl_resolved
  | Keeper_event_queue.Ask_answered _ -> Ask_answered
  | Keeper_event_queue.Completion_authority_rejected _ ->
    Completion_authority_rejected
  | Keeper_event_queue.Task_outcome _ -> Task_outcome
  | Keeper_event_queue.Task_cancelled _ -> Task_cancelled
  | Keeper_event_queue.Workspace_message _ -> Workspace_message
  | Keeper_event_queue.Delegate_completed _ -> Delegate_completed
  | Keeper_event_queue.Composition_completed _ -> Composition_completed
  | Keeper_event_queue.Tool_result_ready _ -> Tool_result_ready
  | Keeper_event_queue.Fork_completed _ -> Fork_completed
  | Keeper_event_queue.Owned_job_completed _ -> Owned_job_completed
  | Keeper_event_queue.Check_run_finished _ -> Check_run_finished
  | Keeper_event_queue.Patchbay_event _ -> Patchbay_event
;;

let stimulus_id_of_event_queue (stimulus : Keeper_event_queue.stimulus) =
  match stimulus.payload, stimulus_kind_of_event_queue stimulus with
  | Keeper_event_queue.Board_attention attention, Board_signal ->
    "board-attention:" ^ attention.candidate_id
  | (Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _), Board_signal ->
    board_stimulus_id ~post_id:stimulus.post_id
  | Keeper_event_queue.Schedule_due _, Schedule_due -> stimulus.post_id
  | Keeper_event_queue.Completion_authority_rejected _, Completion_authority_rejected ->
    stimulus.post_id
  | ( ( Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
      | Keeper_event_queue.Board_attention _
      | Keeper_event_queue.Bootstrap
      | Keeper_event_queue.Fusion_completed _
      | Keeper_event_queue.Schedule_due _
      | Keeper_event_queue.Connector_attention _
      | Keeper_event_queue.Hitl_resolved _
      | Keeper_event_queue.Ask_answered _
      | Keeper_event_queue.Completion_authority_rejected _
      | Keeper_event_queue.Task_cancelled _
      | Keeper_event_queue.Workspace_message _
      | Keeper_event_queue.Delegate_completed _
      | Keeper_event_queue.Composition_completed _ | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Owned_job_completed _ | Keeper_event_queue.Check_run_finished _
      | Keeper_event_queue.Fork_completed _
      | Keeper_event_queue.Task_outcome _
      | Keeper_event_queue.Patchbay_event _ )
    , (( Board_signal
       | Bootstrap
       | Fusion_completed
       | Schedule_due
       | Connector_attention
       | Hitl_resolved
       | Ask_answered
       | Completion_authority_rejected
       | Task_outcome
       | Task_cancelled
       | Workspace_message
       | Delegate_completed
       | Composition_completed
       | Fork_completed | Owned_job_completed | Check_run_finished | Tool_result_ready
       | Patchbay_event ) as kind) ) ->
    digest_id
      "stimulus"
      (String.concat
         "|"
         [ stimulus.post_id
         ; stimulus_kind_to_string kind
         ; Printf.sprintf "%.6f" stimulus.arrived_at
         ])
;;

let location_at ~base_path ~keeper_name =
  Dated_jsonl.Store.reaction_ledger
    (Dated_jsonl.Store.root_of_base_path ~base_path)
    ~keeper:keeper_name
    ~generation:storage_generation
;;

let owner_base ~base_path =
  match Keeper_queue_receipt_store.owner_roots ~base_path with
  | Ok (root, _) -> root
  | Error detail -> invalid_arg detail
;;

let location ~base_path ~keeper_name =
  location_at ~base_path:(owner_base ~base_path) ~keeper_name
;;

(* A previous writer may have stored the only terminal for a one-shot
   delivery in a nested ledger. Absence from the canonical ledger then
   proves nothing. Do not merge histories by timestamp or adopt a second
   writer's path. The owner and all other Keepers retain their files. *)
let checked_store ~base_path ~keeper_name =
  let open Result.Syntax in
  let error path detail = Dated_jsonl.Io_error {operation = Inspect; path; detail} in
  let* base_path, aliases = Keeper_queue_receipt_store.owner_roots ~base_path
      |> Result.map_error (error base_path) in
  let ownership_root = Common.masc_dir_from_base_path ~base_path in
  let rec check = function
    | [] -> Ok (Dated_jsonl.open_store (location_at ~base_path ~keeper_name))
    | alias :: rest ->
      let path = Dated_jsonl.Store.dir (location_at ~base_path:alias ~keeper_name) in
      match Fs_compat.inspect_owned_directory_chain ~ownership_root path with
      | Ok Fs_compat.Owned_directory_missing -> check rest
      | Ok (Fs_compat.Owned_directory _) -> Error (error path "misplaced reaction ledger")
      | Error reason -> Error (error path (Fs_compat.owned_directory_chain_rejection_to_string reason))
      | exception Unix.Unix_error (code, _, _) -> Error (error path (Unix.error_message code))
  in
  check aliases
;;

let iter_all_entries_result ~base_path ~keeper_name observe =
  Result.bind (checked_store ~base_path ~keeper_name) (fun store ->
    Dated_jsonl.iter_all_entries_result store observe)
;;

let projected_cancellation ~base_path ~keeper_name ~transition_id =
  Result.bind (checked_store ~base_path ~keeper_name) (fun store ->
    Dated_jsonl.find_latest_entry_result store (function
      | Dated_jsonl.Malformed_json _ -> None
      | Dated_jsonl.Parsed row ->
        (match decode_current_row ~keeper_name row with
         | Ok (Current_reaction { reaction = Event_queue_cancelled_reaction receipt; _ })
           when String.equal receipt.transition_id transition_id -> Some receipt
         | Ok (Current_reaction
                 { reaction = (Turn_started_reaction | Turn_finished_reaction _
                              | Event_queue_ack_reaction _ | Event_queue_cancelled_reaction _); _ }
               | Current_stimulus _)
         | Error _ -> None)))
;;

let store_dir ~base_path ~keeper_name =
  Dated_jsonl.Store.dir (location ~base_path ~keeper_name)
;;

let store_for_base_path ~base_path ~keeper_name =
  Dated_jsonl.open_store (location ~base_path ~keeper_name)
;;

(* An occurrence whose queue witness was retired needs an exact, bounded
   lookup. A new occurrence must not register itself in the dashboard's
   per-identity ledger cache and rescan the whole append-only ledger. The
   owner lock serializes writes; the hash is only a safe file name, while the
   decoded receipt still has to name the requested occurrence. *)
let schedule_occurrence_receipt_path = Keeper_queue_receipt_store.schedule_path
let schedule_occurrence_receipt_result = Keeper_queue_receipt_store.schedule

(* Only the writer confirms the directory chain. A prior attempt may have
   made the receipt visible without confirming its parent. Its directory
   is itself an entry in the Keeper directory, one level below the queue. *)
let confirm_schedule_receipt ~base_path ~path ~just_written =
  let module C = Keeper_event_queue_transition_laws.Checkpoint in
  let check boundary =
    let target = match boundary with
      | C.Snapshot -> path
      | C.Keeper_directory -> Filename.dirname (Filename.dirname path)
      | C.Workspace_directory -> Common.masc_dir_from_base_path ~base_path in
    match Fs_compat.sync_file_and_parent_strict target with
    | Ok () -> None
    | Error reason -> Some (Printf.sprintf "schedule receipt sync failed at %s: %s" target reason)
  in
  let operation = if just_written then C.Strict_rename else C.Retire_wal in
  match C.confirm check operation with None -> Ok () | Some reason -> Error reason
;;

let save_schedule_occurrence_receipt ~state ~base_path ~keeper_name
      (receipt : Keeper_event_queue_state.transition_receipt) =
  let source = Keeper_event_queue_state.transition_source receipt.Keeper_event_queue_state.transition in
  match source.Keeper_event_queue.payload with
  | Keeper_event_queue.Schedule_due _ ->
    let occurrence_id = source.post_id in
    let path = schedule_occurrence_receipt_path ~base_path ~keeper_name ~occurrence_id in
    let open Result.Syntax in
    let* previous =
      schedule_occurrence_receipt_result ~base_path ~keeper_name ~occurrence_id
    in
    let compact = Keeper_event_queue_state.durable_of_projected_receipt receipt in
    let decision = match previous, compact with
      | None, Projected_witness _ -> Keeper_schedule_generation.Replace
      | Some previous, Projected_witness incoming ->
        Keeper_schedule_generation.retain ~base_path ~keeper_name ~state ~previous ~incoming
      | _, Current_receipt _ -> Keeper_schedule_generation.Conflict in
    (match decision with
     | Keep -> confirm_schedule_receipt ~base_path ~path ~just_written:false
     | Conflict -> Error (Printf.sprintf "schedule occurrence receipt conflicts at %s" path)
     | Replace ->
       let* () =
         try Ok (Fs_compat.mkdir_p (Filename.dirname path)) with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | exn -> Error (Printf.sprintf "schedule occurrence receipt directory failed at %s: %s" path (Printexc.to_string exn))
       in
       let text =
         Keeper_event_queue_state.durable_disposition_to_yojson compact
         |> Yojson.Safe.to_string
       in
       (match Fs_compat.save_file_atomic_strict_staged path text with
        | Ok () -> confirm_schedule_receipt ~base_path ~path ~just_written:true
        | Error error ->
          let detail = Fs_compat.atomic_replace_failure_to_string error in
          (match error.stage with
           | Fs_compat.Before_rename ->
             Error (Printf.sprintf "schedule occurrence receipt write failed at %s: %s" path detail)
           | Fs_compat.After_rename ->
             Error (Printf.sprintf "schedule occurrence receipt may be written at %s; inspect before retry: %s" path detail))))
  | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
  | Keeper_event_queue.Board_attention _
  | Keeper_event_queue.Bootstrap
  | Keeper_event_queue.Fusion_completed _
  | Keeper_event_queue.Connector_attention _
  | Keeper_event_queue.Hitl_resolved _
  | Keeper_event_queue.Ask_answered _
  | Keeper_event_queue.Completion_authority_rejected _
  | Keeper_event_queue.Task_outcome _
  | Keeper_event_queue.Task_cancelled _
  | Keeper_event_queue.Workspace_message _
  | Keeper_event_queue.Delegate_completed _
  | Keeper_event_queue.Composition_completed _
  | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Owned_job_completed _ | Keeper_event_queue.Check_run_finished _
  | Keeper_event_queue.Fork_completed _
  | Keeper_event_queue.Patchbay_event _ -> Ok ()
;;

let base_fields ~record_kind ~event_id ~keeper_name ~recorded_at =
  [ "schema", `String schema
  ; "record_kind", `String record_kind
  ; "event_id", `String event_id
  ; "keeper_name", `String keeper_name
  ; "recorded_at_unix", `Float recorded_at
  ]
;;

(* How much caller-authored text one preview line keeps. *)
let preview_text_max_bytes = 256

let preview_text text =
  if String.length text <= preview_text_max_bytes
  then text
  else String_util.utf8_prefix ~max_bytes:preview_text_max_bytes text ^ "...[truncated]"
;;

let stimulus_payload_preview (payload : Keeper_event_queue.stimulus_payload) =
  match payload with
  | Keeper_event_queue.Board_routing_pending _ -> "board_routing_pending"
  | Keeper_event_queue.Board_signal bs
  | Keeper_event_queue.Board_attention { signal = bs; _ } ->
    let title = preview_text bs.title in
    Printf.sprintf
      "board_signal kind=%s author=%s title=%s"
      (match bs.kind with
       | Keeper_event_queue.Post_created -> "post_created"
       | Keeper_event_queue.Post_updated _ -> "post_updated"
       | Keeper_event_queue.Comment_added _ -> "comment_added"
       | Keeper_event_queue.Reaction_changed reaction ->
         Printf.sprintf
           "reaction_changed target=%s:%s user=%s emoji=%s active=%b"
           (match reaction.target_type with
            | Keeper_event_queue.Reaction_post -> "post"
            | Keeper_event_queue.Reaction_comment -> "comment")
           reaction.target_id
           reaction.user_id
           reaction.emoji
           reaction.reacted
       | Keeper_event_queue.Vote_cast vote ->
         Printf.sprintf
           "vote_cast target=%s target_author=%s voter=%s direction=%s"
           (match vote.target with
            | Keeper_event_queue.Vote_on_post post_id -> "post:" ^ post_id
            | Keeper_event_queue.Vote_on_comment comment_id -> "comment:" ^ comment_id)
           vote.target_author
           vote.voter
           (match vote.direction with
            | Keeper_event_queue.Vote_up -> "up"
            | Keeper_event_queue.Vote_down -> "down"))
      bs.author
      title
  | Keeper_event_queue.Bootstrap -> "bootstrap"
  | Keeper_event_queue.Fusion_completed fc ->
    let terminal =
      match fc.terminal with
      | Keeper_event_queue.Fusion_succeeded _ -> "succeeded"
      | Keeper_event_queue.Fusion_failed _ -> "failed"
      | Keeper_event_queue.Fusion_cancelled -> "cancelled"
    in
    Printf.sprintf "fusion_completed run_id=%s terminal=%s" fc.run_id terminal
  | Keeper_event_queue.Schedule_due sw ->
    Printf.sprintf "schedule_due schedule_id=%s due_at=%.3f" sw.schedule_id sw.due_at
  | Keeper_event_queue.Connector_attention ca ->
    Printf.sprintf "connector_attention event_id=%s" ca.event_id
  | Keeper_event_queue.Ask_answered a ->
    Printf.sprintf "ask_answered ask_id=%s" a.ask_id
  | Keeper_event_queue.Hitl_resolved r ->
    Printf.sprintf
      "hitl_resolved approval=%s decision=%s"
      r.approval_id
      (Keeper_event_queue.hitl_resolution_decision_to_string r.decision)
  | Keeper_event_queue.Completion_authority_rejected rejection ->
    Printf.sprintf
      "completion_authority_rejected task_id=%s verification_id=%s"
      rejection.car_task_id
      rejection.car_verification_id
  | Keeper_event_queue.Task_outcome outcome ->
    Printf.sprintf
      "task_outcome task_id=%s verification_id=%s authority_kind=%s"
      outcome.to_task_id
      outcome.to_verification_id
      (Masc_domain.completion_authority_kind outcome.to_authority)
  | Keeper_event_queue.Task_cancelled cancellation ->
    Printf.sprintf
      "task_cancelled task_id=%s cancelled_by=%s"
      cancellation.tc_task_id
      cancellation.tc_cancelled_by
  | Keeper_event_queue.Workspace_message message ->
    Printf.sprintf
      "workspace_message request_id=%s from=%s"
      message.wmsg_request_id
      message.wmsg_from
  | Keeper_event_queue.Delegate_completed dc ->
    Printf.sprintf
      "keeper_delegate_completed operation_id=%s keeper=%s outcome=%s"
      dc.dc_operation_id
      dc.dc_keeper
      (match dc.dc_terminal with
       | Keeper_event_queue.Delegate_replied _ -> "replied"
       | Keeper_event_queue.Delegate_no_reply -> "no_reply"
       | Keeper_event_queue.Delegate_failed _ -> "failed")
  | Keeper_event_queue.Composition_completed cc ->
    Printf.sprintf
      "keeper_composition_completed request_id=%s tool=%s outcome=%s"
      cc.cc_request_id
      cc.cc_tool
      (match cc.cc_terminal with
       | Keeper_event_queue.Composition_succeeded -> "succeeded"
       | Keeper_event_queue.Composition_failed _ -> "failed"
       | Keeper_event_queue.Composition_cancelled _ -> "cancelled")
  | Keeper_event_queue.Tool_result_ready ready ->
    "tool_result_ready receipt_id=" ^ ready.tr_receipt_id
  | Keeper_event_queue.Fork_completed completion ->
    "fork_completed fork_id=" ^ completion.fk_id ^ " receipt=" ^ completion.fk_receipt
  | Keeper_event_queue.Owned_job_completed completion ->
    "owned_job_completed job_id=" ^ Keeper_owned_job_identity.Job_id.to_string completion.oj_job_id
    ^ " source=" ^ Yojson.Safe.to_string (Keeper_owned_job_identity.source_to_json completion.oj_source)
  | Keeper_event_queue.Check_run_finished finish ->
    "check_run_finished run_id=" ^ finish.cr_run_id
  | Keeper_event_queue.Patchbay_event event -> preview_text event.pe_sentence

;;

let stimulus_json ~keeper_name (stimulus : Keeper_event_queue.stimulus) =
  let kind = stimulus_kind_of_event_queue stimulus in
  let stimulus_id = stimulus_id_of_event_queue stimulus in
  let recorded_at = Time_compat.now () in
  let board_updated_at =
    match stimulus.payload with
    | Keeper_event_queue.Board_routing_pending bs
    | Keeper_event_queue.Board_signal bs
    | Keeper_event_queue.Board_attention { signal = bs; _ } -> bs.updated_at
    | Keeper_event_queue.Bootstrap
    | Keeper_event_queue.Fusion_completed _
    | Keeper_event_queue.Schedule_due _
    | Keeper_event_queue.Connector_attention _
    | Keeper_event_queue.Hitl_resolved _
    | Keeper_event_queue.Ask_answered _
    | Keeper_event_queue.Completion_authority_rejected _ -> None
    | Keeper_event_queue.Task_outcome _ -> None
    | Keeper_event_queue.Task_cancelled _ -> None
    | Keeper_event_queue.Workspace_message _ -> None
    | Keeper_event_queue.Delegate_completed _ -> None
    | Keeper_event_queue.Composition_completed _
    | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Owned_job_completed _ | Keeper_event_queue.Check_run_finished _
    | Keeper_event_queue.Fork_completed _
    | Keeper_event_queue.Patchbay_event _ -> None
  in
  `Assoc
    (base_fields
       ~record_kind:"stimulus"
       ~event_id:(digest_id "krl" (stimulus_id ^ "|stimulus"))
       ~keeper_name
       ~recorded_at
     @ [ "stimulus_id", `String stimulus_id
       ; ( "stimulus"
         , `Assoc
             [ "kind", `String (stimulus_kind_to_string kind)
             ; "source", `String "keeper_event_queue"
             ; "post_id", `String stimulus.post_id
             ; "urgency", `String (Keeper_event_queue.urgency_to_string (Keeper_stimulus_wake_policy.effective_urgency stimulus))
             ; "arrived_at_unix", `Float stimulus.arrived_at
             ; "board_updated_at_unix", Json_util.option_to_yojson (fun value -> `Float value) board_updated_at
             ; "payload_preview", `String (stimulus_payload_preview stimulus.payload)
             ] )
       ])
;;

let append_observed ~base_path ~keeper_name stimulus row =
  let base_path = owner_base ~base_path in
  Dated_jsonl.append (Dated_jsonl.open_store (location_at ~base_path ~keeper_name)) row;
  notify_state_change_observer ~base_path ~keeper_name (stimulus_kind_of_event_queue stimulus)
;;

let record_event_queue_stimulus ~base_path ~keeper_name stimulus =
  append_observed ~base_path ~keeper_name stimulus
    (stimulus_json ~keeper_name stimulus)
;;

let event_queue_turn_started_json ~keeper_name stimulus =
  let stimulus_id = stimulus_id_of_event_queue stimulus in
  let recorded_at = Time_compat.now () in
  `Assoc
    (base_fields
       ~record_kind:"reaction"
       ~event_id:(stimulus_id ^ ":reaction:turn_started")
       ~keeper_name
       ~recorded_at
     @ [ "stimulus_id", `String stimulus_id
       ; ( "reaction"
         , `Assoc
             [ "kind", `String (reaction_kind_to_string Turn_started)
             ; "source", `String "keeper_event_queue"
             ; "post_id", `String stimulus.post_id
             ; "stimulus_kind", `String (stimulus_kind_to_string (stimulus_kind_of_event_queue stimulus))
             ] )
       ])
;;

let event_queue_turn_finished_json ~keeper_name ~disposition stimulus =
  let stimulus_id = stimulus_id_of_event_queue stimulus in
  let recorded_at = Time_compat.now () in
  `Assoc
    (base_fields
       ~record_kind:"reaction"
       ~event_id:(stimulus_id ^ ":reaction:turn_finished")
       ~keeper_name
       ~recorded_at
     @ [ "stimulus_id", `String stimulus_id
       ; ( "reaction"
         , `Assoc
             [ "kind", `String (reaction_kind_to_string Turn_finished)
             ; "source", `String "keeper_event_queue"
             ; "post_id", `String stimulus.post_id
             ; "stimulus_kind", `String (stimulus_kind_to_string (stimulus_kind_of_event_queue stimulus))
             ; "disposition", `String (Turn_disposition.to_string disposition)
             ] )
       ])
;;

let record_event_queue_turn_started ~base_path ~keeper_name stimulus =
  append_observed ~base_path ~keeper_name stimulus
    (event_queue_turn_started_json ~keeper_name stimulus)
;;

(* The other end of the turn the stimulus opened. Without it a schedule's
   evidence stops at "a turn started at T" and the operator joins the rest by
   comparing that clock against Keeper Calls -- a reconstruction, not evidence.
   [disposition] is the turn boundary's own typed outcome rendered as its
   canonical token; this ledger never decides what a turn did. *)
let record_event_queue_turn_finished ~base_path ~keeper_name ~disposition stimulus =
  append_observed ~base_path ~keeper_name stimulus
    (event_queue_turn_finished_json ~keeper_name ~disposition stimulus)
;;

let reaction_kind_of_transition = function
  | Keeper_event_queue_state.Cancel_accepted _ -> Event_queue_cancelled
  | Keeper_event_queue_state.Transfer_accepted _ -> Event_queue_ack
  | Keeper_event_queue_state.Ack_source_terminal _ -> Event_queue_ack
;;

let transition_source_of_stimulus stimulus =
  { stimulus_id = stimulus_id_of_event_queue stimulus
  ; post_id = stimulus.Keeper_event_queue.post_id
  ; stimulus_kind = stimulus_kind_of_event_queue stimulus
  }
;;

let transition_source_json (source : transition_source) =
  `Assoc
    [ "stimulus_id", `String source.stimulus_id
    ; "post_id", `String source.post_id
    ; "stimulus_kind", `String (stimulus_kind_to_string source.stimulus_kind)
    ]
;;

let event_queue_transition_reaction_json
      ~keeper_name
      ~source_index
      ~source_count
      ~transition_source
      (receipt : Keeper_event_queue_state.transition_receipt)
      stimulus
  =
  let reaction_kind = reaction_kind_of_transition receipt.transition in
  let stimulus_id = stimulus_id_of_event_queue stimulus in
  let event_id = event_queue_transition_event_id receipt source_index in
  `Assoc
    (base_fields
       ~record_kind:"reaction"
       ~event_id
       ~keeper_name
       ~recorded_at:receipt.applied_at
     @ [ "stimulus_id", `String stimulus_id
       ; ( "reaction"
         , `Assoc
             [ "kind", `String (reaction_kind_to_string reaction_kind)
            ; "source", `String "keeper_event_queue_transition"
             ; "post_id", `String stimulus.post_id
             ; ( "stimulus_kind"
               , `String
                   (stimulus_kind_to_string (stimulus_kind_of_event_queue stimulus)) )
             ; "source_index", `Int source_index
             ; "source_count", `Int source_count
             ; "transition_source", transition_source_json transition_source
             ; "transition_id", `String receipt.transition_id
             ; ( "transition_receipt"
               , Keeper_event_queue_state.transition_receipt_to_yojson receipt )
             ] )
       ])
;;

let project_event_queue_transition_outbox_result
      ~base_path
      ~keeper_name
      ~expected_transition_id
  =
  let open Result.Syntax in
  let module Queue = Keeper_event_queue_persistence in
  (* The checkpoint, receipt, directory sync and ledger append must all
     describe the same queue even if the caller passed its .masc path. *)
  let* owner = Queue.resolve_owner_identity ~base_path ~keeper_name
    |> Result.map_error Queue.owner_identity_error_to_string in
  let base_path = Queue.owner_identity_base_path owner in
  Queue.project_transition_outbox_entry_result
    ~transition_id:expected_transition_id
    ~retain_previous:(Keeper_event_queue_operation_owner.keep ~keeper_name)
    ~append_before_retire:(fun
        (state : Keeper_event_queue_state.t)
        (entry : Keeper_event_queue_state.outbox_entry)
      ->
      let* () =
        if String.equal expected_transition_id entry.receipt.transition_id
        then Ok ()
        else
          Error
            (Printf.sprintf
               "event queue transition changed before ledger projection keeper=%s expected_transition_id=%s current_transition_id=%s"
               keeper_name
               expected_transition_id
               entry.receipt.transition_id)
      in
      match entry.stimuli with
      | [] ->
        Error
          (Printf.sprintf
             "event queue transition outbox has no sources keeper=%s transition_id=%s"
             keeper_name
             entry.receipt.transition_id)
      | stimuli ->
        let store = store_for_base_path ~base_path ~keeper_name in
        let source_count = List.length stimuli in
        let rec append_sources source_index = function
          | [] -> Ok ()
          | stimulus :: rest ->
            let event_id =
              event_queue_transition_event_id entry.receipt source_index
            in
            (try
               Dated_jsonl.append
                 store
                 (event_queue_transition_reaction_json
                    ~keeper_name
                    ~source_index
                    ~source_count
                    ~transition_source:(transition_source_of_stimulus stimulus)
                    entry.receipt
                    stimulus);
               append_sources (source_index + 1) rest
             with
             | Eio.Cancel.Cancelled _ as exn -> raise exn
             | exn ->
               Error
                 (Printf.sprintf
                    "event queue transition ledger append failed keeper=%s event_id=%s: %s"
                    keeper_name
                    event_id
                    (Printexc.to_string exn)))
        in
        (* The prior receipt is about to leave [last_transition]. Its own
           ledger append already succeeded. Confirm it before appending any
           part of this next projection, including on a retry. *)
        let* () =
          match Keeper_event_queue_state.last_transition state with
          | None -> Ok ()
          | Some previous ->
            save_schedule_occurrence_receipt ~state ~base_path ~keeper_name previous
        in
        append_sources 0 stimuli)
    ~base_path
    ~keeper_name

module For_testing = struct
  let schedule_occurrence_receipt_path = schedule_occurrence_receipt_path
end

type event_queue_reaction_evidence =
  { keeper_name : string
  ; stimulus_id : string
  ; stimulus_seen : bool
  ; turn_started_seen : bool
  ; turn_finished : Turn_disposition.t option
  ; event_queue_ack_seen : bool
  ; event_queue_cancelled_seen : bool
  ; stimulus_recorded_at : float option
  ; turn_started_recorded_at : float option
  ; turn_finished_recorded_at : float option
  ; event_queue_ack_recorded_at : float option
  ; event_queue_cancelled_recorded_at : float option
  ; latest_recorded_at : float option
  ; matched_record_count : int
  ; quarantined_record_count : int
  }

type event_queue_reaction_evidence_outcome =
  | Evidence_complete of event_queue_reaction_evidence
  | Evidence_quarantined of
      { evidence : event_queue_reaction_evidence
      ; first_reason : row_quarantine_reason
      }

type event_queue_reaction_evidence_error =
  | Evidence_invalid_stimulus_id
  | Evidence_read_error of Dated_jsonl.read_error

let event_queue_reaction_evidence_error_to_string = function
  | Evidence_invalid_stimulus_id ->
    "reaction ledger evidence stimulus_id must be non-empty"
  | Evidence_read_error error -> Dated_jsonl.read_error_to_string error
;;

let max_recorded_at current candidate =
  match current, candidate with
  | None, None -> None
  | Some value, None | None, Some value -> Some value
  | Some left, Some right -> Some (Float.max left right)
;;

type event_queue_reaction_evidence_accumulator =
  { mutable stimulus_recorded_at : float option
  ; mutable turn_started_recorded_at : float option
  ; mutable turn_finished_recorded_at : float option
  ; mutable turn_finished_disposition : Turn_disposition.t option
  ; mutable event_queue_ack_recorded_at : float option
  ; mutable event_queue_cancelled_recorded_at : float option
  ; mutable latest_recorded_at : float option
  ; mutable matched_record_count : int
  ; mutable quarantined_record_count : int
  ; mutable first_matching_quarantine_reason : row_quarantine_reason option
  ; mutable seen_event_ids : Event_id_set.t
  }

let empty_event_queue_reaction_evidence_accumulator () =
  { stimulus_recorded_at = None
  ; turn_started_recorded_at = None
  ; turn_finished_recorded_at = None
  ; turn_finished_disposition = None
  ; event_queue_ack_recorded_at = None
  ; event_queue_cancelled_recorded_at = None
  ; latest_recorded_at = None
  ; matched_record_count = 0
  ; quarantined_record_count = 0
  ; first_matching_quarantine_reason = None
  ; seen_event_ids = Event_id_set.empty
  }
;;

let note_event_queue_reaction_evidence_row ~keeper_name accumulator row =
  match decode_current_row ~keeper_name row with
  | Error reason ->
    accumulator.quarantined_record_count
      <- accumulator.quarantined_record_count + 1;
    (match accumulator.first_matching_quarantine_reason with
     | Some _ -> ()
     | None -> accumulator.first_matching_quarantine_reason <- Some reason)
  | Ok current_row ->
    let metadata =
      match current_row with
      | Current_stimulus { metadata; _ }
      | Current_reaction { metadata; _ } -> metadata
    in
    let is_first_observation =
      not (Event_id_set.mem metadata.event_id accumulator.seen_event_ids)
    in
    if is_first_observation
    then (
      (* Only a decoded record owns an event identity. A damaged append must
         remain visible without shadowing a later valid replay of that event. *)
      accumulator.seen_event_ids
        <- Event_id_set.add metadata.event_id accumulator.seen_event_ids;
      accumulator.matched_record_count <- accumulator.matched_record_count + 1);
    let recorded_at = Some metadata.recorded_at in
    accumulator.latest_recorded_at
      <- max_recorded_at accumulator.latest_recorded_at recorded_at;
    (match current_row with
     | Current_stimulus _ ->
       accumulator.stimulus_recorded_at
         <- max_recorded_at accumulator.stimulus_recorded_at recorded_at
     | Current_reaction { reaction = Turn_started_reaction; _ } ->
       accumulator.turn_started_recorded_at
         <- max_recorded_at accumulator.turn_started_recorded_at recorded_at
     | Current_reaction { reaction = Turn_finished_reaction disposition; _ } ->
       (* Every attempt at this stimulus appends under the same event id; the
          disposition shown is the latest attempt's, by its own recorded_at. *)
       let is_latest =
         match accumulator.turn_finished_recorded_at with
         | None -> true
         | Some previous -> Float.compare metadata.recorded_at previous >= 0
       in
       if is_latest
       then (
         accumulator.turn_finished_recorded_at <- recorded_at;
         accumulator.turn_finished_disposition <- Some disposition)
     | Current_reaction { reaction = Event_queue_ack_reaction _; _ } ->
       accumulator.event_queue_ack_recorded_at
         <- max_recorded_at accumulator.event_queue_ack_recorded_at recorded_at
     | Current_reaction { reaction = Event_queue_cancelled_reaction _; _ } ->
       accumulator.event_queue_cancelled_recorded_at
         <- max_recorded_at
              accumulator.event_queue_cancelled_recorded_at
              recorded_at)
;;

let event_queue_reaction_evidence_of_accumulator
      ~keeper_name
      ~stimulus_id
      accumulator
  =
  let evidence =
    { keeper_name
    ; stimulus_id
    ; stimulus_seen = Option.is_some accumulator.stimulus_recorded_at
    ; turn_started_seen = Option.is_some accumulator.turn_started_recorded_at
    ; turn_finished = accumulator.turn_finished_disposition
    ; event_queue_ack_seen = Option.is_some accumulator.event_queue_ack_recorded_at
    ; event_queue_cancelled_seen = Option.is_some accumulator.event_queue_cancelled_recorded_at
    ; stimulus_recorded_at = accumulator.stimulus_recorded_at
    ; turn_started_recorded_at = accumulator.turn_started_recorded_at
    ; turn_finished_recorded_at = accumulator.turn_finished_recorded_at
    ; event_queue_ack_recorded_at = accumulator.event_queue_ack_recorded_at
    ; event_queue_cancelled_recorded_at =
        accumulator.event_queue_cancelled_recorded_at
    ; latest_recorded_at = accumulator.latest_recorded_at
    ; matched_record_count = accumulator.matched_record_count
    ; quarantined_record_count = accumulator.quarantined_record_count
    }
  in
  match accumulator.first_matching_quarantine_reason with
  | Some first_reason -> Evidence_quarantined { evidence; first_reason }
  | None -> Evidence_complete evidence
;;

let unique_stimulus_ids stimulus_ids =
  let _, rev_unique =
    List.fold_left
      (fun (seen, unique) stimulus_id ->
         if Event_id_set.mem stimulus_id seen
         then seen, unique
         else Event_id_set.add stimulus_id seen, stimulus_id :: unique)
      (Event_id_set.empty, [])
      stimulus_ids
  in
  List.rev rev_unique
;;

(* The dashboard asks this on every refresh, for every Keeper with a wake,
   and the answer used to come from a full scan of that Keeper's ledger.
   Measured 2026-09-07: 22 Keepers hold about 100 MB of reaction ledger, the
   largest 33 MB, and the scan was 4.1% of the process's allocation - a share
   that grows with the ledger, because a ledger only gets longer.

   A day file is append-only, so an answer can be kept and advanced.
   [Dated_jsonl.fold_range_appended_result] folds only what each file gained since
   the cursor says it was read to. Unlike a byte-only cursor, it verifies
   file identities and surfaces strict directory/open/read failures.

   What is kept per Keeper: the cursors, and one accumulator per stimulus the
   ledger holds. Not the ledger: an accumulator keeps six timestamps, two
   counts, a reason and the event ids seen for that one stimulus. Each observed
   kind is determined by its recorded timestamp.

   Keeping only the stimuli somebody asked about cost a whole ledger read for
   each new wake, since a stimulus asked about for the first time cannot be
   answered from what was read before. On 2026-12-22 the ledgers held 223 MB,
   the largest 42 MB with about 8,600 stimuli.

   Bounding the scan by the wake's [started_at] would be wrong, and the
   reason is not obvious: [Keeper_wake_enqueued] carries an
   [occurrence_status], and [Keeper_wake_already_acked] means the wake is a
   repeat for a stimulus enqueued much earlier. Starting the read there drops
   that stimulus's evidence and the dashboard shows "no evidence" for a
   reaction that happened (issue #33798). *)
(* The read covers the whole ledger, so the range starts before any month
   directory could exist. [Dated_jsonl] lists the month directories that are
   there and ignores the rest of the range, so an early date costs nothing. *)
let event_queue_reaction_evidence_epoch = "1970-01-01"

type event_queue_reaction_evidence_cache =
  { mu : Stdlib.Mutex.t
  ; mutable cursor : Dated_jsonl.append_cursor option
  ; stimuli : (string, event_queue_reaction_evidence_accumulator) Hashtbl.t
  }

(* Keyed by the store directory, so two base paths never share an entry and a
   test working in its own directory starts with an empty cache. The table's
   mutex covers only the lookup. Each Keeper's ledger is read under its own, so
   a long first read holds up nobody asking about another Keeper. An entry is
   never removed: a reader may be waiting on its mutex. *)
let event_queue_reaction_evidence_caches
  : (string, event_queue_reaction_evidence_cache) Hashtbl.t
  =
  Hashtbl.create 8
;;

let event_queue_reaction_evidence_caches_mu = Stdlib.Mutex.create ()

let event_queue_reaction_evidence_cache base_dir =
  Stdlib.Mutex.protect event_queue_reaction_evidence_caches_mu (fun () ->
    match Hashtbl.find_opt event_queue_reaction_evidence_caches base_dir with
    | Some cache -> cache
    | None ->
      let cache =
        { mu = Stdlib.Mutex.create (); cursor = None; stimuli = Hashtbl.create 8 }
      in
      Hashtbl.replace event_queue_reaction_evidence_caches base_dir cache;
      cache)
;;

let forget_reaction_evidence cache =
  Hashtbl.reset cache.stimuli;
  cache.cursor <- None
;;

let noted_stimulus cache stimulus_id =
  match Hashtbl.find_opt cache.stimuli stimulus_id with
  | Some accumulator -> accumulator
  | None ->
    let accumulator = empty_event_queue_reaction_evidence_accumulator () in
    Hashtbl.replace cache.stimuli stimulus_id accumulator;
    accumulator
;;

let event_queue_reaction_evidence_batch_result
      ~base_path
      ~keeper_name
      ~stimulus_ids
  =
  if List.exists (String.equal "") stimulus_ids
  then Error Evidence_invalid_stimulus_id
  else
    let stimulus_ids = unique_stimulus_ids stimulus_ids in
    match stimulus_ids with
    | [] -> Ok []
    | _ ->
      let open Result.Syntax in
      let* store = checked_store ~base_path ~keeper_name |> Result.map_error
          (fun error -> Evidence_read_error error) in
      let base_dir = Dated_jsonl.base_dir store in
      let until = Jsonl_writer.day_key ~ts:(Time_compat.now ()) in
      (* The incremental reader uses native channels/stat. Keep that I/O and
         waiting for the native cache mutex off the caller's Eio domain. *)
      Eio_guard.run_in_systhread ~label:"keeper-reaction-evidence" (fun () ->
      let cache = event_queue_reaction_evidence_cache base_dir in
      Stdlib.Mutex.protect cache.mu (fun () ->
        let advance () =
          Dated_jsonl.fold_range_appended_result
            store
            ~since:event_queue_reaction_evidence_epoch
            ~until
            ~cursor:cache.cursor
            ~init:()
            ~f:(fun () row ->
              match string_field "stimulus_id" row with
              | Some stimulus_id ->
                note_event_queue_reaction_evidence_row
                  ~keeper_name
                  (noted_stimulus cache stimulus_id)
                  row
              | None -> ())
        in
        let refresh () =
          match advance () with
          | Error _ as error -> error
          | Ok (Dated_jsonl.Appended _ as value) -> Ok value
          | Ok Dated_jsonl.Cursor_invalidated ->
            forget_reaction_evidence cache;
            advance ()
        in
        match refresh () with
        | exception exn ->
          (* A callback/cancellation may interrupt a partially advanced mutable
             accumulator. Never retain it with the old cursor for a retry. *)
          let backtrace = Printexc.get_raw_backtrace () in
          forget_reaction_evidence cache;
          Printexc.raise_with_backtrace exn backtrace
        | Error error ->
          forget_reaction_evidence cache;
          Error (Evidence_read_error error)
        | Ok Dated_jsonl.Cursor_invalidated ->
          forget_reaction_evidence cache;
          Error
            (Evidence_read_error
               (Dated_jsonl.Io_error
                  { operation = Dated_jsonl.Read_file; path = base_dir;
                    detail = "fresh reaction evidence cursor was invalidated" }))
        | Ok (Dated_jsonl.Appended ((), cursor)) ->
          cache.cursor <- Some cursor;
          Ok
            (List.map
               (fun stimulus_id ->
                  let accumulator =
                    match Hashtbl.find_opt cache.stimuli stimulus_id with
                    | Some accumulator -> accumulator
                    | None -> empty_event_queue_reaction_evidence_accumulator ()
                  in
                  ( stimulus_id
                  , event_queue_reaction_evidence_of_accumulator
                      ~keeper_name
                      ~stimulus_id
                      accumulator ))
               stimulus_ids)))

;;

let event_queue_reaction_evidence_result ~base_path ~keeper_name ~stimulus_id =
  match
    event_queue_reaction_evidence_batch_result
      ~base_path
      ~keeper_name
      ~stimulus_ids:[ stimulus_id ]
  with
  | Error _ as error -> error
  | Ok [ (_, evidence) ] -> Ok evidence
  | Ok _ -> Error Evidence_invalid_stimulus_id
;;

(* RFC redelivered-wake-shows-its-prior-attempts D3. The projection above
   folds a stimulus's [turn_finished] rows into the latest disposition,
   because a consumption verdict only needs the last word. A redelivered
   wake needs the opposite: every attempt, in order, each with the boundary
   that closed it. The rows are already durable - every attempt appends
   under the same deterministic event id - so this is a read, and the only
   thing that tells two attempts apart is [recorded_at]. *)
type turn_attempt =
  { attempt : int
  ; started_at : float
  ; disposition : Turn_disposition.t option
  ; finished_at : float option
  }

type turn_attempts_outcome =
  | Attempts_complete of turn_attempt list
  | Attempts_quarantined of
      { attempts : turn_attempt list
      ; quarantined_record_count : int
      ; first_reason : row_quarantine_reason
      }

(* Pure pairing over two timestamp lists, each in [recorded_at] order. A
   finished row takes the nearest earlier start that is still open: the last
   open entry at or before it. A start later than the boundary is skipped,
   not paired - a boundary cannot precede the turn it closes. [not_before] is
   applied before pairing, so the calling turn's own entry row is left out
   and has no boundary to mispair. *)
let turn_attempts_of_rows ~not_before ~started_at ~finished_at =
  let kept =
    List.filter
      (fun started_at ->
         match not_before with
         | None -> true
         | Some floor -> Float.compare started_at floor < 0)
      started_at
  in
  let open_starts = List.map (fun started_at -> (started_at, ref None)) kept in
  let open_starts = Array.of_list open_starts in
  let pair (finished_at, disposition) =
    let rec find index =
      if index < 0
      then ()
      else
        let started_at, boundary = open_starts.(index) in
        let is_open = match !boundary with None -> true | Some _ -> false in
        if is_open && Float.compare started_at finished_at <= 0
        then boundary := Some (disposition, finished_at)
        else find (index - 1)
    in
    find (Array.length open_starts - 1)
  in
  List.iter pair finished_at;
  List.mapi
    (fun index (started_at, boundary) ->
       let disposition, finished_at =
         match !boundary with
         | None -> None, None
         | Some (disposition, finished_at) -> Some disposition, Some finished_at
       in
       { attempt = index + 1; started_at; disposition; finished_at })
    (Array.to_list open_starts)
;;

let event_queue_turn_attempts_result
      ~not_before
      ~base_path
      ~keeper_name
      ~stimulus_id
  =
  if String.equal stimulus_id ""
  then Error Evidence_invalid_stimulus_id
  else
    let started_at = ref [] in
    let finished_at = ref [] in
    let quarantined_record_count = ref 0 in
    let first_reason : row_quarantine_reason option ref = ref None in
    let note_parsed_row row =
      match string_field "stimulus_id" row with
      | Some candidate when String.equal candidate stimulus_id ->
        (match decode_current_row ~keeper_name row with
         | Ok (Current_reaction { metadata; reaction = Turn_started_reaction }) ->
           started_at := metadata.recorded_at :: !started_at
         | Ok
             ( Current_reaction
                 { metadata; reaction = Turn_finished_reaction disposition }
             ) ->
           finished_at := (metadata.recorded_at, disposition) :: !finished_at
         | Ok (Current_stimulus _)
         | Ok (Current_reaction { reaction = Event_queue_ack_reaction _; _ })
         | Ok (Current_reaction { reaction = Event_queue_cancelled_reaction _; _ })
           ->
           ()
         | Error reason ->
           incr quarantined_record_count;
           (match !first_reason with
            | Some _ -> ()
            | None -> first_reason := Some reason))
      | _ -> ()
    in
    (* The scan covers the whole ledger, as the evidence projection does: a
       stimulus's rows can sit in any day partition, and bounding the read
       by a time the caller guesses is how #33798 showed "no evidence" for a
       reaction that happened. *)
    let scan () =
      iter_all_entries_result ~base_path ~keeper_name
        (function
          | Dated_jsonl.Parsed row -> note_parsed_row row
          | Dated_jsonl.Malformed_json _ -> ())
    in
    match Eio_guard.run_in_systhread ~label:"keeper-turn-attempts" scan with
    | Error error -> Error (Evidence_read_error error)
    | Ok () ->
      let attempts =
        turn_attempts_of_rows
          ~not_before
          ~started_at:(List.sort Float.compare !started_at)
          ~finished_at:
            (List.sort
               (fun (left, _) (right, _) -> Float.compare left right)
               !finished_at)
      in
      (match !first_reason with
       | None -> Ok (Attempts_complete attempts)
       | Some first_reason ->
         Ok
           (Attempts_quarantined
              { attempts
              ; quarantined_record_count = !quarantined_record_count
              ; first_reason
              }))
;;

let current_row_matches_source_reaction ~reaction_matches ~post_id ~expected_stimulus_kind = function
  | Current_reaction { metadata; reaction }
    when reaction_matches
           (reaction_kind_of_reaction reaction)
           (transition_receipt_of_reaction reaction) ->
    (match Json_util.assoc_member_opt "reaction" metadata.raw with
     | Some reaction ->
       string_field "post_id" reaction = Some post_id
       && string_field "stimulus_kind" reaction = Some expected_stimulus_kind
     | None -> false)
  | Current_stimulus _ | Current_reaction _ -> false
;;

let event_queue_reaction_seen_for_source_result
    ~reaction_matches
    ~base_path
    ~keeper_name
    ~post_id
    ~stimulus_kind
  =
  if String.equal post_id ""
  then Error Evidence_invalid_stimulus_id
  else
    let reaction_seen = ref false in
    let expected_stimulus_kind = stimulus_kind_to_string stimulus_kind in
    let note_parsed_row row =
      match decode_current_row ~keeper_name row with
      | Ok row ->
        if current_row_matches_source_reaction ~reaction_matches ~post_id
             ~expected_stimulus_kind row then reaction_seen := true
      | Error _ -> ()
    in
    match
      iter_all_entries_result ~base_path ~keeper_name (function
        | Dated_jsonl.Parsed row -> note_parsed_row row
        | Dated_jsonl.Malformed_json _ -> ())
    with
    | Error error -> Error (Evidence_read_error error)
    | Ok () -> Ok !reaction_seen
;;

let delivery_reaction_matches reaction_kind transition_receipt =
  match reaction_kind, transition_receipt with
  | Turn_started, None
  | (Event_queue_ack | Event_queue_cancelled), Some _ -> true
  (* A finished row is the turn's outcome, not its delivery: delivery is
     proven by entry and by the queue transitions. *)
  | Turn_finished, _
  | Turn_started, Some _
  | (Event_queue_ack | Event_queue_cancelled), None -> false
;;

let event_queue_delivery_seen_for_source_result =
  event_queue_reaction_seen_for_source_result ~reaction_matches:delivery_reaction_matches
;;

type incomplete_delivery_evidence =
  { malformed_row_count : int
  ; semantic_invalid_row_count : int
  ; first_reason : row_quarantine_reason
  }

type strict_delivery_evidence_error =
  | Delivery_evidence_unavailable of event_queue_reaction_evidence_error
  | Evidence_incomplete of incomplete_delivery_evidence

let strict_delivery_evidence_error_to_string = function
  | Delivery_evidence_unavailable error -> event_queue_reaction_evidence_error_to_string error
  | Evidence_incomplete { malformed_row_count; semantic_invalid_row_count; first_reason } ->
    Printf.sprintf
      "reaction ledger delivery evidence incomplete: malformed_rows=%d semantic_invalid_rows=%d first_reason=%s"
      malformed_row_count semantic_invalid_row_count (row_quarantine_reason_to_string first_reason)
;;

(* What the rows of some day files say about delivery. [proven] holds the
   [(post_id, stimulus_kind)] of every row that proves a delivery, and
   [finished] those whose row this Keeper finished or cancelled: a handover
   delivers a row to another Keeper's queue without finishing it, and the
   row can come back. [rows] counts every row read; the other fields count
   the rows that could not be read as evidence, with the reason of the first
   one. The value is a pure function of the rows and [keeper_name], which
   lets a day file's part be kept while the file only grows. *)
module Delivery_source_set = Set.Make (struct
  type t = string * stimulus_kind

  let compare = Stdlib.compare
end)

type delivery_evidence =
  { proven : Delivery_source_set.t
  ; finished : Delivery_source_set.t
  ; rows : int
  ; malformed_rows : int
  ; semantic_invalid_rows : int
  ; first_invalid : row_quarantine_reason option
  }

let no_delivery_evidence =
  { proven = Delivery_source_set.empty
  ; finished = Delivery_source_set.empty
  ; rows = 0
  ; malformed_rows = 0
  ; semantic_invalid_rows = 0
  ; first_invalid = None
  }
;;

let note_first_invalid evidence reason =
  match evidence.first_invalid with
  | None -> Some reason
  | Some _ as first -> first
;;

let add_delivery_evidence ~keeper_name evidence entry =
  let evidence = { evidence with rows = evidence.rows + 1 } in
  match entry with
  | Dated_jsonl.Malformed_json _ ->
    { evidence with
      malformed_rows = evidence.malformed_rows + 1
    ; first_invalid = note_first_invalid evidence Malformed_json_row
    }
  | Dated_jsonl.Parsed row ->
    (match decode_current_row ~keeper_name row with
     | Error reason ->
       { evidence with
         semantic_invalid_rows = evidence.semantic_invalid_rows + 1
       ; first_invalid = note_first_invalid evidence reason
       }
     | Ok (Current_stimulus _) -> evidence
     | Ok (Current_reaction { metadata; reaction }) ->
       let receipt = transition_receipt_of_reaction reaction in
       if not (delivery_reaction_matches (reaction_kind_of_reaction reaction) receipt)
       then evidence
       else
         let reference = match Json_util.assoc_member_opt "reaction" metadata.raw with
           | None -> Error Missing_reaction
           | Some reaction -> decode_reaction_stimulus_reference reaction in
         match reference with
         | Ok source ->
             let finished =
               match receipt with
               | Some
                   { transition =
                       ( Keeper_event_queue_state.Ack_source_terminal _
                       | Keeper_event_queue_state.Cancel_accepted _ )
                   ; _
                   } -> Delivery_source_set.add source evidence.finished
               | Some { transition = Keeper_event_queue_state.Transfer_accepted _; _ }
               (* A turn's entry, which the match above admits without a receipt. *)
               | None -> evidence.finished
             in
             { evidence with proven = Delivery_source_set.add source evidence.proven; finished }
         | Error reason ->
             { evidence with semantic_invalid_rows = evidence.semantic_invalid_rows + 1;
               first_invalid = note_first_invalid evidence reason })
;;

(* [later] holds the rows of files after the ones [earlier] holds, so the
   first invalid row of the pair is the earlier one's when it has any. *)
let append_delivery_evidence earlier later =
  { proven = Delivery_source_set.union earlier.proven later.proven
  ; finished = Delivery_source_set.union earlier.finished later.finished
  ; rows = earlier.rows + later.rows
  ; malformed_rows = earlier.malformed_rows + later.malformed_rows
  ; semantic_invalid_rows = earlier.semantic_invalid_rows + later.semantic_invalid_rows
  ; first_invalid =
      (match earlier.first_invalid with
       | Some _ as first -> first
       | None -> later.first_invalid)
  }
;;

(* One pass over [store] from the day of [not_before] on. [0.] means no
   floor: the whole ledger, as before. *)
let read_delivery_evidence_uncached ~keeper_name store ~not_before =
  let evidence = ref no_delivery_evidence in
  let visit entry = evidence := add_delivery_evidence ~keeper_name !evidence entry in
  let read_result =
    if not_before <= 0.
    then Dated_jsonl.iter_all_entries_result store visit
    else
      Dated_jsonl.iter_range_entries_result store
        ~since:(Jsonl_writer.day_key ~ts:not_before) ~until:"9999-12-31"
        visit
  in
  Result.map (fun () -> !evidence) read_result
;;

(* A day file is append-only and a day behind the clock gets no more rows, so
   the evidence a file gave stays right and only the rows it gained since are
   read. Without this every ask the wake pass inspects read the whole ledger
   again, and the pass held the server for over a minute (#43299).

   Each entry keeps the cursor [Dated_jsonl] issued for that file with the
   evidence read up to it. Rotation, shrinkage and same-size edits invalidate
   the cursor and the file is read again from its start. A file that cannot be
   read incrementally (a torn trailing row, say) is read by
   [read_delivery_evidence_uncached] instead, which judges it as before.
   Keyed by file path, so two base paths never share an entry. *)
type delivery_evidence_file =
  { cursor : Dated_jsonl.append_cursor
  ; read_through_bytes : int
  ; file_evidence : delivery_evidence
  ; last_accessed : int
  }

let max_delivery_evidence_files = 256
let delivery_evidence_files : (string, delivery_evidence_file) Hashtbl.t = Hashtbl.create 64
let delivery_evidence_files_clock = ref 0
(* Taken by [read_delivery_evidence] on the caller, before the read goes to
   the pool. *)
let delivery_evidence_files_lock = Cross_context_mutex.create ()

let delivery_evidence_scan_store_label = "reaction_ledger_delivery"

let file_size path =
  match Unix.stat path with
  | stats -> stats.Unix.st_size
  | exception Unix.Unix_error _ -> 0
;;

(* Called with [delivery_evidence_files_lock] held. *)
let read_delivery_evidence_file ~keeper_name path =
  let read ~cursor ~init =
    Dated_jsonl.fold_file_appended_entries_result path ~cursor ~init
      ~f:(add_delivery_evidence ~keeper_name)
  in
  let keep ~scanned_from (file_evidence, cursor) =
    let read_through_bytes = file_size path in
    Otel_metric_store_core.inc_counter
      Otel_builtin_metric_names.metric_telemetry_scanned_bytes
      ~labels:[ ("store", delivery_evidence_scan_store_label) ]
      ~delta:(Float.of_int (max 0 (read_through_bytes - scanned_from)))
      ();
    incr delivery_evidence_files_clock;
    let last_accessed = !delivery_evidence_files_clock in
    if (not (Hashtbl.mem delivery_evidence_files path))
       && Hashtbl.length delivery_evidence_files >= max_delivery_evidence_files
    then (
      let oldest =
        Hashtbl.fold
          (fun k entry acc ->
             match acc with
             | None -> Some (k, entry.last_accessed)
             | Some (_, min_seq) when entry.last_accessed < min_seq ->
               Some (k, entry.last_accessed)
             | Some _ -> acc)
          delivery_evidence_files
          None
      in
      Option.iter (fun (k, _) -> Hashtbl.remove delivery_evidence_files k) oldest);
    Hashtbl.replace
      delivery_evidence_files
      path
      { cursor; read_through_bytes; file_evidence; last_accessed };
    Ok file_evidence
  in
  let from_start () =
    match read ~cursor:None ~init:no_delivery_evidence with
    | Error _ as error -> error
    | Ok (Dated_jsonl.Appended (evidence, cursor)) -> keep ~scanned_from:0 (evidence, cursor)
    | Ok Dated_jsonl.Cursor_invalidated ->
      Error
        (Dated_jsonl.Io_error
           { operation = Dated_jsonl.Read_file
           ; path
           ; detail = "a delivery evidence read without a cursor was invalidated"
           })
  in
  match Hashtbl.find_opt delivery_evidence_files path with
  | None -> from_start ()
  | Some previous ->
    (match read ~cursor:(Some previous.cursor) ~init:previous.file_evidence with
     | Error _ as error -> error
     | Ok (Dated_jsonl.Appended (evidence, cursor)) ->
       keep ~scanned_from:previous.read_through_bytes (evidence, cursor)
     | Ok Dated_jsonl.Cursor_invalidated ->
       Hashtbl.remove delivery_evidence_files path;
       from_start ())
;;

(* Called with [delivery_evidence_files_lock] held. *)
let read_delivery_evidence_cached ~keeper_name store ~not_before =
  let open Result.Syntax in
  let* paths =
    Dated_jsonl.range_day_file_paths_result store
      ~since:(Jsonl_writer.day_key ~ts:not_before) ~until:"9999-12-31"
  in
  List.fold_left
    (fun acc path ->
       let* acc = acc in
       let* file_evidence = read_delivery_evidence_file ~keeper_name path in
       Ok (append_delivery_evidence acc file_evidence))
    (Ok no_delivery_evidence)
    paths
;;

(* A group probe or an intake can hold the queue owner while it
   reads delivery evidence. A recovery job on the shared executor can
   already be waiting for that owner. Never acquire a pool slot here,
   including on the cache miss path or while holding the cache lock.
   The system thread owns open/read/close. The caller serializes cache
   updates until the thread returns, even during cancellation. *)
let read_delivery_evidence ~keeper_name store ~not_before =
  let offload read =
    Eio_guard.run_in_systhread ~label:"keeper-delivery-evidence" read
  in
  let uncached () =
    offload (fun () -> read_delivery_evidence_uncached ~keeper_name store ~not_before)
  in
  if not_before <= 0.
  then uncached ()
  else
    match
      Cross_context_mutex.with_durable_lock delivery_evidence_files_lock (fun () ->
        offload (fun () -> read_delivery_evidence_cached ~keeper_name store ~not_before))
    with
    | Ok _ as evidence -> evidence
    | Error _ -> uncached ()
;;

type strict_source_delivery_snapshot = delivery_evidence

let strict_source_delivery_snapshot_result ~base_path ~keeper_name ~since =
  Result.bind (checked_store ~base_path ~keeper_name) (fun store ->
    read_delivery_evidence ~keeper_name store ~not_before:since)
  |> Result.map_error (fun error -> Delivery_evidence_unavailable (Evidence_read_error error))
;;

let strict_source_delivery_snapshot_rows snapshot = snapshot.rows

let strict_source_delivery_snapshot_incomplete snapshot =
  match snapshot.first_invalid with
  | None -> None
  | Some first_reason ->
    Some
      { malformed_row_count = snapshot.malformed_rows
      ; semantic_invalid_row_count = snapshot.semantic_invalid_rows
      ; first_reason
      }
;;

let source_in_snapshot sources snapshot ~post_id ~stimulus_kind =
  if String.equal post_id "" then
    Error (Delivery_evidence_unavailable Evidence_invalid_stimulus_id)
  else if Delivery_source_set.mem (post_id, stimulus_kind) sources then Ok true
  else match strict_source_delivery_snapshot_incomplete snapshot with
    | None -> Ok false
    | Some incomplete -> Error (Evidence_incomplete incomplete)
;;

let source_delivery_seen_in_snapshot snapshot ~post_id ~stimulus_kind =
  source_in_snapshot snapshot.proven snapshot ~post_id ~stimulus_kind
;;

(* Over every retained day: the Keeper may have finished the event before
   the row now handed to it arrived anywhere. The caller holds this Keeper's
   queue lock, and a worker of the shared pool can be waiting on that lock,
   so the read runs on its own thread, as the verdict history's does. *)
let source_finished_result ~base_path ~keeper_name (source : Keeper_event_queue.stimulus) =
  let open Result.Syntax in
  let* store = checked_store ~base_path ~keeper_name
      |> Result.map_error Dated_jsonl.read_error_to_string in
  match
    Eio_guard.run_in_systhread ~label:"keeper-transfer-finished" (fun () ->
      read_delivery_evidence_uncached ~keeper_name store ~not_before:0.)
  with
  | Error error ->
    Error
      (strict_delivery_evidence_error_to_string
         (Delivery_evidence_unavailable (Evidence_read_error error)))
  | Ok snapshot ->
    source_in_snapshot snapshot.finished snapshot ~post_id:source.post_id
      ~stimulus_kind:(stimulus_kind_of_event_queue source)
    |> Result.map_error strict_delivery_evidence_error_to_string
;;

let encode_one ~keeper_name receipt stimulus =
  event_queue_transition_reaction_json ~keeper_name ~source_index:0 ~source_count:1
    ~transition_source:(transition_source_of_stimulus stimulus) receipt stimulus

let retained_board_result ~base_path ~keeper_name source =
  let open Result.Syntax in
  let* store = checked_store ~base_path ~keeper_name
      |> Result.map_error Dated_jsonl.read_error_to_string in
  Keeper_verdict_history.retained_board_result ~store ~keeper_name
    ~encode:(encode_one ~keeper_name) source

let retained_verdict_result ~base_path ~keeper_name source =
  let open Result.Syntax in
  let* store = checked_store ~base_path ~keeper_name
      |> Result.map_error Dated_jsonl.read_error_to_string in
  Keeper_verdict_history.retained_result ~store ~keeper_name
    ~encode:(encode_one ~keeper_name) source
;;

let transfer_history ~base_path ~keeper_name : Keeper_event_queue_persistence.transfer_history =
  { retained_verdict = retained_verdict_result ~base_path ~keeper_name
  ; schedule_receipt = schedule_occurrence_receipt_result ~base_path ~keeper_name
  ; source_finished = source_finished_result ~base_path ~keeper_name
  }
;;

let event_queue_delivery_seen_for_source_strict_result
      ~not_before ~base_path ~keeper_name ~post_id ~stimulus_kind =
  if String.equal post_id "" then
    Error (Delivery_evidence_unavailable Evidence_invalid_stimulus_id)
  else
    Result.bind
      (strict_source_delivery_snapshot_result ~base_path ~keeper_name ~since:not_before)
      (fun snapshot -> source_delivery_seen_in_snapshot snapshot ~post_id ~stimulus_kind)
;;

let nested_string_field outer inner json =
  match Json_util.assoc_member_opt outer json with
  | Some nested -> string_field inner nested
  | None -> None
;;

let nested_float_field outer inner json =
  match Json_util.assoc_member_opt outer json with
  | Some nested -> float_field inner nested
  | None -> None
;;

let summary_schema = "keeper.reaction_ledger.summary.v2"
let fleet_summary_schema = "keeper.reaction_ledger.fleet_summary.v3"

let cap_list limit values =
  let rec loop remaining acc = function
    | [] -> List.rev acc
    | _ when remaining <= 0 -> List.rev acc
    | value :: rest -> loop (remaining - 1) (value :: acc) rest
  in
  loop limit [] values
;;

module String_count_map = Map.Make (String)

let add_string_count key delta counts =
  let current =
    match String_count_map.find_opt key counts with
    | Some value -> value
    | None -> 0
  in
  String_count_map.add key (current + delta) counts
;;

let increment_string_count key counts = add_string_count key 1 counts

let sorted_string_count_pairs counts =
  String_count_map.bindings counts
  |> List.sort (fun (left_name, left_count) (right_name, right_count) ->
    let count_cmp = Int.compare right_count left_count in
    if count_cmp <> 0 then count_cmp else String.compare left_name right_name)
;;

let string_count_map_json ~field counts =
  sorted_string_count_pairs counts
  |> List.map (fun (name, count) ->
    `Assoc [ field, `String name; "count", `Int count ])
  |> fun values -> `List values
;;

type durable_event_queue_health =
  { keeper_name : string
  ; durable_event_queue_count : int
  ; durable_event_queue_pending_count : int
  ; immediate_count : int
  ; oldest_source_arrived_at : float option
  ; newest_source_arrived_at : float option
  ; selections : Keeper_event_queue_state.pending_selection list
  ; payload_kind_counts : (string * int) list
  ; read_errors : Keeper_event_queue_persistence.snapshot_read_error list
  }

let payload_kind_count_pairs stimuli =
  List.fold_left
    (fun counts (stimulus : Keeper_event_queue.stimulus) ->
      increment_string_count
        (Keeper_event_queue.payload_kind_label stimulus.payload)
        counts)
    String_count_map.empty
    stimuli
  |> sorted_string_count_pairs
;;

let durable_event_queue_health ~base_path ~keeper_name =
  let snapshot =
    Keeper_event_queue_persistence.load_selections_with_errors ~base_path ~keeper_name
  in
  let stimuli = List.map (fun (selection : Keeper_event_queue_state.pending_selection) ->
    selection.source) snapshot.pending in
  let oldest_source_arrived_at, newest_source_arrived_at =
    List.fold_left
      (fun (oldest, newest) (stimulus : Keeper_event_queue.stimulus) ->
        let arrived_at = stimulus.arrived_at in
        ( (match oldest with
           | None -> Some arrived_at
           | Some value -> Some (Float.min value arrived_at))
        , match newest with
          | None -> Some arrived_at
          | Some value -> Some (Float.max value arrived_at) ))
      (None, None)
      stimuli
  in
  let immediate_count =
    List.fold_left
      (fun acc (stimulus : Keeper_event_queue.stimulus) ->
        match Keeper_stimulus_wake_policy.effective_urgency stimulus with
        | Keeper_event_queue.Immediate -> acc + 1
        | Normal | Low -> acc)
      0
      stimuli
  in
  { keeper_name
  ; durable_event_queue_count = List.length stimuli
  ; durable_event_queue_pending_count = List.length snapshot.pending
  ; immediate_count
  ; oldest_source_arrived_at
  ; newest_source_arrived_at
  ; selections = snapshot.pending
  ; payload_kind_counts = payload_kind_count_pairs stimuli
  ; read_errors = snapshot.read_errors
  }
;;

let durable_event_queue_health_json ~now health =
  let float_opt_to_json = function
    | None -> `Null
    | Some value -> `Float value
  in
  let age_opt_to_json = function
    | None -> `Null
    | Some value -> `Int (int_of_float (max 0.0 (now -. value)))
  in
  let read_errors_json =
    List.map
      (fun (error : Keeper_event_queue_persistence.snapshot_read_error) ->
        `Assoc
          [ ( "kind"
            , `String
                (Keeper_event_queue_persistence.snapshot_read_error_kind_to_string
                   error.kind) )
          ; ( "path"
            , match error.path with
              | Some path -> `String path
              | None -> `Null )
          ; "message", `String error.message
          ])
      health.read_errors
  in
  `Assoc
    [ "keeper_name", `String health.keeper_name
    ; "durable_event_queue_count", `Int health.durable_event_queue_count
    ; ( "durable_event_queue_pending_count"
      , `Int health.durable_event_queue_pending_count )
    ; "immediate_count", `Int health.immediate_count
    ; "oldest_source_arrived_at_unix", float_opt_to_json health.oldest_source_arrived_at
    ; "oldest_source_age_seconds", age_opt_to_json health.oldest_source_arrived_at
    ; "newest_source_arrived_at_unix", float_opt_to_json health.newest_source_arrived_at
    ; "newest_source_age_seconds", age_opt_to_json health.newest_source_arrived_at
    ; "queue_residence", Keeper_event_queue_persistence.(queue_residence_to_yojson
        (queue_residence_of_selections ~now ~complete:(health.read_errors = []) health.selections))
    ; "read_error_count", `Int (List.length health.read_errors)
    ; "read_errors", `List read_errors_json
    ; ( "payload_kind_counts"
      , `List
          (List.map
             (fun (payload_kind, count) ->
               `Assoc [ "payload_kind", `String payload_kind; "count", `Int count ])
             health.payload_kind_counts) )
    ]
;;

let compare_board_cursor_token (ts_a, post_id_a) (ts_b, post_id_b) =
  let cmp = Float.compare ts_a ts_b in
  if cmp <> 0 then cmp else Option.compare String.compare post_id_a post_id_b
;;

let board_stimulus_token metadata stimulus_kind =
  match stimulus_kind with
  | Board_signal ->
    let updated_at =
      nested_float_field "stimulus" "board_updated_at_unix" metadata.raw
    in
    let post_id = nested_string_field "stimulus" "post_id" metadata.raw in
    Option.map (fun timestamp -> timestamp, post_id) updated_at
  | Bootstrap | Fusion_completed | Schedule_due
  | Connector_attention | Hitl_resolved | Ask_answered
  | Completion_authority_rejected
  | Task_outcome
  | Task_cancelled
  | Workspace_message
  | Delegate_completed
  | Composition_completed | Fork_completed | Owned_job_completed | Check_run_finished
  | Tool_result_ready | Patchbay_event -> None
;;

(* The per-keeper status this module publishes. The fleet roll-up used to
   recover it by reading back the JSON it had just written and comparing the
   string, so a renamed value or a missing field read as "not degraded" with
   nothing to fail the build (#27560). The value travels beside the JSON now
   and the string exists only at the boundary. *)
type keeper_summary_status =
  | Summary_empty
  | Summary_ok
  | Summary_degraded
  | Summary_unknown
  | Summary_unavailable
      (** The store could not be reached at all, which is not the same as
          reaching it and finding nothing ([Summary_empty]) or reading it and
          finding trouble ([Summary_degraded]). It was emitted as a bare
          string beside a four-case type, so the vocabulary a reader had to
          handle was one wider than anything in the code said (#27560). *)

let keeper_summary_status_to_string = function
  | Summary_empty -> "empty"
  | Summary_ok -> "ok"
  | Summary_degraded -> "degraded"
  | Summary_unknown -> "unknown"
  | Summary_unavailable -> "unavailable"
;;

type pending_queue_observation =
  | Queue_unobserved
  | Queue_observed of
      { owner_lifecycle : Keeper_event_queue_persistence.owner_lifecycle
      ; stimulus_ids : Event_id_set.t
      }

let pending_needs_attention observation stimulus_id =
  match observation with
  | Queue_unobserved -> true
  | Queue_observed { owner_lifecycle; stimulus_ids } ->
    if not (Event_id_set.mem stimulus_id stimulus_ids)
    then true
    else
      match owner_lifecycle with
      | Keeper_event_queue_persistence.Runnable
      | Retained_disabled
      | Paused_dead -> false
      | Recoverable
      | Shutdown_fenced
      | Lifecycle_unknown _ -> true
;;

type keeper_summary =
  { status : keeper_summary_status
  ; pending_attention_count : int
  ; json : Yojson.Safe.t
  }

let summarize_rows ~keeper_name ~pending_queue rows =
  let scanned_row_count = List.length rows in
  let current_event_ids = ref Event_id_set.empty in
  let row_count = ref 0 in
  let stimulus_count = ref 0 in
  let reaction_count = ref 0 in
  let turn_started_count = ref 0 in
  let turn_finished_count = ref 0 in
  let event_queue_ack_count = ref 0 in
  let event_queue_cancelled_count = ref 0 in
  let quarantined_row_count = ref 0 in
  let quarantine_reason_counts = ref String_count_map.empty in
  let latest_recorded_at = ref None in
  let latest_stimulus_id = ref None in
  let stimulus_seen = Hashtbl.create 16 in
  let scheduled_occurrence_ids = ref Event_id_set.empty in
  let reacted_stimulus_ids = ref Event_id_set.empty in
  let board_stimulus_tokens = Hashtbl.create 16 in
  let stimulus_order = ref [] in
  let latest_board_cursor = ref None in
  let cursor_swept_stimulus_count = ref 0 in
  let note_quarantine reason =
    incr quarantined_row_count;
    quarantine_reason_counts :=
      increment_string_count
        (row_quarantine_reason_to_string reason)
        !quarantine_reason_counts
  in
  (* Only schedule occurrences use [post_id] itself as the ledger identity.
     For other kinds an ID can name more than one queue entry (for example,
     separate comments on the same Board post). Do not let one such entry
     certify another. *)
  let is_scheduled_occurrence (metadata : current_row_metadata) stimulus_kind =
    match stimulus_kind with
       | Schedule_due ->
         (match nested_string_field "stimulus" "post_id" metadata.raw with
          | Some post_id -> String.equal post_id metadata.stimulus_id
          | None -> false)
       | Board_signal | Bootstrap | Fusion_completed | Connector_attention
       | Hitl_resolved | Ask_answered | Completion_authority_rejected
       | Task_outcome | Task_cancelled | Workspace_message | Delegate_completed
       | Composition_completed | Tool_result_ready | Fork_completed | Owned_job_completed
       | Check_run_finished
       | Patchbay_event -> false
  in
  let remember_stimulus (metadata : current_row_metadata) stimulus_kind =
    let stimulus_id = metadata.stimulus_id in
    if not (Hashtbl.mem stimulus_seen stimulus_id) then begin
      Hashtbl.add stimulus_seen stimulus_id
        (Event_id_set.mem stimulus_id !reacted_stimulus_ids);
      if is_scheduled_occurrence metadata stimulus_kind then
        scheduled_occurrence_ids := Event_id_set.add stimulus_id !scheduled_occurrence_ids;
      stimulus_order := stimulus_id :: !stimulus_order
    end
  in
  let mark_reacted stimulus_id =
    (* Recovery may append a stimulus observation after its reaction receipt.
       Both rows identify the same occurrence; append order cannot undo proof
       that it reacted. Keep reaction-only identities until their stimulus is
       encountered in this observation window. *)
    reacted_stimulus_ids := Event_id_set.add stimulus_id !reacted_stimulus_ids;
    match Hashtbl.find_opt stimulus_seen stimulus_id with
    | Some _ -> Hashtbl.replace stimulus_seen stimulus_id true
    | None -> ()
  in
  let mark_cursor_swept stimulus_id =
    match Hashtbl.find_opt stimulus_seen stimulus_id with
    | Some false ->
      Hashtbl.replace stimulus_seen stimulus_id true;
      incr cursor_swept_stimulus_count
    | Some true | None -> ()
  in
  let remember_board_stimulus metadata stimulus_kind =
    match board_stimulus_token metadata stimulus_kind with
    | Some stimulus_token ->
      Hashtbl.replace board_stimulus_tokens metadata.stimulus_id stimulus_token;
      (match !latest_board_cursor with
       | Some cursor_token
         when compare_board_cursor_token stimulus_token cursor_token <= 0 ->
         mark_cursor_swept metadata.stimulus_id
       | _ -> ())
    | None -> ()
  in
  let note_reaction_kind reaction_kind transition_receipt =
    match reaction_kind, transition_receipt with
    | Turn_started, None -> incr turn_started_count
    | Turn_finished, None -> incr turn_finished_count
    | Event_queue_ack, Some _ -> incr event_queue_ack_count
    | Event_queue_cancelled, Some _ -> incr event_queue_cancelled_count
    | Turn_finished, Some _
    | Turn_started, Some _
    | (Event_queue_ack | Event_queue_cancelled), None -> ()
  in
  let note_current_row current_row =
    let metadata =
      match current_row with
      | Current_stimulus { metadata; _ }
      | Current_reaction { metadata; _ } -> metadata
    in
    let is_first_observation =
      not (Event_id_set.mem metadata.event_id !current_event_ids)
    in
    latest_recorded_at
      := max_recorded_at !latest_recorded_at (Some metadata.recorded_at);
    if is_first_observation
    then begin
      current_event_ids := Event_id_set.add metadata.event_id !current_event_ids;
      incr row_count;
      latest_stimulus_id := Some metadata.stimulus_id;
      match current_row with
      | Current_stimulus { metadata; stimulus_kind } ->
        incr stimulus_count;
        remember_stimulus metadata stimulus_kind;
        remember_board_stimulus metadata stimulus_kind
      | Current_reaction { metadata; reaction } ->
        incr reaction_count;
        note_reaction_kind
          (reaction_kind_of_reaction reaction)
          (transition_receipt_of_reaction reaction);
        mark_reacted metadata.stimulus_id
    end
    else
      (match current_row with
       | Current_stimulus { metadata; stimulus_kind }
         when not (is_scheduled_occurrence metadata stimulus_kind) ->
         (* Two distinct rows can share the ledger event ID. The previous
            schedule witness is no longer unambiguous in this window. *)
         scheduled_occurrence_ids := Event_id_set.remove metadata.stimulus_id !scheduled_occurrence_ids
       | Current_stimulus _ | Current_reaction _ -> ())
  in
  List.iter
    (function
      | Dated_jsonl.Malformed_json _ -> note_quarantine Malformed_json_row
      | Dated_jsonl.Parsed row ->
        (match decode_current_row ~keeper_name row with
         | Error reason -> note_quarantine reason
         | Ok current_row -> note_current_row current_row))
    rows;
  let pending_stimulus_ids =
    !stimulus_order
    |> List.rev
    |> List.filter (fun id ->
      match Hashtbl.find_opt stimulus_seen id with
      | Some false -> true
      | Some true | None -> false)
  in
  let pending_stimulus_count = List.length pending_stimulus_ids in
  let pending_attention_count =
    List.fold_left
      (fun count stimulus_id ->
        if not (Event_id_set.mem stimulus_id !scheduled_occurrence_ids)
           || pending_needs_attention pending_queue stimulus_id
        then count + 1 else count)
      0
      pending_stimulus_ids
  in
  let degraded_signal_count = pending_attention_count + !quarantined_row_count in
  let status =
    if !row_count = 0 && !quarantined_row_count = 0 then Summary_empty
    else if degraded_signal_count = 0 then Summary_ok
    else Summary_degraded
  in
  { status
  ; pending_attention_count
  ; json = `Assoc
    [ "schema", `String summary_schema
    ; "keeper_name", `String keeper_name
    ; "status", `String (keeper_summary_status_to_string status)
    ; "operator_action_required", `Bool (degraded_signal_count > 0)
    ; "scanned_row_count", `Int scanned_row_count
    ; "row_count", `Int !row_count
    ; "stimulus_count", `Int !stimulus_count
    ; "reaction_count", `Int !reaction_count
    ; "turn_started_count", `Int !turn_started_count
    ; "turn_finished_count", `Int !turn_finished_count
    ; "event_queue_ack_count", `Int !event_queue_ack_count
    ; "event_queue_cancelled_count", `Int !event_queue_cancelled_count
    ; "quarantined_row_count", `Int !quarantined_row_count
    ; ( "quarantine_reason_counts"
      , string_count_map_json ~field:"reason" !quarantine_reason_counts )
    ; "cursor_swept_stimulus_count", `Int !cursor_swept_stimulus_count
    ; "pending_stimulus_count", `Int pending_stimulus_count
    ; "attention_required_stimulus_count", `Int pending_attention_count
    ; ( "pending_stimulus_ids"
      , `List
          (List.map
             (fun value -> `String value)
             (cap_list 8 pending_stimulus_ids)) )
    ; "latest_recorded_at_unix", Json_util.float_opt_to_json !latest_recorded_at
    ; "latest_stimulus_id", Json_util.string_opt_to_json !latest_stimulus_id
    ; "read_error", `Null
    ] }
;;

let error_summary ~keeper_name error =
  { status = Summary_unknown
  ; pending_attention_count = 0
  ; json = `Assoc
    [ "schema", `String summary_schema
    ; "keeper_name", `String keeper_name
    ; "status", `String (keeper_summary_status_to_string Summary_unknown)
    ; "operator_action_required", `Bool true
    ; "scanned_row_count", `Int 0
    ; "row_count", `Int 0
    ; "stimulus_count", `Int 0
    ; "reaction_count", `Int 0
    ; "turn_started_count", `Int 0
    ; "turn_finished_count", `Int 0
    ; "event_queue_ack_count", `Int 0
    ; "event_queue_cancelled_count", `Int 0
    ; "quarantined_row_count", `Int 0
    ; "quarantine_reason_counts", `List []
    ; "cursor_swept_stimulus_count", `Int 0
    ; "pending_stimulus_count", `Int 0
    ; "attention_required_stimulus_count", `Int 0
    ; "pending_stimulus_ids", `List []
    ; "latest_recorded_at_unix", `Null
    ; "latest_stimulus_id", `Null
    ; "read_error", `String error
    ] }
;;

type reaction_tail_stamp =
  { rts_dir_dev : int
  ; rts_dir_ino : int
  ; rts_dir_mtime : float
  ; rts_dir_ctime : float
  ; rts_files : (string * int * int * int * float * float) list
  }

let reaction_tail_cache_mu = Stdlib.Mutex.create ()
let reaction_tail_cache : (string * int, reaction_tail_stamp * Dated_jsonl.recent_entry list) Hashtbl.t =
  Hashtbl.create 64
let reaction_tail_cache_max = 256

let reaction_tail_stamp_of_dir ~now base_dir =
  let settled (st : Unix.stats) =
    now -. st.st_mtime > 0.05 && now -. st.st_ctime > 0.05
  in
  try
    match Unix.lstat base_dir with
    | dir_st when dir_st.Unix.st_kind = Unix.S_DIR && settled dir_st ->
      let months = Sys.readdir base_dir in
      if Array.length months > 6 then None
      else
        let files_acc = ref [] in
        let ok = ref true in
        let total_files = ref 0 in
        Array.iter
          (fun m ->
             if !ok then
               let mpath = Filename.concat base_dir m in
               match Unix.lstat mpath with
               | mst when mst.Unix.st_kind = Unix.S_DIR && settled mst ->
                 files_acc := (m, mst.st_dev, mst.st_ino, 0, mst.st_mtime, mst.st_ctime) :: !files_acc;
                 let days = Sys.readdir mpath in
                 Array.iter
                   (fun d ->
                      if !ok then begin
                        incr total_files;
                        if !total_files > 24 then ok := false
                        else
                          let dpath = Filename.concat mpath d in
                          match Unix.lstat dpath with
                          | dst when dst.Unix.st_kind = Unix.S_REG && settled dst ->
                            files_acc :=
                              (m ^ "/" ^ d, dst.st_dev, dst.st_ino, dst.st_size, dst.st_mtime, dst.st_ctime)
                              :: !files_acc
                          | _ -> ok := false
                      end)
                   days
               | _ -> ok := false)
          months;
        if not !ok then None
        else
          let sorted =
            List.sort (fun (a, _, _, _, _, _) (b, _, _, _, _, _) -> String.compare a b) !files_acc
          in
          Some
            { rts_dir_dev = dir_st.st_dev
            ; rts_dir_ino = dir_st.st_ino
            ; rts_dir_mtime = dir_st.st_mtime
            ; rts_dir_ctime = dir_st.st_ctime
            ; rts_files = sorted
            }
    | _ -> None
  with Unix.Unix_error _ | Sys_error _ -> None

let equal_reaction_tail_stamp a b =
  a.rts_dir_dev = b.rts_dir_dev
  && a.rts_dir_ino = b.rts_dir_ino
  && Float.equal a.rts_dir_mtime b.rts_dir_mtime
  && Float.equal a.rts_dir_ctime b.rts_dir_ctime
  && List.length a.rts_files = List.length b.rts_files
  && List.for_all2
       (fun (p1, d1, i1, s1, m1, c1) (p2, d2, i2, s2, m2, c2) ->
          String.equal p1 p2
          && d1 = d2
          && i1 = i2
          && s1 = s2
          && Float.equal m1 m2
          && Float.equal c1 c2)
       a.rts_files
       b.rts_files

let read_recent_cached ~base_path ~keeper_name ~limit =
  let open Result.Syntax in
  let* store = checked_store ~base_path ~keeper_name in
  let base_dir = Dated_jsonl.base_dir store in
  let now = Time_compat.now () in
  let stamp_opt = reaction_tail_stamp_of_dir ~now base_dir in
  let key = base_dir, limit in
  match stamp_opt with
  | Some stamp ->
    (match
       Stdlib.Mutex.protect reaction_tail_cache_mu (fun () ->
         match Hashtbl.find_opt reaction_tail_cache key with
         | Some (cached_stamp, rows) when equal_reaction_tail_stamp cached_stamp stamp ->
           Some rows
         | Some _ | None -> None)
     with
     | Some rows -> Ok rows
     | None ->
       (match Dated_jsonl.read_recent_result store limit with
        | Ok rows as res ->
          (match reaction_tail_stamp_of_dir ~now:(Time_compat.now ()) base_dir with
           | Some after_stamp when equal_reaction_tail_stamp stamp after_stamp ->
             Stdlib.Mutex.protect reaction_tail_cache_mu (fun () ->
               if Hashtbl.length reaction_tail_cache >= reaction_tail_cache_max then
                 Hashtbl.clear reaction_tail_cache;
               Hashtbl.replace reaction_tail_cache key (stamp, rows))
           | Some _ | None -> ());
          res
        | Error _ as err -> err))
  | None -> Dated_jsonl.read_recent_result store limit

(* The status travels with the JSON so the fleet roll-up can read it without
   parsing what this module just wrote. *)
let summary_with_status ~base_path ~keeper_name ~pending_queue ~limit =
  try
    match read_recent_cached ~base_path ~keeper_name ~limit with
    | Ok rows -> summarize_rows ~keeper_name ~pending_queue rows
    | Error error ->
      error_summary
        ~keeper_name
        (Dated_jsonl.read_error_to_string error)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> error_summary ~keeper_name (Printexc.to_string exn)
;;

let summary_for_keeper ~base_path ~keeper_name ~limit =
  (summary_with_status ~base_path ~keeper_name ~pending_queue:Queue_unobserved ~limit).json
;;

let summary_read_error_count json =
  match Json_util.assoc_member_opt "read_error" json with
  | Some (`String _) -> 1
  | _ -> 0
;;

(* Written out so the exhaustive match is what fails when a case is added,
   rather than a caller quietly missing the new string. *)
let fleet_summary_status_strings =
  List.map
    keeper_summary_status_to_string
    [ Summary_empty; Summary_ok; Summary_degraded; Summary_unknown; Summary_unavailable ]
;;

let unavailable_fleet_summary_json () =
  `Assoc
    [ "schema", `String fleet_summary_schema
    ; "status", `String (keeper_summary_status_to_string Summary_unavailable)
    ; "status_reasons", `List []
    ; "operator_action_required", `Bool false
    ; "keeper_count", `Int 0
    ; "keeper_names", `List []
    ; "scanned_row_count", `Int 0
    ; "row_count", `Int 0
    ; "stimulus_count", `Int 0
    ; "reaction_count", `Int 0
    ; "turn_started_count", `Int 0
    ; "turn_finished_count", `Int 0
    ; "event_queue_ack_count", `Int 0
    ; "event_queue_cancelled_count", `Int 0
    ; "quarantined_row_count", `Int 0
    ; "quarantine_reason_counts", `List []
    ; "quarantined_rows_by_keeper", `List []
    ; "cursor_swept_stimulus_count", `Int 0
    ; "pending_stimulus_count", `Int 0
    ; "attention_required_stimulus_count", `Int 0
    ; "durable_event_queue_count", `Int 0
    ; "durable_event_queue_pending_count", `Int 0
    ; "durable_event_queue_discovered_keeper_count", `Int 0
    ; "durable_event_queue_discovered_keeper_names", `List []
    ; "durable_event_queue_discovery_error", `Null
    ; "durable_event_queue_discovery_error_count", `Int 0
    ; "durable_event_queue_residence", Keeper_event_queue_persistence.(
        queue_residence_to_yojson (Unknown Queue_observation_incomplete))
    ; "durable_event_queue_read_error_count", `Int 0
    ; "durable_event_queue_read_errors_by_keeper", `List []
    ; "durable_event_queue_by_keeper", `List []
    ; "durable_event_queue_payload_counts", `List []
    ; "pending_by_keeper", `List []
    ; "read_error_count", `Int 0
    ; "keepers", `List []
    ]
;;

let fleet_summary_json ~base_path ~keeper_names ~owner_lifecycle ~limit_per_keeper =
  let durable_event_queue_discovery =
    Keeper_event_queue_persistence.discover_keeper_names_with_durable_state
      ~base_path
  in
  let keeper_names =
    List.sort_uniq
      String.compare
      (keeper_names @ durable_event_queue_discovery.keeper_names)
  in
  (* NDT-OK: fleet summary health renders source-age telemetry at the read
     boundary; keeper control flow never branches on this timestamp. *)
  let now = Unix.gettimeofday () in
  let durable_event_queue_summaries =
    List.map (fun keeper_name -> durable_event_queue_health ~base_path ~keeper_name) keeper_names
  in
  let summaries_with_status =
    List.map
      (fun health ->
        let pending_queue =
          if health.read_errors <> []
          then Queue_unobserved
          else
            let stimulus_ids, _, ambiguous_ids =
              List.fold_left
                (fun (ids, seen, ambiguous) (selection : Keeper_event_queue_state.pending_selection) ->
                  match selection.source.payload with
                  | Keeper_event_queue.Schedule_due wake ->
                    let id = stimulus_id_of_event_queue selection.source in
                    let valid = String.equal wake.occurrence_id ""
                      || String.equal wake.occurrence_id selection.source.post_id in
                    let ambiguous =
                      if not valid || Event_id_set.mem id seen
                      then Event_id_set.add id ambiguous
                      else ambiguous in
                    let ids = if valid then Event_id_set.add id ids else ids in
                    ids, Event_id_set.add id seen, ambiguous
                  | Board_routing_pending _ | Board_signal _ | Board_attention _ | Bootstrap
                  | Fusion_completed _ | Connector_attention _ | Hitl_resolved _
                  | Ask_answered _ | Completion_authority_rejected _ | Task_outcome _
                  | Task_cancelled _ | Workspace_message _ | Delegate_completed _
                  | Composition_completed _ | Tool_result_ready _ | Owned_job_completed _ | Check_run_finished _ | Fork_completed _
                  | Patchbay_event _ ->
                    (* A non-scheduled selection can carry the same canonical
                       ledger ID as a scheduled one; its presence makes the
                       schedule witness ambiguous either way. *)
                    let id = stimulus_id_of_event_queue selection.source in
                    ids, Event_id_set.add id seen,
                    (if Event_id_set.mem id seen
                     then Event_id_set.add id ambiguous
                     else ambiguous))
                (Event_id_set.empty, Event_id_set.empty, Event_id_set.empty)
                health.selections
            in
            Queue_observed
              { owner_lifecycle = owner_lifecycle ~keeper_name:health.keeper_name
              ; stimulus_ids = Event_id_set.diff stimulus_ids ambiguous_ids
              }
        in
        summary_with_status
          ~base_path
          ~keeper_name:health.keeper_name
          ~pending_queue
          ~limit:limit_per_keeper)
      durable_event_queue_summaries
  in
  let summaries = List.map (fun summary -> summary.json) summaries_with_status in
  let pending_attention_count =
    List.fold_left (fun count summary -> count + summary.pending_attention_count)
      0 summaries_with_status
  in
  let total_int name =
    List.fold_left (fun acc summary -> acc + int_field name summary) 0 summaries
  in
  let durable_event_queue_count =
    List.fold_left
      (fun acc summary -> acc + summary.durable_event_queue_count)
      0
      durable_event_queue_summaries
  in
  let durable_event_queue_pending_count =
    List.fold_left
      (fun acc summary -> acc + summary.durable_event_queue_pending_count)
      0
      durable_event_queue_summaries
  in
  let durable_event_queue_by_keeper =
    durable_event_queue_summaries
    |> List.filter (fun summary -> summary.durable_event_queue_count > 0)
    |> List.map
         (durable_event_queue_health_json ~now)
  in
  let durable_event_queue_read_error_count =
    List.fold_left
      (fun acc summary -> acc + List.length summary.read_errors)
      0
      durable_event_queue_summaries
  in
  let durable_event_queue_read_errors_by_keeper =
    durable_event_queue_summaries
    |> List.filter (fun summary -> summary.read_errors <> [])
    |> List.map
         (durable_event_queue_health_json ~now)
  in
  let durable_event_queue_payload_counts =
    List.fold_left
      (fun counts summary ->
        List.fold_left
          (fun counts (payload_kind, count) ->
            add_string_count payload_kind count counts)
          counts
          summary.payload_kind_counts)
      String_count_map.empty
      durable_event_queue_summaries
    |> string_count_map_json ~field:"payload_kind"
  in
  let pending_by_keeper =
    List.filter_map
      (fun summary ->
        let pending_count = int_field "pending_stimulus_count" summary in
        if pending_count = 0
        then None
        else
          Some
            (`Assoc
               [ "keeper_name"
               , (match string_field "keeper_name" summary with
                  | Some value -> `String value
                  | None -> `String "unknown")
               ; "pending_stimulus_count", `Int pending_count
               ; ( "pending_stimulus_ids"
                 , match Json_util.assoc_member_opt "pending_stimulus_ids" summary with
                   | Some value -> value
                   | None -> `List [] )
               ]))
      summaries
  in
  let quarantined_rows_by_keeper =
    List.filter_map
      (fun summary ->
        let quarantined_count = int_field "quarantined_row_count" summary in
        if quarantined_count = 0
        then None
        else
          Some
            (`Assoc
               [ "keeper_name"
               , (match string_field "keeper_name" summary with
                  | Some value -> `String value
                  | None -> `String "unknown")
               ; "quarantined_row_count", `Int quarantined_count
               ; ( "quarantine_reason_counts"
                 , `List (list_field "quarantine_reason_counts" summary) )
               ]))
      summaries
  in
  let quarantine_reason_counts =
    List.fold_left
      (fun counts summary ->
        List.fold_left
          (fun counts item ->
            match string_field "reason" item with
            | Some reason ->
              let count = int_field "count" item in
              add_string_count reason count counts
            | None -> counts)
          counts
          (list_field "quarantine_reason_counts" summary))
      String_count_map.empty
      summaries
    |> string_count_map_json ~field:"reason"
  in
  let read_error_count =
    List.fold_left
      (fun acc summary -> acc + summary_read_error_count summary)
      0
      summaries
  in
  let pending_count = total_int "pending_stimulus_count" in
  let quarantined_row_count = total_int "quarantined_row_count" in
  let row_count = total_int "row_count" in
  let durable_event_queue_discovery_error_count =
    match durable_event_queue_discovery.read_error with
    | Some _ -> 1
    | None -> 0
  in
  let status_reasons =
    []
    |> (fun reasons -> if read_error_count > 0 then "read_error" :: reasons else reasons)
    |> (fun reasons ->
      if durable_event_queue_discovery_error_count > 0
      then "durable_event_queue_discovery_error" :: reasons
      else reasons)
    |> (fun reasons ->
      if durable_event_queue_read_error_count > 0
      then "durable_event_queue_read_error" :: reasons
      else reasons)
    |> (fun reasons ->
      if pending_attention_count > 0
      then "reaction_ledger_pending_stimulus" :: reasons
      else reasons)
    |> (fun reasons ->
      if quarantined_row_count > 0
      then "reaction_ledger_quarantined_row" :: reasons
      else reasons)
    |> List.rev
  in
  let status =
    if
      read_error_count > 0
      || durable_event_queue_discovery_error_count > 0
      || durable_event_queue_read_error_count > 0
    then Summary_unknown
    else if
      List.exists
        (fun summary -> summary.status = Summary_degraded)
        summaries_with_status
    then Summary_degraded
    else if row_count = 0 && durable_event_queue_count = 0 then Summary_empty
    else Summary_ok
  in
  `Assoc
    [ "schema", `String fleet_summary_schema
    ; "status", `String (keeper_summary_status_to_string status)
    ; "status_reasons", `List (List.map (fun value -> `String value) status_reasons)
    ; ( "operator_action_required"
      , `Bool
          (status_reasons <> []) )
    ; "keeper_count", `Int (List.length keeper_names)
    ; "keeper_names", `List (List.map (fun value -> `String value) keeper_names)
    ; "scanned_row_count", `Int (total_int "scanned_row_count")
    ; "row_count", `Int row_count
    ; "stimulus_count", `Int (total_int "stimulus_count")
    ; "reaction_count", `Int (total_int "reaction_count")
    ; "turn_started_count", `Int (total_int "turn_started_count")
    ; "turn_finished_count", `Int (total_int "turn_finished_count")
    ; "event_queue_ack_count", `Int (total_int "event_queue_ack_count")
    ; ( "event_queue_cancelled_count"
      , `Int (total_int "event_queue_cancelled_count") )
    ; "quarantined_row_count", `Int quarantined_row_count
    ; "quarantine_reason_counts", quarantine_reason_counts
    ; "quarantined_rows_by_keeper", `List quarantined_rows_by_keeper
    ; "cursor_swept_stimulus_count", `Int (total_int "cursor_swept_stimulus_count")
    ; "pending_stimulus_count", `Int pending_count
    ; "attention_required_stimulus_count", `Int pending_attention_count
    ; "durable_event_queue_count", `Int durable_event_queue_count
    ; "durable_event_queue_pending_count", `Int durable_event_queue_pending_count
    ; ( "durable_event_queue_discovered_keeper_count"
      , `Int (List.length durable_event_queue_discovery.keeper_names) )
    ; ( "durable_event_queue_discovered_keeper_names"
      , `List
          (List.map
             (fun value -> `String value)
             durable_event_queue_discovery.keeper_names) )
    ; ( "durable_event_queue_discovery_error"
      , match durable_event_queue_discovery.read_error with
        | Some error -> `String error
        | None -> `Null )
    ; ( "durable_event_queue_discovery_error_count"
      , `Int durable_event_queue_discovery_error_count )
    ; "durable_event_queue_residence", Keeper_event_queue_persistence.(queue_residence_to_yojson
        (queue_residence_of_selections ~now
           ~complete:(durable_event_queue_discovery_error_count = 0
                      && durable_event_queue_read_error_count = 0)
           (List.concat_map (fun health -> health.selections) durable_event_queue_summaries)))
    ; "durable_event_queue_read_error_count", `Int durable_event_queue_read_error_count
    ; ( "durable_event_queue_read_errors_by_keeper"
      , `List durable_event_queue_read_errors_by_keeper )
    ; "durable_event_queue_by_keeper", `List durable_event_queue_by_keeper
    ; "durable_event_queue_payload_counts", durable_event_queue_payload_counts
    ; "pending_by_keeper", `List pending_by_keeper
    ; "read_error_count", `Int read_error_count
    ; "keepers", `List summaries
    ]
;;
