(** Verification_protocol -- out-of-band completion verification orchestration.

    Bridges task FSM transitions (AwaitingVerification state) with:
    - Board system (visibility posts for completion authorities)
    - SSE events (masc:verification:requested, :verdict, :rejected)
    - Verification storage (.masc/verifications/)

    @since Phase B+C *)

(* Contract source rules (must stay aligned with [task_contract] in
   types_core.ml):
   - [criteria]: the operator-facing "must be true" statements →
     [task.contract.completion_contract] as exact criterion strings.
   - [required_artifacts]: the Task contract's required and verify-gate refs.
   - [submitted_evidence]: only the current producer claim, derived by the
     Task FSM caller from its immutable submission snapshot and notes. *)
type submit_request_spec =
  { criteria : Verification.criterion list
  ; output : Yojson.Safe.t
  ; board_type : string
  ; board_title : string
  ; board_content : string
  ; evidence_fields : (string * Yojson.Safe.t) list
      (* Request persistence replaces [submitted_evidence] with its typed
         submit-time snapshot SSOT. *)
  ; submitted_evidence : string list
  }

let submit_request_spec ~(config : Workspace.config) ~(task : Masc_domain.task)
    ~assignee ~verification_id ~(claim : Masc_domain.verification_claim) =
  let board_type = "verification_request" in
  (* The title carries the request id: one task is re-submitted many times
     and a reader must tell the posts apart by their title alone. *)
  let (Masc_domain.Completion_evidence { evidence_refs }) = claim in
  let board_title = Printf.sprintf "Verify: %s [%s]" task.title verification_id in
  let board_content =
    Printf.sprintf "Verification requested for task %s (%s) by %s"
      task.id task.title assignee
  in
  let criteria =
    match task.contract with
    | Some c -> c.completion_contract
    | None -> []
  in
  (* Derive the required/submitted role split from the task SSOT. The strings
     remain transient here; [create_submit_request] persists the typed
     snapshot. *)
  let verification_evidence =
    Masc_task_handlers.Tool_task_completion_review.concrete_verification_evidence
      ~submitted_evidence_refs:evidence_refs
      task
  in
  let evidence_fields =
    Masc_task_handlers.Tool_task_completion_review.verification_evidence_fields
      verification_evidence
  in
  let output =
    `Assoc
      (* [request_kind], [request_summary] and [next_action] were written here
         as the literals "normal", "" and "". Nothing computed them and nothing
         could set them to anything else, so every request carried the same
         three values and three rows of the verification detail pane said the
         same thing on every request ever drawn. The reader even knew a second
         kind, "conflict_triage", that had no producer anywhere in the repo.

         [task_title] is what those rows were standing in front of: filled on
         every request, and now what the queue reads. *)
      ([ ("evidence_refs", `List (List.map (fun s -> `String s) evidence_refs));
         ("task_title", `String task.title);
       ]
       @ evidence_fields)
  in
  { criteria
  ; output
  ; board_type
  ; board_title
  ; board_content
  ; evidence_fields
  ; submitted_evidence = verification_evidence.submitted_evidence
  }

let warn_contract_gap (task : Masc_domain.task) ~verification_id ~submitted_reference_count =
  let report ~contract_present detail =
    Log.Task.emit Log.Warn
      ~details:(`Assoc
        [ "event", `String "verification_contract_gap"
        ; "task_id", `String task.id
        ; "verification_id", `String verification_id
        ; "contract_present", `Bool contract_present
        ; "completion_criteria_count", `Int 0
        ; "submitted_reference_count", `Int submitted_reference_count
        ])
      (Printf.sprintf
         "[verification-submit] task=%s %s; submitted references=%d (persistence pending)"
         task.id detail submitted_reference_count)
  in
  match task.contract with
  | None -> report ~contract_present:false "has no completion contract"
  | Some c
    when c.completion_contract = []
         && c.required_evidence = []
         && c.verify_gate_evidence = [] ->
    report ~contract_present:true "has no completion criteria or required evidence"
  | Some _ -> ()

module Evidence = Keeper_sandbox_profile_laws.Evidence

(* The boot reader may rebuild an outdated snapshot from its declaration.
   Submitting evidence cannot infer that the producer was a host agent.
   An absent snapshot still requires checking the declaration, once. *)
let artifact_origin (config : Workspace.config) assignee =
  match Keeper_meta_store.read_effective_meta_presence config assignee with
  | Error detail | Ok (Keeper_meta_store.Meta_not_current detail) ->
    Evidence.Unresolved detail
  | Ok (Meta_present meta) -> Evidence.Current meta
  | Ok Meta_absent ->
    let name = Playground_paths.sanitize_keeper_name assignee in
    let path = Config_dir_resolver.keeper_toml_path_for_base_path
        ~base_path:config.base_path name in
    match Safe_ops.read_file_opt_result path with
    | Error error -> Evidence.Unresolved (Safe_ops.read_file_error_to_string error)
    | Ok None -> Evidence.Ordinary
    | Ok (Some bytes) ->
      if not (String.equal name assignee) then
        Evidence.Unresolved "producer name differs from the Keeper declaration"
      else
        match Keeper_types_profile.materialization_defaults_of_content ~path bytes with
        | Error error ->
          Evidence.Unresolved (Keeper_types_profile.keeper_toml_load_error_to_string error)
        | Ok { sandbox_profile = None; _ } -> Evidence.Unresolved "missing sandbox profile"
        | Ok { sandbox_profile = Some profile; _ } -> Evidence.Declared profile

let artifact_reader (config : Workspace.config) assignee =
  let endpoint profile =
    match Keeper_types_profile_sandbox.tree_location_of_profile profile with
    | Shared_mount -> false
    | Endpoint_owned -> true in
  let host tree =
    Ok (Workspace_verification_store.producer_host_reader
          ~base_path:config.base_path ~producer:assignee tree) in
  match Evidence.select endpoint
          (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.sandbox_profile)
          (fun meta -> String.equal assignee meta.name)
          (artifact_origin config assignee) with
  | Evidence.Agent_tree -> host Agent_bundle
  | Shared_tree -> host Docker_mount
  | Endpoint_tree meta ->
    (match Keeper_tool_task_runtime.evidence_artifact_reader ~config ~meta () with
     | Some read -> Ok read
     | None -> Error "endpoint reader unavailable")
  | Refused Missing_snapshot -> Error "endpoint producer has no current snapshot"
  | Refused Wrong_producer -> Error "snapshot names a different producer"
  | Refused (Unknown_profile detail) -> Error detail

let create_submit_request ~(config : Workspace.config)
    ~(task : Masc_domain.task) ~assignee ~verification_id
    ~(claim : Masc_domain.verification_claim) =
  let base_path = config.Workspace.base_path in
  let spec = submit_request_spec ~config ~task ~assignee ~verification_id ~claim in
  warn_contract_gap task ~verification_id
    ~submitted_reference_count:(List.length spec.submitted_evidence);
  let open Result.Syntax in
  let collaboration_refs, other_refs = List.partition (fun reference ->
    Option.is_some (Workspace_verification_store.collaboration_reference reference)) spec.submitted_evidence in
  let* artifact_read =
    let artifacts = List.filter (fun reference ->
        match Workspace_verification_store.classify_evidence_reference reference with
        | Artifact_reference _ -> true
        | Note_reference _ | Collaboration_reference _ | Unresolvable_reference -> false)
        other_refs in
    match artifacts with
    | [] -> Ok None
    | _ :: _ ->
      match artifact_reader config assignee with
      | Ok read -> Ok (Some read)
      | Error reason ->
        let detail = Printf.sprintf
            "cannot snapshot %s: cannot resolve the artifact tree for producer %s: %s"
            (String.concat ", " artifacts) assignee reason in
        Log.Task.error ~keeper_name:task.id
          "[verification-submit] task=%s vrf=%s refused: %s" task.id verification_id detail;
        Error detail
  in
  let* collaboration = Verification_collaboration_evidence.capture ~config
    ~authority:(Verification_collaboration_evidence.Task_producer assignee)
    ~references:collaboration_refs |> Result.map_error Verification_collaboration_evidence.error_to_string in
  let evidence_snapshot =
    Workspace_verification_store.snapshot_submitted_evidence_json
      ?artifact_read ~request_id:verification_id ~collaboration ~base_path
      ~worker:assignee other_refs
  in
  let output =
    match spec.output with
    | `Assoc fields ->
      let producer_execution =
        match Runtime_response_identity_scope.current () with
        | Some identity when String.equal identity.actor assignee ->
          Runtime_response_identity.to_yojson identity
        | None | Some _ -> `Null in
      `Assoc
        (("producer_execution", producer_execution) :: List.map
           (fun (key, value) ->
             if String.equal key "submitted_evidence"
             then key, evidence_snapshot
             else key, value)
           (List.filter (fun (name, _) -> not (String.equal name "producer_execution")) fields))
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _)
      as impossible ->
      impossible
  in
  match
    Verification.create_request ~base_path ~task_id:task.id ~request_id:verification_id
      ~output ~criteria:spec.criteria ~worker:assignee ()
  with
  | Ok _ -> Ok ()
  | Error e ->
    Log.Task.error
      ~keeper_name:task.id
      "verification create_request failed (task=%s vrf=%s): %s"
      task.id verification_id e;
    Error e

(* Compensation for atomic submit. Remove the verification record
   for [verification_id] when the task_status commit it was written for did not
   land, so the record store and [task_status] are never left disagreeing.
   Mirrors {!create_submit_request}'s base_path derivation. A missing record is
   success (idempotent), so compensation is safe to run unconditionally. *)
let delete_verification_request ~(config : Workspace.config) ~verification_id =
  let base_path = config.Workspace.base_path in
  match Verification.delete_request base_path verification_id with
  | Ok () -> Ok ()
  | Error e ->
    Log.Task.error
      ~keeper_name:verification_id
      "verification delete_request failed (vrf=%s): %s"
      verification_id e;
    Error e

let notify_submit_for_verification ~(config : Workspace.config)
    ~(task : Masc_domain.task) ~assignee ~verification_id
    ~(claim : Masc_domain.verification_claim) =
  let spec = submit_request_spec ~config ~task ~assignee ~verification_id ~claim in
  let (Masc_domain.Completion_evidence { evidence_refs }) = claim in
  let meta_json = `Assoc ([
    ("type", `String spec.board_type);
    ("task_id", `String task.id);
    ("verification_id", `String verification_id);
    ("worker", `String assignee);
    ("evidence_refs", `List (List.map (fun s -> `String s) evidence_refs));
    ("criteria", `List (List.map Verification.criterion_to_yojson spec.criteria));
  ] @ spec.evidence_fields) in
  let () =
    match Board_dispatch.create_post
      ~author:"system"
      ~content:spec.board_content
      ~title:spec.board_title
      ~post_kind:Board.System_post
      ~meta_json
        (* Unlisted: the completion authority reads the verification store,
           not the Board, and the operator reads the post by id. No keeper
           needs to discover a request receipt, so none judges it. *)
      ~visibility:Board.Unlisted
      ~hearth:"verification"
      ()
    with
    | Ok _ -> ()
    | Error e ->
      Log.Task.error
        ~keeper_name:task.id
        "board post failed (task=%s vrf=%s): %s"
        task.id verification_id (Board.Post_publication_failure.to_string e)
  in
  Subscriptions.push_event_to_sessions (`Assoc ([
    ("type", `String "masc/verification/requested");
    ("task_id", `String task.id);
    ("verification_id", `String verification_id);
    ("worker", `String assignee);
    ("evidence_refs", `List (List.map (fun s -> `String s) evidence_refs));
    ("timestamp", `Float (Time_compat.now ()));
  ] @ spec.evidence_fields));
  ()

let completion_authority_fields (authority : Masc_domain.completion_authority) =
  [ ( "authority_kind"
    , `String (Masc_domain.completion_authority_kind authority) )
  ; ( "authority_actor"
    , `String (Masc_domain.completion_authority_actor authority) )
  ]

let verification_verdict_fields
      ~event_type
      ~(authority : Masc_domain.completion_authority)
      ~task_id
      ~verification_id
      ~(verdict : Masc_domain.completion_verdict)
  =
  let verdict_name =
    Masc_domain.Completion_verdict_tag.to_string (Masc_domain.completion_verdict_tag verdict)
  in
  [ ("type", `String event_type)
  ; ("task_id", `String task_id)
  ; ("verification_id", `String verification_id)
  ]
  @ completion_authority_fields authority
  @ [ "verdict", `String verdict_name ]

let verification_verdict_metadata
      ~(authority : Masc_domain.completion_authority)
      ~task_id
      ~verification_id
      ~(verdict : Masc_domain.completion_verdict)
  =
  `Assoc
    (verification_verdict_fields
       ~event_type:"verification_verdict"
       ~authority
       ~task_id
       ~verification_id
       ~verdict)

let verdict_event_json
      ~(authority : Masc_domain.completion_authority)
      ~task_id
      ~verification_id
      ~(verdict : Masc_domain.completion_verdict)
      ~notes
      ~timestamp
  =
  let event_type =
    match verdict with
    | Masc_domain.Verdict_approved -> "masc/verification/verdict"
    | Masc_domain.Verdict_rejected _ -> "masc/verification/rejected"
  in
  let detail_fields =
    match verdict with
    | Masc_domain.Verdict_approved -> [ "notes", `String notes ]
    | Masc_domain.Verdict_rejected { reason } -> [ "reason", `String reason ]
  in
  `Assoc
    (verification_verdict_fields
       ~event_type
       ~authority
       ~task_id
       ~verification_id
       ~verdict
     @ detail_fields
     @ [ "timestamp", `Float timestamp ])

let post_verdict_board
      ~(authority : Masc_domain.completion_authority)
      ~task_id
      ~verification_id
      ~(verdict : Masc_domain.completion_verdict)
      ~content
  =
  match
    Board_dispatch.create_post
      ~author:(Masc_domain.completion_authority_actor authority)
      ~content
      ~post_kind:Board.System_post
      ~meta_json:(verification_verdict_metadata ~authority ~task_id ~verification_id ~verdict)
        (* Completion_authority_wakeup delivers both verdicts from the
           committed outboxes. An approval is carried to the next eligible
           turn. No Keeper depends on discovering this Board receipt. *)
      ~visibility:Board.Unlisted
      ~hearth:"verification"
      ()
  with
  | Ok _ -> ()
  | Error e ->
    Log.Task.error
      ~keeper_name:task_id
      "board post failed (task=%s vrf=%s): %s"
      task_id verification_id (Board.Post_publication_failure.to_string e)

let notify_approve_verification
      ~task_id
      ~(authority : Masc_domain.completion_authority)
      ~verification_id
      ~notes
  =
  post_verdict_board
    ~authority
    ~task_id
    ~verification_id
    ~verdict:Masc_domain.Verdict_approved
    ~content:(Printf.sprintf "Approved task %s (vrf:%s)%s"
                task_id
                verification_id
                (if notes = "" then "" else " — " ^ notes));
  Subscriptions.push_event_to_sessions
    (verdict_event_json
       ~authority
       ~task_id
       ~verification_id
       ~verdict:Masc_domain.Verdict_approved
       ~notes
       ~timestamp:(Time_compat.now ()))

let notify_reject_verification
      ~task_id
      ~(authority : Masc_domain.completion_authority)
      ~verification_id
      ~reason
  =
  let verdict = Masc_domain.Verdict_rejected { reason } in
  post_verdict_board
    ~authority
    ~task_id
    ~verification_id
    ~verdict
    ~content:(Printf.sprintf "Rejected task %s (vrf:%s): %s"
                task_id verification_id reason);
  Subscriptions.push_event_to_sessions
    (verdict_event_json
       ~authority
       ~task_id
       ~verification_id
       ~verdict
       ~notes:""
       ~timestamp:(Time_compat.now ()))

(* The destructive 24h verification deadline rescue is removed. With the
   verification sub-state folded into [task_status], the illegal Todo+Pending
   drift is unrepresentable. An
   AwaitingVerification obligation remains in the live backlog until an
   authenticated operator or typed system-LLM judge commits a verdict. Long-waiting
   obligations are surfaced from the activity-event stream, not a poll-timer. *)

type retry_delay =
  | Full_interval of { seconds : float }
  | Shared_timer

type stall_disposition =
  | Retry_scheduled of { delay : retry_delay }
  | Original_observation_scheduled of { delay : retry_delay }
  | Original_repair_required
  | No_retry_armed

module For_testing = struct
  let verdict_event_json = verdict_event_json
end
