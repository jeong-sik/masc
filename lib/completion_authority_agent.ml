(** System LLM completion-authority lane.

    This is deliberately an application-owned LLM agent rather than a Keeper:
    it has no Keeper identity, no Keeper task action, and no Keeper lifecycle.
    The only durable mutation it can perform is the typed completion-verdict
    boundary after the verification request and evidence identities match. *)

open Result.Syntax

(* Fixed authority identity — every judgement carries the
   same actor string (the [verifier_exact] lane id) so verdicts aggregate by
   actor; run identity stays with the per-review [verification_id]. *)
let authority_actor = Masc_domain.completion_authority_actor Verifier_review_publication.authority

(* The installation and package the verifier review records of this lane are
   filed under. *)
let host_installation_id = Verifier_review_publication.host_installation_id
let host_package_id = Verifier_review_publication.host_package_id

(* How many operator-disagreement examples ride along in the judge's prompt.
   Few-shot selection puts false positives first, so the examples that cost
   the most (an approve a human overturned) are the ones that survive the
   cut. *)
let judge_few_shot_examples = 3

type review_key = Completion_review_line.Key.t =
  { task_id : string
  ; verification_id : string
  }

module Review_keys = Set.Make (Completion_review_line.Key)

type retry_batch =
  { keys : Review_keys.t
  ; sweep : bool
  }

type runtime =
  { config : Workspace_utils_backend_setup.config
  ; sw : Eio.Switch.t
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  ; wake : Eio.Condition.t
  ; sweep_pending : bool Atomic.t
      (** A whole-backlog read is due: at boot, and when the reviewers changed
          ([request_active_sweep]). Neither has a key to aim at. *)
  ; rejection_delivery_pending : bool Atomic.t
  ; rejection_retry_pending : bool Atomic.t
  ; targets : review_key list Atomic.t
      (** Verifications a submission or a retryable deferral asked for by name.
          The submission hook already receives [task], [assignee] and
          [verification_id]; carrying them here is what keeps one submission
          from re-reviewing every other awaiting Task. *)
  ; retry_pending : retry_batch option Atomic.t
      (** [Some] owns one interval timer and every retry admitted before its
          atomic drain. The timer flag cannot outlive or forget its work. *)
  ; retry_interval_sec : float
  ; line : Completion_review_line.t
  ; review_slots : Eio.Semaphore.t
  }

let active_runtime : runtime option Atomic.t = Atomic.make None
let verifier_lane_blocked_slots_cell : string list option Atomic.t = Atomic.make None

let verifier_lane_blocked_slots () = Atomic.get verifier_lane_blocked_slots_cell

let set_verifier_lane_blocked slot_ids =
  let normalized =
    match slot_ids with
    | None | Some [] -> None
    | Some ids -> Some (List.sort_uniq String.compare ids)
  in
  let previous = Atomic.exchange verifier_lane_blocked_slots_cell normalized in
  if previous <> normalized then Runtime_candidate_backpressure.notify_rest_recorded ()
;;

let clear_verifier_lane_blocked () = set_verifier_lane_blocked None
let set_verifier_lane_blocked_for_testing = set_verifier_lane_blocked
let shared_review_slots = Eio.Semaphore.make 4
let with_review_slot run =
  Eio.Semaphore.acquire shared_review_slots;
  Fun.protect ~finally:(fun () -> Eio.Semaphore.release shared_review_slots) run

let review_key_equal left right =
  String.equal left.task_id right.task_id
  && String.equal left.verification_id right.verification_id
;;

(** What one wake of the daemon is allowed to look at. A submission and a
    retryable deferral both name the verification they mean, so they get
    [Targets]. Boot, a runtime configuration commit and an account login have
    nothing to name, so they get [Whole_backlog]. Keeping the two apart is what
    stops one submission from re-reviewing every other awaiting Task: a wake
    asks a refused review again, so each one costs a review. *)
type scan_scope =
  | Whole_backlog
  | Targets of review_key list

(* Pure: the entries one scope admits, each verification once. [Whole_backlog]
   admits all of them; [Targets] admits only the named keys, however often each
   was requested before the daemon woke. A verification its Task still awaits
   can also hold a judgment without a confirmed commit. Admitted twice, its
   second entry would be a wake kept on the run its first entry started. *)
let entries_in_scope ~scope entries =
  let named key =
    match scope with
    | Whole_backlog -> true
    | Targets keys -> List.exists (review_key_equal key) keys
  in
  let _, admitted =
    List.fold_left
      (fun (seen, admitted) ((key, _) as entry) ->
         if named key && not (Review_keys.mem key seen)
         then Review_keys.add key seen, entry :: admitted
         else seen, admitted)
      (Review_keys.empty, [])
      entries
  in
  List.rev admitted
;;

let take_targets (runtime : runtime) =
  let rec loop () =
    let current = Atomic.get runtime.targets in
    if current = []
    then []
    else if Atomic.compare_and_set runtime.targets current []
    then current
    else loop ()
  in
  loop ()
;;

let evidence_refs_of_output = function
  | `Assoc fields ->
    (match List.assoc_opt "evidence_refs" fields with
     | Some (`List values) ->
       let rec collect index acc = function
         | [] -> Ok (List.rev acc)
         | (`String value) :: rest -> collect (index + 1) (value :: acc) rest
         | value :: _ ->
           Error
             (Printf.sprintf
                "verification request output evidence_refs[%d] must be a string, got %s"
                index
                (Json_util.excerpt value))
       in
       collect 0 [] values
     | Some value ->
       Error
         (Printf.sprintf
            "verification request output evidence_refs must be a JSON array, got %s"
            (Json_util.excerpt value))
     | None -> Error "verification request output has no evidence_refs")
  | other ->
    Error
      (Printf.sprintf
         "verification request output must be a JSON object, got %s"
         (Json_util.excerpt other))
;;

let completion_verdict_of_review = function
  | Task.Anti_rationalization.Approve _ -> Masc_domain.Verdict_approved
  | Task.Anti_rationalization.Reject { reason; flaws } ->
    Masc_domain.Verdict_rejected { reason; flaws }
;;

(* Why the judge did not receive an image. The original of a review keeps the
   images it was captured with, not why another one is missing. So the store's
   reason is known only to the processing that captured the original, and what
   the store answers later says nothing about that capture. *)
type unread_reason =
  | Read_failed of Workspace_verification_store.read_binary_error
  | Captured_earlier

(* The notes projection of one unread image: the reference the producer
   submitted and the reason, one JSON shape per constructor. The
   ceiling case keeps the numbers it was decided on; the unreadable case
   keeps the OS message, which names the filed body under the masc dir, not
   anything in the producer's tree. *)
let unread_image_to_yojson ((reference, reason) : string * unread_reason) : Yojson.Safe.t =
  let reason_json =
    match reason with
    | Captured_earlier -> `Assoc [ "kind", `String "captured_earlier" ]
    | Read_failed Workspace_verification_store.Not_binary ->
      `Assoc [ "kind", `String "not_binary" ]
    | Read_failed Workspace_verification_store.Body_not_filed ->
      `Assoc [ "kind", `String "body_not_filed" ]
    | Read_failed (Workspace_verification_store.Body_unreadable detail) ->
      `Assoc [ "kind", `String "body_unreadable"; "detail", `String detail ]
    | Read_failed (Workspace_verification_store.Body_identity_mismatch
        { expected_bytes; actual_bytes; expected_sha256; actual_sha256 }) ->
      `Assoc
        [ "kind", `String "body_identity_mismatch"
        ; "expected_bytes", `Int expected_bytes
        ; "actual_bytes", `Int actual_bytes
        ; "expected_sha256", `String (Agent_core_sha256.to_hex expected_sha256)
        ; "actual_sha256", `String (Agent_core_sha256.to_hex actual_sha256)
        ]
    | Read_failed (Workspace_verification_store.Over_delivery_ceiling { bytes; ceiling }) ->
      `Assoc
        [ "kind", `String "over_delivery_ceiling"
        ; "bytes", `Int bytes
        ; "ceiling", `Int ceiling
        ]
  in
  `Assoc [ "reference", `String reference; "reason", reason_json ]
;;

let review_notes
    ~(request : Verification.verification_request)
    ~evidence_access
    ~unread_images
    ~result
    ~authority =
  let verdict =
    match result.Task.Anti_rationalization.verdict with
    (* Stays the bare "approve" token: [Dashboard_harness_health] and the
       label decoders read this notes field as that exact one-piece string. The
       stated reason travels to the run registry instead, where the outcome has
       a field for it. *)
    | Some (Task.Anti_rationalization.Approve _) -> `String "approve"
    | Some (Task.Anti_rationalization.Reject { reason; flaws = _ }) ->
      `Assoc [ "kind", `String "reject"; "reason", `String reason ]
    | None -> `Null
  in
  let review =
    `Assoc
      [ "evaluator_runtime", `String result.evaluator_runtime
      ; "generator_runtime",
        (match result.generator_runtime with
         | Some runtime -> `String runtime
         | None -> `Null)
      ; "gate", `String (Task.Anti_rationalization.gate_to_string result.gate)
      ; "evaluator_execution", (match result.evaluator_execution with
          | None -> `Null | Some identity -> Runtime_response_identity.to_yojson identity)
      ; "verdict", verdict
      ; "authority_kind", `String (Masc_domain.completion_authority_kind authority)
      ; "authority_actor", `String (Masc_domain.completion_authority_actor authority)
      ; "unread_images", `List (List.map unread_image_to_yojson unread_images)
      ]
  in
  Yojson.Safe.pretty_to_string
    (`Assoc
       [ ( "verification_request"
         , `Assoc
             [ "id", `String request.id
             ; "task_id", `String request.task_id
             ; "worker", `String request.worker
             ; "created_at", `Float request.created_at
             ] )
       ; ( "submitted_evidence_metadata"
         , Workspace_verification_store.submitted_evidence_access_metadata_to_yojson
             evidence_access )
       ; "review", review
       ])
;;

let required_string_list_field ~context name fields =
  match List.assoc_opt name fields with
  | Some (`List values) ->
    let rec collect index acc = function
      | [] -> Ok (List.rev acc)
      | (`String value) :: rest -> collect (index + 1) (value :: acc) rest
      | value :: _ ->
        Error
          (Printf.sprintf
             "%s %s[%d] must be a string, got %s"
             context
             name
             index
             (Json_util.excerpt value))
    in
    collect 0 [] values
  | Some value ->
    Error
      (Printf.sprintf
         "%s %s must be a JSON array, got %s"
         context
         name
         (Json_util.excerpt value))
  | None ->
    Error (Printf.sprintf "%s has no %s" context name)
;;

(* The question to put, and the material it needs: a completion weighed
   against its contract and artifacts. The request supplies both. *)
let verdict_question_of_request (request : Verification.verification_request) =
  match request.output with
  | `Assoc fields ->
    let* required_evidence =
      required_string_list_field
        ~context:"verification request output"
        "required_artifacts"
        fields
    in
    Ok
      { Task.Anti_rationalization.completion_contract =
          (match request.criteria with
           | [] -> None
           | descriptions -> Some descriptions)
      ; required_evidence
        (* The rest is filled at the review site, where the snapshot, the
           calibration ledger and the Task are read. This function maps a
           request to a question and reads no store. *)
      ; evidence_posture = Task.Anti_rationalization.Note_only
      ; few_shot_block = ""
      ; confirmation = None
      }
  | other ->
    Error
      (Printf.sprintf
         "verification request output must be a JSON object, got %s"
         (Json_util.excerpt other))
;;

(* The evidence posture, computed from the fixed snapshot this request was
   submitted with. The arithmetic is the judge prompt's rules 3 and 4 made
   typed: an item the judge cannot open whole counts as nothing. A text the
   submission stored in the blob store is openable whole, by its content
   address. An unavailable snapshot is the same posture as an empty one — the
   judge already sees the typed reason beside the question. *)
let evidence_posture_of_snapshot
      (snapshot : Workspace_verification_store.submitted_evidence_access) =
  let usable =
    match snapshot with
    | Workspace_verification_store.Evidence_unavailable _ -> 0
    | Workspace_verification_store.Evidence_available { request = _; items } ->
      items
      |> List.filter (function
           | Workspace_verification_store.Evidence_artifact _ -> true
           | Workspace_verification_store.Evidence_artifact_body _ ->
             (* Counted on its recorded reference, as a binary item is on its
                filed body. Whether the bytes are still there is the reader's
                answer, not the record's. *)
             true
           | Workspace_verification_store.Evidence_collaboration _
           | Workspace_verification_store.Evidence_artifact_binary _ ->
             (* A binary item is judgeable on its own terms: the hash, the
                size, and the filed body are the facts the verdict can rest
                on. *)
             true
           | Workspace_verification_store.Evidence_check _ ->
             (* The judge has the run's whole record, and whether it speaks
                about these files. *)
             true
           | Workspace_verification_store.Evidence_invalid_reference
           | Workspace_verification_store.Evidence_note _
           | Workspace_verification_store.Evidence_artifact_unreadable _ -> false)
      |> List.length
  in
  if usable = 0 then Task.Anti_rationalization.Note_only
  else Task.Anti_rationalization.Usable_artifacts usable
;;

(* What the judge receives of the binary image
   artifacts. [images] are the ones attached as image blocks. [unread] are
   the image-format artifacts whose filed body did not come back, each with
   the store's typed reason: the judge rests on the reference-and-hash line
   for those, and the committed verdict names them so an operator reading
   the notes knows which pictures the judge never saw. A non-image binary
   (a diff, an archive) is in neither list — it was never an attachment
   candidate and its reference and hash stay in the prompt text. Before
   this record existed the read failure was dropped on the floor and the
   verdict read as if every image had been looked at (F401). *)
type evidence_images =
  { images : Task.Anti_rationalization.evidence_image list
  ; unread : (string * Workspace_verification_store.read_binary_error) list
  }

let evidence_images_of_snapshot ~base_path
      (snapshot : Workspace_verification_store.submitted_evidence_access) :
      evidence_images =
  let module Store = Workspace_verification_store in
  match snapshot with
  | Store.Evidence_unavailable _ -> { images = []; unread = [] }
  | Store.Evidence_available { request = _; items } ->
    let images, unread =
      List.fold_left
        (fun (images, unread) (item : Store.submitted_evidence_item) ->
           match item with
           | Store.Evidence_artifact_binary
               { reference; bytes; sha256; format; body = _ } ->
             (match Store.image_media_type_of_binary_format format with
              | None -> images, unread
              | Some media_type -> (
                match Store.read_binary_body_base64 ~base_path item with
                | Error reason -> images, (reference, reason) :: unread
                | Ok body_base64 ->
                  ( Task.Anti_rationalization.
                      { image_reference = reference
                      ; image_sha256 = Agent_core_sha256.to_hex sha256
                      ; image_bytes = bytes
                      ; image_media_type = media_type
                      ; image_body_base64 = body_base64
                      }
                    :: images
                  , unread )))
           | Store.Evidence_collaboration _ -> images, unread
           | Store.Evidence_check _ -> images, unread
           | Store.Evidence_note _ -> images, unread
           | Store.Evidence_artifact _ -> images, unread
           | Store.Evidence_artifact_body _ -> images, unread
           | Store.Evidence_invalid_reference -> images, unread
           | Store.Evidence_artifact_unreadable _ -> images, unread)
        ([], [])
        items
    in
    { images = List.rev images; unread = List.rev unread }
;;

(* The image artifacts of the snapshot that an original captured by an earlier
   processing does not hold. The reviewer answers from the original, so a body
   that went away since is not listed, and one that came back still is. *)
let unread_images_of_earlier_original ~original
      (snapshot : Workspace_verification_store.submitted_evidence_access) =
  let module Store = Workspace_verification_store in
  let held =
    (Verifier_review_original.review_request original).Task.Anti_rationalization.evidence_images
  in
  match snapshot with
  | Store.Evidence_unavailable _ -> []
  | Store.Evidence_available { request = _; items } ->
    List.filter_map
      (fun (item : Store.submitted_evidence_item) ->
         match item with
         | Store.Evidence_artifact_binary { reference; bytes = _; sha256; format; body = _ } ->
           let is_held (image : Task.Anti_rationalization.evidence_image) =
             String.equal image.image_reference reference
             && String.equal image.image_sha256 (Agent_core_sha256.to_hex sha256)
           in
           (match Store.image_media_type_of_binary_format format with
            | None -> None
            | Some _ when List.exists is_held held -> None
            | Some _ -> Some (reference, Captured_earlier))
         | Store.Evidence_collaboration _ -> None
         | Store.Evidence_check _ -> None
         | Store.Evidence_note _ -> None
         | Store.Evidence_artifact _ -> None
         | Store.Evidence_artifact_body _ -> None
         | Store.Evidence_invalid_reference -> None
         | Store.Evidence_artifact_unreadable _ -> None)
      items
;;

(* The request owns the durable snapshot; the judge receives its transport
   projection below. Remove every copy of that output member from this local
   request projection so the stored bodies cannot bypass transport omissions.
   [Verification_protocol] (via
   [Tool_task_completion_review.verification_evidence_fields]) constructs
   [request.output] in one place with ["submitted_evidence"] only at the top
   level; if that envelope ever nests the key deeper, this filter must descend
   to match (#43588). *)
let completion_notes_of_evidence
      ~(request : Verification.verification_request)
      ~evidence_access
  =
  let output =
    match request.output with
    | `Assoc fields ->
      `Assoc
        (List.filter
           (fun (name, _) -> not (String.equal name "submitted_evidence" || String.equal name "producer_execution"))
           fields)
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _)
      as output -> output
  in
  let request_for_judge = { request with output } in
  Yojson.Safe.to_string
    (`Assoc
       [ "verification_request", Verification.request_to_yojson request_for_judge
       ; ( "submitted_evidence_access"
         , Workspace_verification_store
            .submitted_evidence_access_transport_to_yojson
             evidence_access )
       ])
;;

type prepared_review =
  { request : Verification.verification_request
  ; producer_execution : Runtime_response_identity.t option
  ; evidence_access : Workspace_verification_store.submitted_evidence_access
  ; review_request : Task.Anti_rationalization.review_request
  ; unread_images : (string * Workspace_verification_store.read_binary_error) list
        (* Image artifacts whose body did not come back in this processing,
           with the store's reason. The verdict notes carry them only when
           this processing also captured the original from [review_request]. *)
  ; question : Task.Anti_rationalization.verdict_question
  }

(* Artifact references the store looked for and did not find. The snapshot layer
   already resolves every reference against the producer's root and answers
   [Evidence_artifact_unreadable] for the ones that lead nowhere, so this only
   collects that answer; it does not decide what counts as readable. Only
   [Evidence_missing] is collected: a file that exists but cannot be read is a
   different situation, and the reviewer is the right place to weigh it.

   A reference that names no file is not weak evidence for the authority to
   weigh, it is a submission with nothing behind it, and no reviewer can read
   what was never written. Left to the reviewer it becomes a judgement call that
   can land either way on the same evidence: task-808 was refused at 10:55 for
   an artifact the store reported missing, and approved at 10:59 with the file
   still absent. *)

let prepare_review
      ~(config : Workspace_utils_backend_setup.config)
      ~(task : Masc_domain.task)
      ~assignee
      ~verification_id
      ~(authority : Masc_domain.completion_authority)
  : (prepared_review, string) result
  =
  let* request = Verification.load_request config.base_path verification_id in
  if not (String.equal request.id verification_id)
  then
    Error
      (Printf.sprintf
         "verification request id mismatch (path=%s payload=%s)"
         verification_id
         request.id)
  else if not (String.equal request.task_id task.id)
  then
    Error
      (Printf.sprintf
         "verification request task mismatch (request=%s awaiting=%s)"
         request.task_id
         task.id)
  else if not (String.equal request.worker assignee)
  then
    Error
      (Printf.sprintf
         "verification request worker mismatch (request=%s awaiting=%s)"
         request.worker
         assignee)
  else
    let evidence_access =
      Workspace_verification_store.inspect_submitted_evidence_for_authority
        ~base_path:config.base_path
        ~request_id:verification_id
        ~task_id:task.id
        ~task_worker:assignee
        ~authority
    in
    match evidence_access with
    | Workspace_verification_store.Evidence_unavailable { request_id; reason } ->
      Error
        (Printf.sprintf
           "submitted evidence unavailable: %s"
           (Workspace_verification_store.evidence_access_failure_to_string
              ~request_id
              reason))
    | Workspace_verification_store.Evidence_available { request = header; items = _ } ->
      if not (String.equal header.id verification_id)
      then
        Error
          (Printf.sprintf
             "submitted evidence header id mismatch (expected=%s actual=%s)"
             verification_id
             header.id)
      else if not (String.equal header.task_id task.id)
      then
        Error
          (Printf.sprintf
             "submitted evidence header task mismatch (expected=%s actual=%s)"
             task.id
             header.task_id)
      else if not (String.equal header.worker assignee)
      then
        Error
          (Printf.sprintf
             "submitted evidence header worker mismatch (expected=%s actual=%s)"
             assignee
             header.worker)
      else
        let producer_execution = match Verification.producer_execution request with
          | Ok identity -> identity
          | Error detail ->
            Log.Task.warn "[verification-submit-provenance] request=%s unknown: %s" request.id detail;
            None in
        let* evidence_refs = evidence_refs_of_output request.output in
        let* question = verdict_question_of_request request in
        (* An artifact reference the store could not read is carried here,
           not refused here.

           The three header checks above are identity: this payload is not the
           one this review is for, and no reviewer can repair that. An
           unreadable artifact is a different kind of fact. The store resolves
           a reference against the producer's sandbox root only, so a path the
           submitter wrote relative to a checkout misses even when the file is
           right there — [Evidence_missing] answers the path that was asked
           for, not whether the work exists.

           Refusing here made that miss terminal. [prepare_review] runs before
           the lookup surface is built, so no evaluator ran, no verdict was
           committed, and [observe_rejection_wakeup] fires only on a committed
           [Verdict_rejected] — the producer was never told. The outcome
           recorded as [Infrastructure_unavailable], which schedules no retry.
           The Task then sat in [AwaitingVerification] until an operator
           noticed (task-568, task-785, task-845, 2026-08-29). Evidence
           shape does not reject work ahead of the judge; refusing here did,
           minus the notification.

           The judge is equipped for it: [submitted_evidence_access] carries
           each unreadable item as a typed [artifact_unreadable] with its
           reference and reason, and the judge holds Read/Grep on the same
           root plus a [root_layout] naming every checkout under it.
           [verification.lookup.producer_tree] tells it to prefix a
           checkout-relative path and to establish the tree's shape before
           calling a path absent. A REJECT from there reaches the producer. *)
        let completion_notes =
          completion_notes_of_evidence ~request ~evidence_access
        in
        let { images = evidence_images; unread = unread_images } =
          evidence_images_of_snapshot ~base_path:config.base_path evidence_access
        in
        Ok
          { request
          ; producer_execution
          ; evidence_access
          ; review_request =
              { task_title = task.title
              ; task_description = task.description
              ; completion_notes
              ; agent_name = assignee
              ; task_id = task.id
              ; evidence_refs
              ; evidence_images
              }
          ; unread_images
          ; question
          }
;;

(* The one authority identity every review commits under. *)
let system_authority = Verifier_review_publication.authority

(* What one review attempt asks of the scheduler. This is a request: whether
   a retry is armed, and how soon, is known only after the scheduler answers
   ([retry_admission]). *)
type retry_request =
  | Retry_requested
  | Observe_original_requested
  | No_retry_requested

(* What the scheduler did with one request. [Armed_timer]: this request
   forked the timer, which fires after the full interval. [Joined_running_timer]:
   the request added keys to a batch whose timer was already running.
   [Already_pending]: the pending batch already covered every key. *)
type retry_admission =
  | Armed_timer
  | Joined_running_timer
  | Already_pending

(* What happened to the retry after the attempt was recorded: the value the
   WARN line is chosen from. *)
type retry_scheduling =
  | Retry_not_requested
  | Retry_admitted of retry_admission

(** What the error behind a stop says about the same step taken again as it
    is. *)
type outlook =
  | Passes_with_time
      (** A lock another writer held, a machine that did not answer, or a store
          or a Task that could not be read or written. A record file that does
          not decode comes as the same store error, so it is looked at until
          somebody repairs it. *)
  | Not_known_to_pass
      (** The step is refused the same way again, or the error is text that
          does not say. *)

(** Why a review stopped without a verdict, or with one that did not reach its
    Task. One constructor per way the Task is left waiting on a producer, an
    operator, or the lane's own retry; the registry row and the WARN line are
    both read off this sum, so neither can say something the other does not.

    Only typed evidence requests a retry. [Not_reviewed] reads the evaluator's
    typed candidate failures, or, for a walk that stopped at a call whose
    outcome was unknown, the execution records that establish the attempt
    produced no verdict ([Verifier_review_worker]).
    [Infrastructure_unavailable] and [Commit_failed] read their [outlook]. *)
type stop_cause =
  | Infrastructure_unavailable of
      { stage : Verification_run_registry.infrastructure_stage
      ; detail : string
      ; outlook : outlook
      }
  | Commit_failed of
      { detail : string
      ; outlook : outlook
      }
  | Not_reviewed of
      { gate : string
      ; detail : string
      ; evaluator_runtime : string
      ; retryable_runtimes : string list
          (** Candidates whose typed failure passes with time: a transient
              error, or a provider rest whose end is known
              ([Task.Anti_rationalization.review_result]). For a walk that
              stopped at a call whose outcome was unknown, the runtimes whose
              executions ended without a verdict. A non-empty list requests the
              retry, and their recorded path rests date it. *)
      ; model_absent_runtimes : string list
          (** Candidates whose typed refusal was model-absence (a retired or
              unknown model): permanent for the unchanged request, excluded
              from [retryable_runtimes], and named here so the stall record
              carries per-candidate outcomes (2026-10-07 audit F-02). *)
      }
  | Execution_pending of { detail : string }
  | Execution_repair_required of { detail : string }
  | Raised of { detail : string }

type process_outcome =
  | Committed
  | Superseded_by of { authority : string }
  | Stalled of stop_cause

(* The one place that reads whether a stop comes back by itself. A non-verdict
   does when it names a runtime: a candidate whose typed failure passes with
   time, or one whose execution ended without a verdict when the walk stopped
   at an unknown outcome. A store, a Task or the producer's machine that could
   not be reached does when its error passes with time; a judgment retained by
   then is committed without asking a reviewer. Every other stop leaves the
   next move to the producer, the operator, or the whole-backlog sweep. *)
let retry_request_of_stop_cause : stop_cause -> retry_request = function
  | Execution_pending _ -> Observe_original_requested
  | Not_reviewed { retryable_runtimes = _ :: _; _ }
  | Infrastructure_unavailable { outlook = Passes_with_time; _ }
  | Commit_failed { outlook = Passes_with_time; _ } -> Retry_requested
  | Not_reviewed { retryable_runtimes = []; _ }
  | Infrastructure_unavailable { outlook = Not_known_to_pass; _ }
  | Commit_failed { outlook = Not_known_to_pass; _ }
  | Execution_repair_required _ | Raised _ -> No_retry_requested
;;

let registry_outcome_of_stop_cause : stop_cause -> Verification_run_registry.outcome
  = function
  | Infrastructure_unavailable { stage; detail; outlook = _ } ->
    Verification_run_registry.Infrastructure_unavailable { stage; detail }
  | Commit_failed { detail; outlook = _ } -> Verification_run_registry.Commit_failed { detail }
  | Not_reviewed { gate; detail; model_absent_runtimes; _ } ->
    (* Display-only suffix naming permanently refused candidates; never
       matched. The typed field on [stop_cause] is the machine-readable form. *)
    let detail =
      if model_absent_runtimes = []
      then detail
      else Printf.sprintf "%s | model_absent=%s" detail (String.concat "," model_absent_runtimes)
    in
    Verification_run_registry.Not_reviewed { gate; detail }
  | Execution_pending {detail} -> Verification_run_registry.Execution_pending {detail}
  | Execution_repair_required {detail} -> Verification_run_registry.Execution_repair_required {detail}
  | Raised { detail } -> Verification_run_registry.Raised { detail }
;;

(* No verdict means nobody judged this submission. Whether the lane retries
   on its own is read off the evaluator's typed candidate failures that this
   cause carries; the WARN line follows in [run_claimed], after the run row
   is recorded and the scheduler has answered, so it describes the timer that
   exists rather than the one this attempt asked for. *)
let not_reviewed_of_result (result : Task.Anti_rationalization.review_result) =
  let gate = Task.Anti_rationalization.gate_to_string result.gate in
  (* Both arms are real descriptions, not a default standing in for an
     unknown: the reviewer's own fallback text when it produced one, the gate
     name when it did not. Written as a match so neither arm hides inside an
     [Option.value ~default]. *)
  let detail =
    match result.fallback_reason with
    | Some reason -> reason
    | None -> gate
  in
  Not_reviewed
    { gate
    ; detail
    ; evaluator_runtime = result.evaluator_runtime
    ; retryable_runtimes = result.retryable_runtimes
    ; model_absent_runtimes = result.model_absent_runtimes
    }
;;

(* The constructor name plus the payload an operator filters on. The line
   hinges on the constructor, never on the word "deferred" alone. *)
let stop_cause_label = function
  | Infrastructure_unavailable { stage; _ } ->
    Printf.sprintf
      "Infrastructure_unavailable{stage=%s}"
      (Verification_run_registry.infrastructure_stage_label stage)
  | Commit_failed _ -> "Commit_failed"
  | Not_reviewed { gate; evaluator_runtime; _ } ->
    Printf.sprintf "Not_reviewed{gate=%s,slot=%s}" gate evaluator_runtime
  | Execution_pending _ -> "Execution_pending"
  | Execution_repair_required _ -> "Execution_repair_required"
  | Raised _ -> "Raised"
;;

let stop_cause_detail = function
  | Infrastructure_unavailable { detail; _ }
  | Commit_failed { detail; _ }
  | Not_reviewed { detail; _ }
  | Execution_pending {detail} | Execution_repair_required {detail}
  | Raised { detail } -> detail
;;

(* The disposition for one stall, from what the scheduler reported. A
   timer this stall armed fires after the lane's full interval; a timer it
   joined, or one already holding its key, fires when it fires. *)
let stall_disposition_of_scheduling ~retry_interval_sec
  : retry_scheduling -> Verification_protocol.stall_disposition
  = function
  | Retry_not_requested -> Verification_protocol.No_retry_armed
  | Retry_admitted Armed_timer ->
    Verification_protocol.Retry_scheduled
      { delay = Verification_protocol.Full_interval { seconds = retry_interval_sec } }
  | Retry_admitted (Joined_running_timer | Already_pending) ->
    Verification_protocol.Retry_scheduled { delay = Verification_protocol.Shared_timer }
;;

(* The delay as the log line spells it. *)
let retry_delay_field = function
  | Verification_protocol.Full_interval { seconds } -> Printf.sprintf "in_sec=%.1f" seconds
  | Verification_protocol.Shared_timer -> "in=shared_timer"
;;

(* The one WARN a review without a verdict writes. Its template is chosen by
   the [stall_disposition]: a retry the scheduler armed says so and how soon;
   anything else names the stop and who must act. *)
let stall_log_line ~task_id ~verification_id ~cause ~disposition =
  match disposition with
  | Verification_protocol.Retry_scheduled { delay } ->
    Printf.sprintf
      "system LLM completion authority will retry: %s task_id=%s verification_id=%s %s authority=%s reason=%s"
      (stop_cause_label cause)
      task_id
      verification_id
      (retry_delay_field delay)
      (Masc_domain.completion_authority_actor system_authority)
      (stop_cause_detail cause)
  | Verification_protocol.Original_observation_scheduled {delay} ->
    Printf.sprintf "system LLM completion authority will observe original task_id=%s verification_id=%s %s reason=%s"
      task_id verification_id (retry_delay_field delay) (stop_cause_detail cause)
  | Verification_protocol.Original_repair_required ->
    Printf.sprintf "system LLM completion authority requires original reconciliation task_id=%s verification_id=%s reason=%s"
      task_id verification_id (stop_cause_detail cause)
  | Verification_protocol.No_retry_armed ->
    Printf.sprintf
      "system LLM completion authority stopped: %s; producer or operator must act task_id=%s verification_id=%s authority=%s reason=%s"
      (stop_cause_label cause)
      task_id
      verification_id
      (Masc_domain.completion_authority_actor system_authority)
      (stop_cause_detail cause)
;;

let announce_stall ~task_id ~verification_id ~cause ~disposition =
  Log.Misc.warn "%s" (stall_log_line ~task_id ~verification_id ~cause ~disposition)
;;

(* Returns the control-flow outcome the scan loop acts on, paired with the
   observation outcome recorded for this review. [on_commit] is the exact
   semantic verdict produced by the evaluator. Infrastructure failures never
   call this function. A failed commit is its own outcome because the verdict
   was decided but never reached the Task. *)
type commit_apply_error =
  | Invalid_commit_intent of string
  | Workspace_commit_refused of Masc_domain.masc_error

let observe_original_change ~config ~original ~judgment ~authority change =
  let module P=Lane_addon_request_progress in
  let module AR=Task.Anti_rationalization in
  let task_id=(Verifier_review_original.review_request original).AR.task_id in
  let verification_id=Verifier_review_original.verification_id original in
  let decode change=Verifier_review_commit_intent.decode ~original ~judgment ~authority change in
  let* notes,started_at,_result,verdict=decode change in
  let* inspection=Workspace.read_task_inspection_r config ~task_id:task_id in
  match inspection with
  | Workspace.Inspected_task {task=current;location=_} ->
    let current_before=`Assoc ["task_id",`String current.id;
      "status",Masc_domain.task_status_to_yojson current.task_status] in
    if Yojson.Safe.equal current_before change.P.before then Ok current_before
    else
      let producer=(Verifier_review_original.review_request original).AR.agent_name in
      (* A rejection leaves the Task nonterminal and the producer then edits its
         handoff, so the handoff cannot prove the commit. The rejection relation
         the commit wrote to the backlog in the same step names this verification
         and does not depend on what the producer does afterwards. *)
      let* matched=match verdict,current.task_status with
        | AR.Approve _,Masc_domain.Done done_ -> Ok (done_.assignee=producer && done_.notes=Some notes)
        | AR.Reject { reason; flaws = _ },Masc_domain.InProgress work ->
          if not (work.assignee=producer && work.started_at=started_at) then Ok false
          else
            (* commit_verdict_r stores the sanitized text in both the ledger
               and the rejection relation. Compare that exact payload. *)
            let reason = Safe_ops.sanitize_text_utf8 reason in
            (match Workspace_task_rejection_outbox.standing config ~task_id ~verification_id
                     ~producer ~reason ~authority with
             | Ok Workspace_task_rejection_outbox.Current -> Ok true
             | Ok Obsolete -> Ok false
             | Error detail -> Error ("rejection relation unreadable: "^detail))
        | AR.Approve _,(Todo | Claimed _ | InProgress _ | AwaitingVerification _ | Cancelled _)
        | AR.Reject _,(Todo | Claimed _ | AwaitingVerification _ | Done _ | Cancelled _) -> Ok false in
      if matched then Ok change.after
      else Ok (`Assoc ["conflicting_task",Masc_domain.task_to_yojson current])
  | Task_unobserved -> Error "original commit Task is unobserved"
  | Task_deletion_recorded _ -> Error "original commit Task has deletion receipt"

let apply_original_change ~config ~original ~judgment ~authority ~evidence_reads change =
  let module AR=Task.Anti_rationalization in
  let* notes,_started_at,result,review_verdict =
    Verifier_review_commit_intent.decode ~original ~judgment ~authority change
    |> Result.map_error (fun detail -> Invalid_commit_intent detail) in
  (* A review verdict always carries its reads or the reason it has none;
     the commit's argument is optional for a human verdict only. *)
  Workspace.commit_verdict_r config ~authority
    ~verdict:(completion_verdict_of_review review_verdict)
    ~task_id:(Verifier_review_original.review_request original).AR.task_id
    ~verification_id:(Verifier_review_original.verification_id original)
    ~notes ~evaluator_runtime:result.AR.evaluator_runtime ~evidence_reads ()
  |> Result.map ignore
  |> Result.map_error (fun error -> Workspace_commit_refused error)

let owner_load_error_detail = function
  | Verifier_review_owner.Not_found -> "original absent"
  | Load_store_unavailable detail | Corrupt_original detail -> detail
;;

let outlook_of_owner_load_error = function
  | Verifier_review_owner.Load_store_unavailable _ -> Passes_with_time
  | Not_found | Corrupt_original _ -> Not_known_to_pass
;;

let commit_failed_of_load_error error =
  Commit_failed
    { detail = owner_load_error_detail error; outlook = outlook_of_owner_load_error error }
;;

let commit_apply_error_detail = function
  | Invalid_commit_intent detail -> detail
  | Workspace_commit_refused error -> Masc_domain.masc_error_to_string error
;;

(* The record says that the verdict is still owed: the next look reads the Task
   again and applies the verdict only if it has not arrived. *)
let commit_failed_of_waiting : commit_apply_error Lane_addon_request_commit.waiting -> stop_cause
  = function
  | Not_read detail ->
    Commit_failed
      { detail = "the Task of a kept verdict could not be read: " ^ detail
      ; outlook = Passes_with_time
      }
  | Not_shown ->
    Commit_failed
      { detail = "the verdict was applied and its Task does not show it"
      ; outlook = Passes_with_time
      }
  | Not_applied (Workspace_commit_refused refusal as error) ->
    Commit_failed
      { detail = commit_apply_error_detail error
      ; outlook = (if Masc_domain.is_retryable refusal then Passes_with_time else Not_known_to_pass)
      }
  | Not_applied (Invalid_commit_intent _ as error) ->
    Commit_failed { detail = commit_apply_error_detail error; outlook = Not_known_to_pass }
;;

let commit_verdict_with_effects ~observe_original ~apply_original
      (config : Workspace_utils_backend_setup.config) (task : Masc_domain.task)
      ~store ~attempt ~installation_id ~package_id
      ~verification_id ~authority ~verdict_label ~on_commit =
  let module O = Verifier_review_owner in
  let module P = Lane_addon_request_progress in
  let operation () =
    let* retained = O.load_retained ~store ~verification_id ~attempt ~installation_id ~package_id
      |> Result.map_error commit_failed_of_load_error in
    let original=O.original retained in
    (* What the record holds reads the same on the next look. *)
    let from_record read =
      Result.map_error (fun detail -> Commit_failed {detail;outlook=Not_known_to_pass}) read in
    let* judgment = from_record (match P.phase (O.progress retained) with
      | P.Judged json -> Ok json
      | Committing commit | Commit_unknown (commit,_) | Finished commit | Conflicted (commit,_) -> Ok commit.judgment
      | Captured | Admission_wait _ | Dispatch_pending _ | Rejected _ | Subdividing _ | Subdivided _ ->
        Error "domain commit lacks original retained judgment") in
    (* The record holds everything that the change follows from: the Task that
       the review began with, and the judgment. A record that already keeps
       another change is refused before the Task is read. *)
    let* change = from_record (
      let* status = Verifier_review_publication.captured_before retained in
      let* before = Verifier_review_commit_intent.before_of_status ~original status in
      Verifier_review_commit_intent.prepare ~original ~judgment ~authority ~before) in
    (* What the review read before it reported is read from its execution
       journal when the domain first applies the change, and once: a commit
       that applies nothing, because the verdict is already published or the
       observed state already equals it, reads no journal. A journal that
       cannot be read is named on the verdict; it does not refuse the commit. *)
    let module E = Verification_evidence_reads in
    let evidence_reads =
      Lazy.from_fun (fun () ->
        E.of_attempt ~base_path:config.base_path ~original (O.progress retained) |> E.to_yojson) in
    let observe=observe_original ~config ~original ~judgment ~authority in
    let apply change =
      apply_original ~config ~original ~judgment ~authority ~evidence_reads:(Lazy.force evidence_reads) change in
    let* _, ending =
      Lane_addon_request_commit.settle ~progress:O.progress
        ~save:(fun retained event ->
          O.advance ~store retained event |> Result.map_error commit_failed_of_load_error)
        ~change ~observe ~apply ~told:commit_apply_error_detail retained in
    match ending with
    | Settled ->
      Log.Misc.info "system LLM completion authority confirmed task_id=%s verification_id=%s authority=%s verdict=%s"
        task.id verification_id (Masc_domain.completion_authority_actor authority) verdict_label;
      Ok (Committed,on_commit)
    | Waiting waiting -> Error (commit_failed_of_waiting waiting)
    | Another_change -> from_record (Error "the record keeps another change than the one its judgment asks for")
    | Not_judged -> from_record (Error "domain commit lacks original retained judgment")
    | Superseded {commit=_; observed} ->
      let* state = from_record
        (Verifier_review_publication.superseding_state ~task_id:task.id ~verification_id observed) in
      Log.Misc.info
        "completion authority superseded task_id=%s verification_id=%s task=%s verdict=%s"
        task.id verification_id state verdict_label;
      Ok (Superseded_by {authority=state},
        Verification_run_registry.Superseded_by {authority=state}) in
  match operation () with
  | Ok outcome -> outcome
  | Error cause ->
    Stalled cause,registry_outcome_of_stop_cause cause
;;

let commit_verdict_with_config = commit_verdict_with_effects
  ~observe_original:observe_original_change ~apply_original:apply_original_change

let commit_verdict (runtime:runtime) = commit_verdict_with_config runtime.config

(** What the system lane does with one Task it was woken for, read off the
    status alone. Pure, so the routing is testable without a runtime. *)
type admission =
  | Review_completion
  | Not_awaiting

let admission_of_status = function
  | Masc_domain.AwaitingVerification _ -> Review_completion
  | Masc_domain.Todo
  | Masc_domain.Claimed _
  | Masc_domain.InProgress _
  | Masc_domain.Done _
  | Masc_domain.Cancelled _ -> Not_awaiting
;;

exception Retained_review_failed of exn * Printexc.raw_backtrace

let raise_retained_review_failure exn =
  let backtrace = Printexc.get_raw_backtrace () in
  raise (Retained_review_failed (exn, backtrace))
;;

let with_retained_publication fn =
  match fn () with
  | value -> value
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise_retained_review_failure exn
  | exception exn -> raise_retained_review_failure exn

let with_original_publication_guard ~store ~verification_id ~attempt ~installation_id ~package_id fn =
  match fn () with
  | value -> value
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    let preserve =
      match Eio.Cancel.protect (fun () -> Verifier_review_owner.load_retained
        ~store ~verification_id ~attempt ~installation_id ~package_id) with
      | Ok retained ->
        (match (Lane_addon_request_progress.observer
          (Verifier_review_owner.progress retained)).registration with
         | Lane_addon_request_receipt.Unobserved -> false
         | Pending _ | Acknowledged _ -> true)
      | Error _ -> true
      | exception error when Llm_provider.Reserved_exn.contains_reserved error ->
        raise_retained_review_failure error
      | exception _ -> true in
    if preserve
    then raise (Retained_review_failed (exn, backtrace))
    else Printexc.raise_with_backtrace exn backtrace

let preserve_original_publication ~store ~verification_id ~task_id ~producer =
  match Eio.Cancel.protect (fun () -> Verifier_review_owner.pending_commits
    ~verification_ids:[verification_id]
    ~terminal_pending:Verifier_review_publication.needs_publication ~store
    ~installation_id:host_installation_id ~package_id:host_package_id) with
  | Verifier_review_owner.{unreadable=_ :: _; pending=_} -> true
  | {unreadable=[]; pending} -> List.exists (fun retained ->
      let original=Verifier_review_owner.original retained in
      let request=Verifier_review_original.review_request original in
      Verifier_review_original.verification_id original=verification_id
        && request.Task.Anti_rationalization.task_id=task_id && request.agent_name=producer
        && (match (Lane_addon_request_progress.observer
          (Verifier_review_owner.progress retained)).registration with
          | Lane_addon_request_receipt.Unobserved -> false
          | Pending _ | Acknowledged _ -> true)) pending
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise_retained_review_failure exn
  | exception exn ->
    if Llm_provider.Reserved_exn.contains_reserved exn
    then raise_retained_review_failure exn
    else true

let unless_original_publication ~store ~verification_id ~task_id ~producer ~otherwise =
  if preserve_original_publication ~store ~verification_id ~task_id ~producer then false
  else (otherwise (); true)

let process_task_once ?(registry=Verification_run_registry.global ())
      (runtime : runtime)
      (task : Masc_domain.task)
      ~assignee
      ~verification_id
  =
  let authority = system_authority in
  (* Retained publication resumes its original lifecycle without registering a
     new Running row or substituting this recovery wake's clocks/tools. *)
  let started_at = Eio.Time.now runtime.clock in
  let tools = ref [] in
  let on_tool_result ~input result =
    tools :=
      Verification_run_registry.observe_tool_result
        ~input
        ~finished_at:(Eio.Time.now runtime.clock)
        result
      :: !tools
  in
  let store=Lane_addon_store.of_config runtime.config in
  (* The run row shows this review and decides nothing about it. When its end
     cannot be written, the review still ends the way it did, and the row says
     it runs until the next attempt registers or the server starts again. *)
  let complete ?evaluator_runtime (process_outcome, outcome) =
    (match
       Verification_run_registry.mark_completed
         registry
         ~verification_id
         ~outcome
         ~tools:(List.rev !tools)
         ?evaluator_runtime
         ~elapsed_s:(Eio.Time.now runtime.clock -. started_at)
         ()
     with
     | () -> ()
     | exception Sys_error detail ->
       Log.Misc.error
         "completion review ended and its run row could not be written task_id=%s verification_id=%s: %s"
         task.id
         verification_id
         detail);
    process_outcome
  in
  let complete_retained ~store ~retained (process_outcome,outcome) =
    let original=Verifier_review_owner.original retained in
    match Verifier_review_owner.load_retained ~store ~verification_id
      ~attempt:(Verifier_review_original.attempt original)
      ~installation_id:host_installation_id ~package_id:host_package_id with
    | Error error -> Stalled (Commit_failed {detail="terminal review owner readback unavailable";
        outlook=outlook_of_owner_load_error error})
    | Ok retained ->
      (match Lane_addon_request_progress.phase (Verifier_review_owner.progress retained) with
       | Finished _ | Conflicted _ ->
         (match Verifier_review_publication.publish_terminal ~store ~registry ~retained ~outcome with
          | Ok () -> process_outcome
          | Error detail -> Stalled (Commit_failed {detail;outlook=Not_known_to_pass}))
       | Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
       | Commit_unknown _ | Rejected _ | Subdividing _ | Subdivided _ ->
         (* The exact retained commit is unresolved; do not overwrite its
            immutable observation with a competing registry completion. *)
         process_outcome)
  in
  let stop cause =
    ignore (unless_original_publication ~store ~verification_id ~task_id:task.id ~producer:assignee
      ~otherwise:(fun () -> ignore (complete (Stalled cause,registry_outcome_of_stop_cause cause))));
    Stalled cause in
  let defer_unavailable ~stage ~outlook ~detail =
    stop (Infrastructure_unavailable { stage; detail; outlook }) in
  try
    match Verifier_review_owner.retained_commits ~store ~verification_id
      ~installation_id:host_installation_id ~package_id:host_package_id with
    | Error error -> defer_unavailable ~stage:Verification_run_registry.Review_preparation
        ~outlook:(outlook_of_owner_load_error error)
        ~detail:("original host judgment inventory unavailable: " ^ owner_load_error_detail error)
    | Ok pending ->
      match List.find_opt (fun retained ->
        let original=Verifier_review_owner.original retained in
        Verifier_review_original.verification_id original=verification_id
          && (Verifier_review_original.review_request original).task_id=task.id
          && (Verifier_review_original.review_request original).agent_name=assignee) pending with
      | Some retained -> with_retained_publication (fun () ->
        let stop cause=Stalled cause in
        let original=Verifier_review_owner.original retained in
        let judgment=match Lane_addon_request_progress.phase (Verifier_review_owner.progress retained) with
          | Judged judgment -> Some judgment
          | Committing commit | Commit_unknown (commit,_) | Finished commit
          | Conflicted (commit,_) -> Some commit.judgment
          | Captured | Admission_wait _ | Dispatch_pending _
          | Rejected _ | Subdividing _ | Subdivided _ -> None in
        (match judgment with
         | None -> stop (Raised {detail="retained host judgment changed during recovery"})
         | Some judgment ->
           (match Verifier_review_owner.judgment_of_json ~original judgment with
            | Error detail -> stop (Raised {detail})
            | Ok (result,_) -> (match result.Task.Anti_rationalization.verdict with
                | None -> stop (Raised {detail="original host judgment has no structured verdict"})
                | Some review_verdict ->
                  let on_commit=match review_verdict with
                    | Approve reason -> Verification_run_registry.Approved {reason}
                    | Reject { reason; flaws = _ } -> Verification_run_registry.Rejected {reason} in
                  complete_retained ~store ~retained
                    (commit_verdict runtime task ~store ~attempt:(Verifier_review_original.attempt original)
                      ~installation_id:host_installation_id ~package_id:host_package_id
                      ~verification_id ~authority ~verdict_label:(Task.Anti_rationalization.verdict_constructor_name review_verdict)
                      ~on_commit)))))
      | None ->
      match admission_of_status task.task_status with
      | Not_awaiting -> Stalled (Infrastructure_unavailable {
          stage=Verification_run_registry.Review_preparation;outlook=Not_known_to_pass;
          detail="Task is not awaiting this verification and has no retained host judgment"})
    | Review_completion ->
    match
      Verification_run_registry.register_running
        registry
        ~verification_id
        ~task_id:task.id
        ~producer:assignee
        ~authority_kind:(Verification_run_registry.authority_kind_of_completion_authority authority)
        ~authority_actor:(Masc_domain.completion_authority_actor authority)
        ~started_at
    with
    | exception Sys_error detail ->
      (* A verdict's row is confirmed against the last registration, and one of
         an earlier attempt refuses it. So no reviewer is asked before this
         attempt has its own. There is no row to end either: the earlier one
         stays the way its attempt left it. *)
      Stalled
        (Infrastructure_unavailable
           { stage = Verification_run_registry.Review_preparation
           ; detail = "review run row could not be written: " ^ detail
           ; outlook = Passes_with_time
           })
    | () ->
    match
      prepare_review
        ~config:runtime.config
        ~task
        ~assignee
        ~verification_id
        ~authority
    with
    | Error reason ->
      defer_unavailable
        ~stage:Verification_run_registry.Review_preparation
        ~outlook:Not_known_to_pass
        ~detail:reason
    | Ok prepared ->
      (let lookup_authority = Eio.Lazy.from_fun ~cancel:`Record (fun () -> Verification_authority_tools.create_task_review
         ~config:runtime.config ~verification_id ~task_id:task.id ~producer:assignee
         ~evidence_access:prepared.evidence_access) in
       let prepare_authority () =
         Eio.Lazy.force lookup_authority
         |> Result.map_error Keeper_sandbox_remote_lane.unavailable_text in
            (* Human labels close the judge's own loop: where an operator
               disagreed with a past verdict, the divergence returns to the
               judge as a few-shot example, false positives first. Filled
               here, where the ledger and the snapshot are read, so the
               question picker stays a pure mapping. *)
            let few_shot_block =
              match Eval_calibration.select_examples
                      ~base_path:runtime.config.base_path ~max_examples:judge_few_shot_examples with
              | Ok examples -> Eval_calibration.format_few_shot_block examples
              | Error (Eval_calibration.Read_failed error) ->
                Log.Misc.warn "review without calibration examples: %s"
                  (Dated_jsonl.read_error_to_string error);
                ""
              | Error (Eval_calibration.Incomplete_history count) ->
                Log.Misc.warn "review without calibration examples: %d unreadable verdict or label rows" count;
                ""
            in
            let question =
              { prepared.question with
                Task.Anti_rationalization.few_shot_block = few_shot_block
              ; evidence_posture =
                  evidence_posture_of_snapshot prepared.evidence_access
                (* The Task is the one awaiting this verification. Only a
                   committed verdict adds a row, and a verdict for another
                   verification of this Task is refused, so the chain read
                   here is the one this review's verdict is compared with. *)
              ; confirmation = Flaw_rejection_chain.confirmation task.flaw_rejections
              }
            in
            (* E06: retain the immutable original of this review attempt, then
               hand the review to the worker bridge. The original freezes the
               subject and the lookup grants; the worker can only answer the
               review, never widen the subject or reapply another
               verification's evidence. The verdict extraction, verdict tool
               and Task/Goal transition stay on this host side below. *)
            let owner_store =
              Lane_addon_store.of_config runtime.config
            in
            let installation_id = host_installation_id in
            let package_id = host_package_id in
            (* Whether the subject of the attempt was captured from
               [prepared] in this processing. An attempt opened after a
               refusal copies that subject, so this holds for it too. *)
            let captured_here = ref false in
            let prepare_attempt () : (int * Verifier_review_original.t, Verifier_review_worker.error) result =
              let* attempt =
                Verifier_review_owner.next_attempt ~store:owner_store ~verification_id
                  ~installation_id ~package_id
                  ~lookup:(fun () -> Result.map Verifier_review_original.lookup_of_authority
                    (prepare_authority ()))
                |> Result.map_error (function
                  | Verifier_review_owner.Load Verifier_review_owner.Not_found -> Verifier_review_worker.Original_not_found
                  | Verifier_review_owner.Load (Verifier_review_owner.Load_store_unavailable d) ->
                    Verifier_review_worker.Persistence_unavailable d
                  | Verifier_review_owner.Load (Verifier_review_owner.Corrupt_original d) ->
                    Verifier_review_worker.Original_corrupt d
                  | Verifier_review_owner.Lookup_unavailable d -> Verifier_review_worker.Authority_unavailable d
                  | Verifier_review_owner.Question_changed -> Verifier_review_worker.Question_changed) in
              let* () = match Verifier_review_owner.load_for_destination ~store:owner_store
                ~verification_id ~attempt ~installation_id ~package_id with
              | Ok _ -> Ok ()
              | Error (Verifier_review_owner.Load_store_unavailable detail) -> Error (Verifier_review_worker.Persistence_unavailable detail)
              | Error (Verifier_review_owner.Corrupt_original detail) -> Error (Verifier_review_worker.Original_corrupt detail)
              | Error Verifier_review_owner.Not_found ->
              let* lookup_authority = prepare_authority ()
                |> Result.map_error (fun detail -> Verifier_review_worker.Authority_unavailable detail) in
              let* original =
                Verifier_review_original.prepare
                  ~generator_runtime:(Option.map
                    (fun identity -> identity.Runtime_response_identity.runtime_id) prepared.producer_execution)
                  ~verification_id
                  ~attempt
                  ~question
                  ~lookup:(Verifier_review_original.lookup_of_authority lookup_authority)
                  prepared.review_request
                |> Result.map_error (fun reason -> Verifier_review_worker.Original_corrupt reason)
              in
              let* () = Verifier_review_owner.retain
                  ~store:owner_store
                  ~verification_id
                  ~attempt
                  ~installation_id
                  ~package_id
                  original
                |> Result.map_error (function
                  | Verifier_review_owner.Original_invalid d -> Verifier_review_worker.Original_corrupt d
                  | Verifier_review_owner.Identity_mismatch d -> Verifier_review_worker.Original_corrupt d
                  | Verifier_review_owner.Retain_store_unavailable d -> Verifier_review_worker.Persistence_unavailable d
                  | Verifier_review_owner.Already_retained d -> Verifier_review_worker.Original_corrupt d)
              in
              captured_here := true;
              Ok ()
              in
              let* original=Verifier_review_owner.load_for_destination ~store:owner_store
                ~verification_id ~attempt ~installation_id ~package_id
                |> Result.map_error (function Verifier_review_owner.Not_found -> Verifier_review_worker.Original_not_found
                  | Load_store_unavailable detail -> Verifier_review_worker.Persistence_unavailable detail
                  | Corrupt_original detail -> Verifier_review_worker.Original_corrupt detail) in
              Ok (attempt,original)
            in
            let is_lane_blocking_error error =
              match Keeper_review_admission_error.of_core_error error with
              | Some refusal -> Keeper_review_admission_error.is_lane_blocking refusal
              | None ->
              match Keeper_provider_refusal.of_core_error error with
              | Some (Keeper_provider_refusal.Key_refused _) -> true
              | Some (Keeper_provider_refusal.Account_busy _ | Keeper_provider_refusal.Spawn_refused _) ->
                false
              | None ->
              match Keeper_required_tools.of_core_error error with
              (* The slot's model or installed client cannot run any review
                 until a person changes it. *)
              | Some
                  { runtime_id = _
                  ; reason =
                      ( Installed_client_keeps_native_tools _ | Native_tools_cannot_be_disabled
                      | Model_tools_disabled | Binding_tools_unsupported )
                  } -> true
              | Some { runtime_id = _; reason = No_tools_supplied } -> false
              | None ->
                (match error with
                 | Agent_core.Error.Config cfg ->
                   (match cfg with
                    | Agent_core.Error.InvalidConfig _
                    | Agent_core.Error.MissingEnvVar _
                    | Agent_core.Error.UnsupportedProvider _
                    | Agent_core.Error.CredentialUnavailable _
                    | Agent_core.Error.SensitiveValueInConfig _ -> true)
                 | Agent_core.Error.Api
                     ( Llm_provider.Retry.AuthError _
                     | Llm_provider.Retry.AuthorizationError _
                     | Llm_provider.Retry.PaymentRequired _
                     | Llm_provider.Retry.NotFound _
                     | Llm_provider.Retry.Overloaded _
                     | Llm_provider.Retry.ServerError _
                     | Llm_provider.Retry.NetworkError _
                     | Llm_provider.Retry.Connect_failed _
                     | Llm_provider.Retry.Timeout _
                     | Llm_provider.Retry.RateLimited { retry_after = Some _; _ } )
                 | Agent_core.Error.Provider
                     ( Llm_provider.Error.AuthError _
                     | Llm_provider.Error.AuthorizationError _
                     | Llm_provider.Error.HardQuota _
                     | Llm_provider.Error.CapacityExhausted _
                     | Llm_provider.Error.ProviderUnavailable _
                     | Llm_provider.Error.NotFound _
                     | Llm_provider.Error.ServerError _
                     | Llm_provider.Error.NetworkError _
                     | Llm_provider.Error.Connect_failed _
                     | Llm_provider.Error.Timeout _
                     | Llm_provider.Error.InvalidConfig _
                     | Llm_provider.Error.RateLimit { retry_after = Some _; _ } ) -> true
                 | Agent_core.Error.Internal_carried _ ->
                   (match Keeper_internal_error.carried_masc_internal_error error with
                    | Some (Keeper_internal_error.Provider_paths_waiting _) -> true
                    | Some
                        ( Keeper_internal_error.Accept_rejected _
                        | Keeper_internal_error.Internal_unhandled_exception _
                        | Keeper_internal_error.Internal_bridge_exception _
                        | Keeper_internal_error.Incomplete_tool_transcript _
                        | Keeper_internal_error.Terminal_effect_failed _
                        | Keeper_internal_error.Provider_attempt_effect_fenced _
                        | Keeper_internal_error.Tool_correction_lost _
                        | Keeper_internal_error.Host_stopped_turn _
                        | Keeper_internal_error.Runtime_connection_closed _
                        | Keeper_internal_error.Receipt_persistence_failed _
                        | Keeper_internal_error.Gate_replay_repair_required _ )
                    | None -> false)
                 | Agent_core.Error.Api
                     ( Llm_provider.Retry.RateLimited { retry_after = None; _ }
                     | Llm_provider.Retry.ContextOverflow _
                     | Llm_provider.Retry.InputCapacity _
                     | Llm_provider.Retry.InvalidRequest _ )
                 | Agent_core.Error.Provider
                     ( Llm_provider.Error.RateLimit { retry_after = None; _ }
                     | Llm_provider.Error.InvalidRequest _
                     | Llm_provider.Error.ParseError _
                     | Llm_provider.Error.UnknownVariant _
                     | Llm_provider.Error.EmptyCompletion _
                     | Llm_provider.Error.ProviderTerminal _
                     | Llm_provider.Error.ProviderReportedError _
                     | Llm_provider.Error.ProviderWireError _ )
                 | Agent_core.Error.Agent _
                 | Agent_core.Error.Mcp _
                 | Agent_core.Error.Serialization _
                 | Agent_core.Error.Io _
                 | Agent_core.Error.Orchestration _
                 | Agent_core.Error.Media _
                 | Agent_core.Error.Internal _ -> false)
            in
            let run_once () =
              let saw_reply = ref false in
              let saw_non_lane_failure = ref false in
              let failed_slots = ref [] in
              let on_execution = function
                | Task.Anti_rationalization.Reply_received _ ->
                  saw_reply := true;
                  clear_verifier_lane_blocked ()
                | Task.Anti_rationalization.Admission_refused -> ()
                | Task.Anti_rationalization.Attempt_failed { runtime_id; error; _ } ->
                  if is_lane_blocking_error error
                  then failed_slots := runtime_id :: !failed_slots
                  else saw_non_lane_failure := true
              in
              let* attempt,original = prepare_attempt () in
              let* reviewed_original,result =
              with_original_publication_guard ~store:owner_store ~verification_id ~attempt
                ~installation_id ~package_id (fun () -> Verifier_review_worker.run_attempt
                ~prepare_observer_registration:(fun result ->
                  let* outcome=match result.Task.Anti_rationalization.verdict with
                    | Some (Approve reason) -> Ok (Verification_run_registry.Approved {reason})
                    | Some (Reject { reason; flaws = _ }) ->
                      Ok (Verification_run_registry.Rejected {reason})
                    | None -> Error "observer registration requires a retained verdict" in
                  let expected : Verification_run_registry.run = {
                    verification_id;task_id=task.id;producer=assignee;
                    authority_kind=Verification_run_registry.authority_kind_of_completion_authority authority;
                    authority_actor=Masc_domain.completion_authority_actor authority;
                    started_at;status=Verification_run_registry.Completed {outcome;
                      evaluator_runtime=Some result.evaluator_runtime;tools=List.rev !tools;
                      elapsed_s=Eio.Time.now runtime.clock -. started_at}} in
                  Verifier_review_publication.execution_receipt ~original ~result ~before:task.task_status ~expected)
                ~prepare_notes:(fun result ->
                  let unread_images =
                    if !captured_here
                    then List.map (fun (reference, reason) -> reference, Read_failed reason) prepared.unread_images
                    else unread_images_of_earlier_original ~original prepared.evidence_access in
                  review_notes ~request:prepared.request
                    ~evidence_access:prepared.evidence_access ~unread_images ~result ~authority)
                ~on_tool_result
                ~on_execution
                ~sw:(Some runtime.sw)
                ~store:owner_store
                ~verification_id
                ~attempt
                ~installation_id
                ~package_id
                ~base_path:runtime.config.base_path ~prepare_authority
                ~provider_rest:Verification_retry.provider_rest
                ())
              in
              (match result.Task.Anti_rationalization.verdict, result.gate with
               | Some _, _ -> clear_verifier_lane_blocked ()
               | None, Task.Anti_rationalization.Evaluator_unavailable
                 when (not !saw_reply) && (not !saw_non_lane_failure) && !failed_slots <> [] ->
                 set_verifier_lane_blocked (Some !failed_slots)
               | None, (Evaluator_unavailable | Structured_tool | Invalid_verdict) -> ());
              Ok (attempt,reviewed_original,result)
            in
            (* An attempt refused before dispatch because its lookup authority
               or answer format moved, and one an earlier run left without a
               verdict, asked no reviewer in this processing. The question is
               asked again once in it. The walk opens the next attempt with the
               authority this processing prepared, and the worker checks it
               against that same value. A second refusal keeps only its own
               record and waits for the next processing, as an unavailable
               lookup authority does. *)
            let run_result = match run_once () with
              | Error (Verifier_review_worker.Authority_changed _ | Attempt_closed) -> run_once ()
              | (Ok _ | Error (Verifier_review_worker.Original_not_found | Original_corrupt _
                  | Authority_unavailable _ | Grants_mismatch _ | Question_changed
                  | Execution_pending _ | Execution_repair_required _ | Persistence_unavailable _)) as result ->
                result
            in
            match run_result with
            | Error (Verifier_review_worker.Execution_pending detail) -> stop (Execution_pending {detail})
            | Error (Verifier_review_worker.Execution_repair_required detail) -> stop (Execution_repair_required {detail})
            | Error Verifier_review_worker.Attempt_closed ->
              stop (Execution_pending {detail="the attempt closed without asking a reviewer; the next attempt asks"})
            | Error (Verifier_review_worker.Authority_unavailable detail) ->
              (* The worker passes the reason on as text. Whether time alone
                 changes it is read off the authority this processing
                 prepared, which is the one the worker was given. *)
              let outlook =
                match Eio.Lazy.force lookup_authority with
                | Error (Keeper_sandbox_remote_lane.Unanswered _) -> Passes_with_time
                | Error (Keeper_sandbox_remote_lane.Refused _) | Ok _ -> Not_known_to_pass
              in
              defer_unavailable ~stage:Verification_run_registry.Lookup_surface ~outlook ~detail
            | Error (Verifier_review_worker.Persistence_unavailable detail) ->
              defer_unavailable ~stage:Verification_run_registry.Review_preparation
                ~outlook:Passes_with_time ~detail
            | Error Verifier_review_worker.Original_not_found -> stop (Raised {detail="verifier original not found"})
            | Error (Verifier_review_worker.Original_corrupt detail | Grants_mismatch detail) -> stop (Raised {detail})
            | Error Verifier_review_worker.Question_changed ->
              stop (Raised {detail="the submitted subject or evidence changed after the review original was prepared"})
            | Error (Verifier_review_worker.Authority_changed change) ->
              defer_unavailable ~stage:Verification_run_registry.Lookup_surface
                ~outlook:Not_known_to_pass
                ~detail:(Verifier_review_authority_change.to_string change)
            | Ok (attempt,original,result) ->
            (* Every verdict lands in the calibration ledger the Harness
               surface reads, with the evaluator that judged. A result
               without a verdict is a no-op inside; its reason goes to the
               verification run below. *)
            Eval_calibration.record_review_verdict
              ~base_path:runtime.config.base_path ~original ~result;
            let evaluator_runtime = result.evaluator_runtime in
            match result.verdict with
       | None ->
         let cause = not_reviewed_of_result result in
         complete ~evaluator_runtime (Stalled cause, registry_outcome_of_stop_cause cause)
       | Some review_verdict ->
         (* Built from [review_verdict]: the domain verdict drops the reason on
            approval, and the registry row is where an operator later asks what
            the reviewer checked. *)
         let on_commit =
           match review_verdict with
           | Task.Anti_rationalization.Approve reason ->
             Verification_run_registry.Approved { reason }
           | Task.Anti_rationalization.Reject { reason; flaws = _ } ->
             Verification_run_registry.Rejected { reason }
         in
         let publication = Verifier_review_owner.load_retained ~store:owner_store ~verification_id
           ~attempt ~installation_id ~package_id in
         (match publication with
          | Error error -> Stalled (Commit_failed {detail="retained review readback unavailable";
              outlook=outlook_of_owner_load_error error})
          | Ok retained -> with_retained_publication (fun () ->
            complete_retained ~store:owner_store ~retained
              (commit_verdict runtime task
                ~store:owner_store ~attempt ~installation_id ~package_id
                ~verification_id ~authority
                ~verdict_label:(Task.Anti_rationalization.verdict_constructor_name review_verdict)
                ~on_commit))))
  with
  | Retained_review_failed (exn, backtrace)
    when Llm_provider.Reserved_exn.contains_reserved exn ->
    (* The retained publication owns its terminal observation. *)
    Printexc.raise_with_backtrace exn backtrace
  | Retained_review_failed (exn, _) -> Stalled (Raised {detail=Printexc.to_string exn})
  | exn when Llm_provider.Reserved_exn.contains_cancellation exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (* Mirror the four exact lanes: a cancelled review completes its
       observation row before the cancellation continues, so it neither
       stays Running in memory nor vanishes on the next replay (lane audit
       W6 — a cancelled verifier run used to leave no trace at all). The
       Task obligation remains; the boot sweep restores its exact retained
       execution/commit state and never assumes cancellation means no dispatch. *)
    Eio.Cancel.protect (fun () ->
      ignore (unless_original_publication ~store ~verification_id ~task_id:task.id ~producer:assignee
        ~otherwise:(fun () -> complete
          ( (), Verification_run_registry.Review_cancelled
              {detail="review fiber cancelled: " ^ Printexc.to_string exn}))));
    Printexc.raise_with_backtrace exn backtrace
  | exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    stop (Raised { detail = Printexc.to_string exn })
;;

(* Boot and a change of the reviewers have no key to aim at. Everything else
   does, and must use [request_review] instead. *)
let request_sweep (runtime : runtime) =
  Atomic.set runtime.sweep_pending true;
  Eio.Condition.broadcast runtime.wake
;;

let request_active_sweep () =
  match Atomic.get active_runtime with
  | Some runtime ->
    request_sweep runtime;
    true
  | None -> false
;;

let request_review (runtime : runtime) key =
  let rec loop () =
    let current = Atomic.get runtime.targets in
    if List.exists (review_key_equal key) current
    then ()
    else if Atomic.compare_and_set runtime.targets current (key :: current)
    then ()
    else loop ()
  in
  loop ();
  Eio.Condition.broadcast runtime.wake
;;

(* Gives back a claimed verification. A wake that came while it ran is asked for
   again here, whoever held the claim. [true]: there was one. *)
let release_review (runtime : runtime) key =
  let woken = Completion_review_line.finish runtime.line key in
  if woken then request_review runtime key;
  woken
;;

let queue_retry ~sw ~wait ~dispatch pending scope =
  Eio.Switch.check sw;
  let rec enqueue () =
    let current = Atomic.get pending in
    let batch =
      match current with
      | None -> { keys = Review_keys.empty; sweep = false }
      | Some batch -> batch
    in
    let next =
      match scope with
      | Whole_backlog -> { batch with sweep = true }
      | Targets keys ->
        { batch with
          keys = List.fold_left (fun set key -> Review_keys.add key set) batch.keys keys
        }
    in
    if batch.sweep = next.sweep && Review_keys.equal batch.keys next.keys
    then Already_pending
    else if Atomic.compare_and_set pending current (Some next)
    then (
      match current with
      | Some _ -> Joined_running_timer
      | None ->
        (* A daemon, because nothing waits for this timer and the switch must
           not either: it only accelerates the next attempt at an obligation
           the backlog already holds. As an ordinary fiber it kept a normally
           returning [Switch.run] waiting out the whole interval. *)
        Eio.Fiber.fork_daemon ~sw (fun () ->
           wait ();
           (* Detach the entire batch before publication. A retry arriving
              during dispatch owns the next timer and cannot be cleared by
              this one. A cancelled timer leaves the durable awaiting Tasks
              for the next runtime's boot sweep. *)
          (match Atomic.exchange pending None with
           | None -> ()
           | Some { keys; sweep } ->
             dispatch
               (if sweep then Whole_backlog else Targets (Review_keys.elements keys)));
          `Stop_daemon);
        Armed_timer)
    else enqueue ()
  in
  enqueue ()
;;

let schedule_retry_scope (runtime : runtime) ~delay_sec scope =
  queue_retry
    ~sw:runtime.sw
    ~wait:(fun () -> Eio.Time.sleep runtime.clock delay_sec)
    ~dispatch:(function
      | Whole_backlog -> request_sweep runtime
      | Targets keys -> List.iter (request_review runtime) keys)
    runtime.retry_pending
    scope
;;

(* Retry when the first candidate whose failure passes with time can serve
   again: at the pulse when one already serves, or when the earliest recorded
   path rest ends (a provider's stated rate-limit or quota reset). The last
   diagnostic may name a different, long-resting slot. *)
let retry_delay_sec ~retry_interval_sec ~now = function
  | Not_reviewed { retryable_runtimes; _ } ->
    Verification_retry.delay ~retry_interval_sec ~now retryable_runtimes
  | Execution_pending _ | Execution_repair_required _ | Infrastructure_unavailable _ | Commit_failed _ | Raised _ -> retry_interval_sec
;;

(* A retry that only waits the pulse joins the shared timer. One that must
   wait out a resting slot arms its own: joining the shared timer would fire
   it at the pulse, inside the rest, and arming the shared timer with the
   rest would hold back every serving key and sweep that joins after it. A
   key asked for twice still has one look outstanding
   ([Completion_review_line]). *)
let schedule_retry (runtime : runtime) key ~delay_sec =
  if Float.compare delay_sec runtime.retry_interval_sec > 0
  then (
    Eio.Switch.check runtime.sw;
    Eio.Fiber.fork_daemon ~sw:runtime.sw (fun () ->
      Eio.Time.sleep runtime.clock delay_sec;
      request_review runtime key;
      `Stop_daemon);
    Armed_timer)
  else schedule_retry_scope runtime ~delay_sec (Targets [ key ])
;;

(* How a turn at a verification ended. *)
type turn =
  | Reviewed of process_outcome
  | Not_awaited
  | Subject_unreadable of string

(* Takes [turn] at a verification the caller claimed, gives the claim back and
   settles how the turn ended. *)
let run_claimed (runtime : runtime) (key : review_key) turn =
  let woken = ref false in
  let ended =
    (* fun-protect-finally-ok: [release_review] is non-suspending and must give
       the claim back on normal completion, exception, or cancellation. *)
    Fun.protect
      ~finally:(fun () -> woken := release_review runtime key)
      (fun () ->
         match turn () with
         | ended -> ended
         (* A turn runs in a fiber of the server's switch, where an exception
            that escapes it ends the server. It ends this review instead. Only
            a reserved one, such as a cancellation, goes on, also when a
            handler of the turn wrapped it. *)
         | exception Retained_review_failed (exn, backtrace)
           when Llm_provider.Reserved_exn.contains_reserved exn ->
           Printexc.raise_with_backtrace exn backtrace
         | exception exn ->
           Llm_provider.Reserved_exn.reraise_if_reserved exn;
           Reviewed (Stalled (Raised { detail = Printexc.to_string exn })))
  in
  (* A wake that came during the turn has asked for the next look already. A
     timer beside it would ask for a second one. *)
  let schedule ~delay_sec =
    if !woken then Armed_timer, 0. else schedule_retry runtime key ~delay_sec, delay_sec
  in
  match ended with
  | Reviewed (Committed | Superseded_by _) -> ()
  | Not_awaited ->
    Log.Misc.info
      "completion review skipped: its Task no longer awaits it task_id=%s verification_id=%s"
      key.task_id
      key.verification_id
  | Subject_unreadable detail ->
    Log.Misc.error
      "completion review could not read its Task or its retained judgment; it is looked at again task_id=%s verification_id=%s: %s"
      key.task_id
      key.verification_id
      detail;
    let (_ : retry_admission * float) = schedule ~delay_sec:runtime.retry_interval_sec in
    ()
  | Reviewed (Stalled cause) ->
    (* An evaluator failure that passes with time -- a transient error, or a
       path resting until a time its provider stated -- has no producer
       action that can legally advance the Task: it is still
       [AwaitingVerification]. The same holds for a machine or a store that
       did not answer and for a Task that could not be written. Re-arm the
       application-owned scan after the durable run observation is recorded,
       then say in the log what the scheduler did. Every other stall keeps the
       producer/operator contract, and restart recovery still comes from
       [start]'s initial pending scan.

       A key requests a retry whenever one candidate's failure passes with
       time, and a provider rest dates that retry at the rest's end rather
       than stopping it. A refused review that requests none had only failures
       time does not change -- a credential, a configuration, a refused
       request, an account refusal or a quota with no stated end -- and no
       timer looks at it again. A wake that can follow the repair does: a configuration
       commit, an account login or a server start sweeps the backlog, and the
       refused review opens its next attempt. Until one comes, that Task sits
       in [AwaitingVerification] and a producer or operator must act. *)
    let scheduling, delay_sec =
      match !woken, retry_request_of_stop_cause cause with
      | false, No_retry_requested -> Retry_not_requested, 0.
      | true, (No_retry_requested | Retry_requested | Observe_original_requested)
      | false, (Retry_requested | Observe_original_requested) ->
        let admission, delay_sec =
          schedule
            ~delay_sec:
              (retry_delay_sec
                 ~retry_interval_sec:runtime.retry_interval_sec
                 ~now:(Eio.Time.now runtime.clock)
                 cause)
        in
        Retry_admitted admission, delay_sec
    in
    (* The disposition is read after the scheduler answered, so the WARN
       names a timer that exists. *)
    announce_stall
      ~task_id:key.task_id
      ~verification_id:key.verification_id
      ~cause
      ~disposition:
        (let disposition = stall_disposition_of_scheduling ~retry_interval_sec:delay_sec scheduling in
         match cause with
         | Execution_pending _ ->
           (match disposition with
            | Verification_protocol.Retry_scheduled {delay} ->
              Verification_protocol.Original_observation_scheduled {delay}
            | Original_observation_scheduled _ | Original_repair_required | No_retry_armed -> disposition)
         | Execution_repair_required _ -> Verification_protocol.Original_repair_required
         | Infrastructure_unavailable _ | Commit_failed _ | Not_reviewed _ | Raised _ -> disposition)
;;

(* What the retained reviews of one scope leave to recover, each under the key
   it reviews. A wake names its verifications. A sweep (boot, a change of the
   reviewers) names none, so every record is asked. What cannot be read is
   logged here and nothing more is done for it in this wake; the others
   recover. A sweep that meets a file name the store does not know, or a record
   it cannot open, recovers none. *)
let pending_of_scope (runtime : runtime) ~scope =
  let store = Lane_addon_store.of_config runtime.config in
  let terminal_pending = Verifier_review_publication.needs_publication
  and installation_id = host_installation_id and package_id = host_package_id in
  let Verifier_review_owner.{pending; unreadable} = match scope with
    | Targets keys ->
      Verifier_review_owner.pending_commits ~terminal_pending ~store ~installation_id ~package_id
        ~verification_ids:(List.map (fun (key : review_key) -> key.verification_id) keys)
    | Whole_backlog ->
      (match Verifier_review_owner.all_pending_commits ~terminal_pending ~store ~installation_id ~package_id with
       | Ok (recovery, malformed) ->
         if malformed > 0 then
           Log.Misc.error "%d retained review records are malformed; their commits are not recovered"
             malformed;
         recovery
       | Error error ->
         Log.Misc.error "verifier original commit inventory unavailable; no commit recovery inferred: %s"
           (owner_load_error_detail error);
         Verifier_review_owner.{pending=[]; unreadable=[]})
  in
  List.iter
    (fun (name, error) ->
       Log.Misc.error "retained review commits unavailable, %s: %s" name (owner_load_error_detail error))
    unreadable;
  List.map (fun retained ->
    let original = Verifier_review_owner.original retained in
    { task_id = (Verifier_review_original.review_request original).Task.Anti_rationalization.task_id
    ; verification_id = Verifier_review_original.verification_id original }, retained) pending
  |> entries_in_scope ~scope

let recover_terminal_publications (runtime:runtime) ~registry pending =
  let module O=Verifier_review_owner in
  let module P=Lane_addon_request_progress in
  let store=Lane_addon_store.of_config runtime.config in
  let terminal=List.filter (fun (_,retained) -> match P.phase (O.progress retained) with
    | Finished _ | Conflicted _ -> true
    | Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
    | Commit_unknown _ | Rejected _ | Subdividing _ | Subdivided _ -> false) pending in
  let count,failures=List.fold_left (fun (count,failures) (key,retained) ->
    if not (Completion_review_line.claim runtime.line key) then count,failures else
    let result=Fun.protect ~finally:(fun () -> ignore (release_review runtime key : bool)) (fun () ->
      Verifier_review_publication.recover_terminal ~store ~registry ~retained) in
    match result with
    | Ok _ -> count+1,failures
    | Error detail -> count,(key.verification_id ^ ": " ^ detail)::failures)
    (0,[]) terminal in
  count,List.rev failures
;;

(* The verification and the producer of a judgment retained without a confirmed
   commit. [None] once its commit is settled. *)
let uncommitted_subject retained =
  match Lane_addon_request_progress.phase (Verifier_review_owner.progress retained) with
  | Finished _ | Conflicted _ -> None
  | Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
  | Commit_unknown _ | Rejected _ | Subdividing _ | Subdivided _ ->
    let original = Verifier_review_owner.original retained in
    let request = Verifier_review_original.review_request original in
    Some
      ( { task_id = request.Task.Anti_rationalization.task_id
        ; verification_id = Verifier_review_original.verification_id original
        }
      , request.agent_name )
;;

(* The Task and producer a turn reviews. They are read when the turn begins:
   while the verification stood in line, its producer may have submitted again
   or the operator may have decided. A judgment retained without a confirmed
   commit is settled whatever its Task awaits by then. *)
let subject_of_turn (runtime : runtime) (key : review_key) =
  let* inspection = Workspace.read_task_inspection_r runtime.config ~task_id:key.task_id in
  match inspection with
  | Workspace.Task_unobserved | Workspace.Task_deletion_recorded _ -> Ok None
  | Workspace.Inspected_task { task; location = _ } ->
    (match task.task_status with
     | Masc_domain.AwaitingVerification { assignee; verification_id; _ }
       when String.equal verification_id key.verification_id -> Ok (Some (task, assignee))
     | Masc_domain.AwaitingVerification _
     | Masc_domain.Todo
     | Masc_domain.Claimed _
     | Masc_domain.InProgress _
     | Masc_domain.Done _
     | Masc_domain.Cancelled _ ->
       let Verifier_review_owner.{ pending; unreadable } =
         Verifier_review_owner.pending_commits
           ~terminal_pending:Verifier_review_publication.needs_publication
           ~store:(Lane_addon_store.of_config runtime.config)
           ~verification_ids:[ key.verification_id ]
           ~installation_id:host_installation_id
           ~package_id:host_package_id
       in
       (match unreadable with
        | (_, error) :: _ -> Error (owner_load_error_detail error)
        | [] ->
          List.filter_map uncommitted_subject pending
          |> List.find_opt (fun (judged, _) -> review_key_equal judged key)
          |> Option.map (fun (_, producer) -> task, producer)
          |> Result.ok))
;;

let take_turn (runtime : runtime) (key : review_key) =
  if Completion_review_line.begin_turn runtime.line key
  then
    run_claimed runtime key (fun () ->
      match subject_of_turn runtime key with
      | Error detail -> Subject_unreadable detail
      | Ok None -> Not_awaited
      | Ok (Some (task, producer)) ->
        Reviewed
          (process_task_once runtime task ~assignee:producer ~verification_id:key.verification_id))
;;

let process_scope (runtime : runtime) ~scope =
  let pending = pending_of_scope runtime ~scope in
  let _,failures =
    recover_terminal_publications runtime ~registry:(Verification_run_registry.global ()) pending in
  List.iter (fun detail ->
    Log.Misc.error "retained Task publication recovery unavailable: %s" detail) failures;
  match Workspace_backlog.read_backlog_r runtime.config with
  | Error detail ->
    Log.Misc.error
      "system LLM completion authority backlog read failed; pending tasks remain unresolved: %s"
      detail;
    (* The next read keeps the scope. A whole-backlog read in place of a named
       one would ask every refused review again for one failed read. *)
    let (_ : retry_admission) =
      schedule_retry_scope runtime ~delay_sec:runtime.retry_interval_sec scope
    in
    ()
  | Ok backlog ->
    let awaiting =
      List.filter_map
        (fun (task : Masc_domain.task) ->
           match task.task_status with
           | Masc_domain.AwaitingVerification { verification_id; _ } ->
             Some { task_id = task.id; verification_id }
           | Masc_domain.Todo
           | Masc_domain.Claimed _
           | Masc_domain.InProgress _
           | Masc_domain.Done _
           | Masc_domain.Cancelled _ -> None)
        backlog.tasks
    in
    let uncommitted =
      List.filter_map (fun (_, retained) -> Option.map fst (uncommitted_subject retained)) pending
    in
    List.iter
      (fun (key, ()) ->
         if Completion_review_line.enter runtime.line key
         then
           Eio.Fiber.fork ~sw:runtime.sw (fun () ->
             Eio.Semaphore.acquire runtime.review_slots;
             (* fun-protect-finally-ok: [Eio.Semaphore.release] is
                non-suspending and must return the bounded review slot on
                normal completion, exception, or cancellation. *)
             Fun.protect
               ~finally:(fun () -> Eio.Semaphore.release runtime.review_slots)
               (fun () -> take_turn runtime key)))
      (entries_in_scope ~scope (List.map (fun key -> key, ()) (awaiting @ uncommitted)))
;;

let request_rejection_delivery (runtime : runtime) =
  Atomic.set runtime.rejection_delivery_pending true;
  Eio.Condition.broadcast runtime.wake
;;

let retry_rejection_delivery (runtime : runtime) =
  if Atomic.compare_and_set runtime.rejection_retry_pending false true then
    (* Same reason as the review timer: the retry is an accelerator, and the
       reconcile backlog is the durable obligation. Nothing joins it. *)
    Eio.Fiber.fork_daemon ~sw:runtime.sw (fun () ->
      Eio.Time.sleep runtime.clock runtime.retry_interval_sec;
      Atomic.set runtime.rejection_retry_pending false;
      request_rejection_delivery runtime;
      `Stop_daemon)
;;

let process_rejection_deliveries (runtime : runtime) =
  (* Separate from review scopes: retrying a delivery must never run another
     model judgment over an already-settled verdict. The backlog is the durable
     obligation and this timer only accelerates the next attempt. *)
  match Completion_authority_wakeup.reconcile_pending ~config:runtime.config with
  | Ok { retained = 0; _ } -> ()
  | Ok _ -> retry_rejection_delivery runtime
  | Error detail ->
    Log.Misc.error "completion repair backlog unavailable: %s" detail;
    retry_rejection_delivery runtime
;;

let run (runtime : runtime) : [ `Stop_daemon ] =
  Eio.Condition.loop_no_mutex runtime.wake (fun () ->
    (* Targets first: a named verification is the common case and costs one
       backlog read for the batch that accumulated since the last wake. The
       sweep stays for boot and for a change of the reviewers, which have no
       key to aim at. *)
    (match take_targets runtime with
     | [] -> ()
     | (_ :: _) as keys -> process_scope runtime ~scope:(Targets keys));
    if Atomic.exchange runtime.sweep_pending false
    then process_scope runtime ~scope:Whole_backlog;
    if Atomic.exchange runtime.rejection_delivery_pending false
    then process_rejection_deliveries runtime;
    None)
;;

let install_callback (runtime : runtime) =
  Atomic.set Workspace_hooks.rejection_delivery_requested_fn (fun config ->
    if String.equal config.Workspace.base_path runtime.config.base_path
    then request_rejection_delivery runtime
    else Log.Misc.error "completion repair rejected wake from another base path");
  Atomic.set Workspace_hooks.verification_submitted_fn
    (fun config ~task ~assignee ~verification_id ->
       if not (String.equal config.base_path runtime.config.base_path)
       then
         Log.Misc.error
           "system LLM completion authority rejected submit from another base path task_id=%s verification_id=%s"
           task.id
           verification_id
       else if String.equal (String.trim verification_id) ""
       then
         Log.Misc.error
           "system LLM completion authority rejected empty verification id task_id=%s"
           task.id
       else (
         request_review runtime { task_id = task.id; verification_id };
         Log.Misc.info
           "system LLM completion authority scheduled task_id=%s verification_id=%s producer=%s"
           task.id
           verification_id
           assignee))
;;

let make_runtime ~sw ~clock ~(config:Workspace_utils_backend_setup.config) =
    { config
    ; sw
    ; clock
    ; wake = Eio.Condition.create ()
    ; sweep_pending = Atomic.make true
    ; rejection_delivery_pending = Atomic.make true
    ; rejection_retry_pending = Atomic.make false
    ; targets = Atomic.make []
    ; retry_pending = Atomic.make None
    ; retry_interval_sec = Env_config.Timeouts.maintenance_pulse_interval_sec ()
    ; line = Completion_review_line.create ()
    ; review_slots = shared_review_slots
    }

;;

let start ~sw ~clock ~(config : Workspace_utils_backend_setup.config) =
  Eio.Switch.check sw;
  let runtime=make_runtime ~sw ~clock ~config in
  let owner = Some runtime in
  match Atomic.compare_and_set active_runtime None owner with
  | false ->
    (match Atomic.get active_runtime with
     | Some active when String.equal active.config.base_path config.base_path ->
       Log.Misc.warn
         "system LLM completion authority already started for base path %s"
         config.base_path
     | Some active ->
       Log.Misc.error
         "system LLM completion authority already owns base path %s; refusing second base path %s"
         active.config.base_path
         config.base_path
     | None ->
       (* A concurrent starter won the CAS between the failed read and this
          branch. The next bootstrap owns the diagnostic; no duplicate lane is
          created here. *)
       Log.Misc.error
         "system LLM completion authority start race left no visible owner")
  | true ->
    let previous_submitted_hook =
      Atomic.get Workspace_hooks.verification_submitted_fn
    in
    let previous_rejection_hook =
      Atomic.get Workspace_hooks.rejection_delivery_requested_fn
    in
    clear_verifier_lane_blocked ();
    install_callback runtime;
    Eio.Switch.on_release sw (fun () ->
      if Atomic.compare_and_set active_runtime owner None
      then (
        clear_verifier_lane_blocked ();
        Atomic.set Workspace_hooks.verification_submitted_fn previous_submitted_hook;
        Atomic.set Workspace_hooks.rejection_delivery_requested_fn previous_rejection_hook));
    Eio.Fiber.fork_daemon ~sw (fun () -> run runtime)
;;

type operator_reconciliation_result =
  { task_id : string
  ; verification_id : string
  ; assignee : string
  ; backlog_version : int
  ; reconciled_attempt : int
  ; repair_detail : string
  ; review_scheduled : bool
  }

let require_exact_nonblank ~field value =
  if not (String.equal value "") && String.equal value (String.trim value)
  then Ok value
  else
    Error
      (Masc_domain.System
         (Masc_domain.System_error.ValidationError
            (field ^ " must be non-empty without surrounding whitespace")))
;;

let reconcile_verification_original_r
      (config : Workspace_utils_backend_setup.config)
      ~operator_actor
      ~task_id
      ~expected_assignee
      ~expected_version
      ~expected_verification_id
      ~reason
      ()
  : operator_reconciliation_result Masc_domain.masc_result
  =
  let* () =
    if not (Workspace.is_initialized config)
    then Error (Masc_domain.System Masc_domain.System_error.NotInitialized)
    else Ok ()
  in
  let* _task_id = Workspace.validate_task_id_r task_id in
  let* _expected_assignee = Workspace.validate_agent_name_r expected_assignee in
  let* operator_actor = require_exact_nonblank ~field:"operator_actor" operator_actor in
  let* expected_verification_id =
    require_exact_nonblank ~field:"expected_verification_id" expected_verification_id
  in
  let* reason = require_exact_nonblank ~field:"reason" reason in
  let matching_runtime () =
    match Atomic.get active_runtime with
    | Some runtime when String.equal runtime.config.base_path config.base_path ->
      Some runtime
    | Some _ | None -> None
  in
  let key = { task_id; verification_id = expected_verification_id } in
  let claimed_runtime = matching_runtime () in
  let* () =
    match claimed_runtime with
    | None -> Ok ()
    | Some runtime ->
      if Completion_review_line.claim runtime.line key
      then Ok ()
      else
        Error
          (Masc_domain.System
             (Masc_domain.System_error.LockContention
                { key = Printf.sprintf "%s:%s" task_id expected_verification_id
                ; refusal = Masc_domain.System_error.Attempts_spent { attempts = 1 }
                }))
  in
  let check_backlog_awaiting () =
    let* backlog =
      Workspace_backlog.read_backlog_r config
      |> Result.map_error (fun message ->
        Masc_domain.System (Masc_domain.System_error.IoError message))
    in
    let* () =
      if backlog.version = expected_version
      then Ok ()
      else
        Error
          (Masc_domain.Task
             (Masc_domain.Task_error.BacklogVersionConflict
                { expected = expected_version; actual = backlog.version }))
    in
    let* task = Workspace_task_lifecycle.require_for_update ~task_id backlog.tasks in
    let* assignee, verification_id =
      match task.task_status with
      | Masc_domain.AwaitingVerification { assignee; verification_id; _ } ->
        Ok (assignee, verification_id)
      | Masc_domain.Todo
      | Masc_domain.Claimed _
      | Masc_domain.InProgress _
      | Masc_domain.Done _
      | Masc_domain.Cancelled _ ->
        Error
          (Masc_domain.Task
             (Masc_domain.Task_error.InvalidState
                (Printf.sprintf
                   "Task %s status %s is not awaiting verification"
                   task_id
                   (Masc_domain.task_status_to_string task.task_status))))
    in
    let* () =
      if String.equal assignee expected_assignee
      then Ok ()
      else
        Error
          (Masc_domain.Task
             (Masc_domain.Task_error.InvalidState
                (Printf.sprintf
                   "Task %s assignee mismatch (expected %s, got %s)"
                   task_id
                   expected_assignee
                   assignee)))
    in
    let* () =
      if String.equal verification_id expected_verification_id
      then Ok ()
      else
        Error
          (Masc_domain.Task
             (Masc_domain.Task_error.VerificationSuperseded
                { task_id
                ; requested = expected_verification_id
                ; current = verification_id
                }))
    in
    Ok (assignee, verification_id, backlog.version)
  in
  let reconciled =
    Fun.protect
      ~finally:(fun () ->
        Option.iter
          (fun runtime -> ignore (release_review runtime key : bool))
          claimed_runtime)
      (fun () ->
         let* assignee, verification_id, _initial_version = check_backlog_awaiting () in
         let store = Lane_addon_store.of_config config in
         let map_owner_error = function
           | Verifier_review_owner.Not_found ->
             Masc_domain.Task
               (Masc_domain.Task_error.InvalidState
                  (Printf.sprintf
                     "verification %s has no retained review original"
                     verification_id))
           | Verifier_review_owner.Load_store_unavailable detail ->
             Masc_domain.System
               (Masc_domain.System_error.StorageUnavailable
                  { store = Verifier_review_owner.scope; detail })
           | Verifier_review_owner.Corrupt_original detail ->
             Masc_domain.System (Masc_domain.System_error.IoError detail)
         in
         let* frontier =
           Verifier_review_owner.frontier_retained
             ~store
             ~verification_id
             ~installation_id:host_installation_id
             ~package_id:host_package_id
           |> Result.map_error map_owner_error
         in
         let* retained =
           match frontier with
           | Some retained -> Ok retained
           | None ->
             Error
               (Masc_domain.Task
                  (Masc_domain.Task_error.InvalidState
                     (Printf.sprintf
                        "verification %s has no retained review original requiring reconciliation"
                        verification_id)))
         in
         let original = Verifier_review_owner.original retained in
         let req = Verifier_review_original.review_request original in
         let* () =
           if String.equal req.Task.Anti_rationalization.task_id task_id
              && String.equal req.agent_name assignee
           then Ok ()
           else
             Error
               (Masc_domain.Task
                  (Masc_domain.Task_error.InvalidState
                     (Printf.sprintf
                        "retained review original for %s belongs to task %s (%s)"
                        verification_id
                        req.task_id
                        req.agent_name)))
         in
         let* () =
           match Lane_addon_request_progress.phase (Verifier_review_owner.progress retained) with
           | Lane_addon_request_progress.Dispatch_pending _ -> Ok ()
           | Captured | Admission_wait _ ->
             Error
               (Masc_domain.Task
                  (Masc_domain.Task_error.InvalidState
                     "original verification has not dispatched; no reconciliation required"))
           | Judged _ | Committing _ | Commit_unknown _ | Finished _ | Conflicted _ ->
             Error
               (Masc_domain.Task
                  (Masc_domain.Task_error.InvalidState
                     "original verification already holds a retained judgment"))
           | Rejected _ | Subdividing _ | Subdivided _ ->
             Error
               (Masc_domain.Task
                  (Masc_domain.Task_error.InvalidState
                     (Printf.sprintf
                        "original verification attempt %d is already closed"
                        (Verifier_review_original.attempt original))))
         in
         let* repair_detail =
           match Verifier_review_worker.diagnose_pending ~base_path:config.base_path retained with
           | Verifier_review_worker.Pending_repair_required detail -> Ok detail
           | Pending_observation_unavailable detail ->
             Error
               (Masc_domain.System
                  (Masc_domain.System_error.StorageUnavailable
                     { store = "verifier-execution-journal"; detail }))
           | Pending_awaiting ->
             Error
               (Masc_domain.Task
                  (Masc_domain.Task_error.InvalidState
                     "original verification execution is still active"))
           | Pending_verdict ->
             Error
               (Masc_domain.Task
                  (Masc_domain.Task_error.InvalidState
                     "original verification execution settled a verdict; wait for completion authority commit"))
           | Pending_no_verdict ->
             (* The next turn at this review closes the attempt the same way.
                The operator need not wait for it. *)
             Ok "the execution ended without a verdict and left no unsettled effect"
         in
         let evaluator_runtime =
           match
             Verifier_review_execution.references
               ~original
               (Verifier_review_owner.progress retained)
           with
           | Ok (_ :: _ as refs) ->
             List.fold_left
               (fun _ reference -> Verifier_review_execution.reference_runtime_id reference)
               "operator_reconciled"
               refs
           | Ok [] | Error _ -> "operator_reconciled"
         in
         let reconciliation : Verifier_review_owner.operator_reconciliation =
           { operator_actor
           ; reason
           ; repair_detail
           ; reconciled_at = Time_compat.now ()
           }
         in
         let result : Task.Anti_rationalization.review_result =
           { verdict = None
           ; evaluator_runtime
           ; generator_runtime = Verifier_review_original.generator_runtime original
           ; evaluator_execution = None
           ; gate = Task.Anti_rationalization.Evaluator_unavailable
           ; fallback_reason =
               Some
                 (Printf.sprintf
                    "operator %s reconciled original (%s): %s"
                    operator_actor
                    repair_detail
                    reason)
           ; retryable_runtimes = []
           ; model_absent_runtimes = []
           }
         in
         let* evidence =
           Verifier_review_owner.operator_reconciliation_to_json reconciliation ~result
           |> Result.map_error (fun detail ->
             Masc_domain.System (Masc_domain.System_error.ValidationError detail))
         in
         (* Re-verify backlog version and AwaitingVerification identity under the
            backlog lock around [Verifier_review_owner.advance] so a concurrent
            Task transition (Done / Cancelled / superseded verification) cannot
            race between diagnosis and durable refusal publication. *)
         Workspace_task_observation.with_backlog_lock config (fun ~record:_ ->
           let* assignee, verification_id, backlog_version = check_backlog_awaiting () in
           let* _ =
             Verifier_review_owner.advance
               ~store
               retained
               (Lane_addon_request_progress.Refused
                  { stage = Lane_addon_request_progress.Execution; evidence })
             |> Result.map_error map_owner_error
           in
           Ok
             ( assignee
             , verification_id
             , backlog_version
             , Verifier_review_original.attempt original
             , repair_detail )))
  in
  let* assignee, verification_id, backlog_version, reconciled_attempt, repair_detail = reconciled in
  let review_scheduled =
    match matching_runtime () with
    | Some runtime ->
      request_review runtime key;
      true
    | None -> false
  in
  Log.Misc.info
    "operator %s reconciled verification original task_id=%s verification_id=%s attempt=%d repair_detail=%s review_scheduled=%b"
    operator_actor
    task_id
    verification_id
    reconciled_attempt
    repair_detail
    review_scheduled;
  Ok
    { task_id
    ; verification_id
    ; assignee
    ; backlog_version
    ; reconciled_attempt
    ; repair_detail
    ; review_scheduled
    }
;;

module For_testing = struct
  let unless_original_publication = unless_original_publication
  type nonrec commit_apply_error = commit_apply_error =
    | Invalid_commit_intent of string
    | Workspace_commit_refused of Masc_domain.masc_error
  let observe_original = observe_original_change
  let apply_original = apply_original_change

  let recover_original_publications ~registry ~config ~sw ~clock =
    let runtime=make_runtime ~config ~sw ~clock in
    recover_terminal_publications runtime ~registry (pending_of_scope runtime ~scope:Whole_backlog)

  let process_original_once ~registry ~config ~sw ~clock ~task ~assignee ~verification_id =
    let runtime=make_runtime ~config ~sw ~clock in
    match process_task_once ~registry runtime task ~assignee ~verification_id with
    | Committed -> Ok ()
    | Superseded_by {authority} -> Error ("original superseded by " ^ authority)
    | Stalled cause -> Error (stop_cause_detail cause)

  let commit_original_with_effects ~observe ~apply ~config ~task ~store ~attempt ~installation_id ~package_id ~verification_id =
    match commit_verdict_with_effects ~observe_original:observe ~apply_original:apply
      config task ~store ~attempt ~installation_id ~package_id
      ~verification_id ~authority:system_authority ~verdict_label:"retained" ~on_commit:(Verification_run_registry.Approved {reason="retained"}) with
    | Committed,_ -> Ok ()
    | Superseded_by {authority},_ -> Error ("original superseded by " ^ authority)
    | Stalled cause,_ -> Error (stop_cause_detail cause)

  let commit_original = commit_original_with_effects
    ~observe:observe_original_change ~apply:apply_original_change

  let authority_actor = authority_actor
  let retry_delay_of_paths = Verification_retry.delay_of_paths
  let evidence_refs_of_output = evidence_refs_of_output
  let verdict_question_of_request = verdict_question_of_request
  let completion_verdict_of_review = completion_verdict_of_review

  type nonrec unread_reason = unread_reason =
    | Read_failed of Workspace_verification_store.read_binary_error
    | Captured_earlier

  let review_notes = review_notes

  type nonrec evidence_images = evidence_images =
    { images : Task.Anti_rationalization.evidence_image list
    ; unread : (string * Workspace_verification_store.read_binary_error) list
    }

  let evidence_images_of_snapshot = evidence_images_of_snapshot

  type nonrec retry_request = retry_request =
    | Retry_requested
    | Observe_original_requested
    | No_retry_requested

  type nonrec retry_admission = retry_admission =
    | Armed_timer
    | Joined_running_timer
    | Already_pending

  type nonrec retry_scheduling = retry_scheduling =
    | Retry_not_requested
    | Retry_admitted of retry_admission

  type nonrec outlook = outlook =
    | Passes_with_time
    | Not_known_to_pass

  type nonrec stop_cause = stop_cause =
    | Infrastructure_unavailable of
        { stage : Verification_run_registry.infrastructure_stage
        ; detail : string
        ; outlook : outlook
        }
    | Commit_failed of
        { detail : string
        ; outlook : outlook
        }
    | Not_reviewed of
        { gate : string
        ; detail : string
        ; evaluator_runtime : string
        ; retryable_runtimes : string list
        ; model_absent_runtimes : string list
        }
    | Execution_pending of { detail : string }
    | Execution_repair_required of { detail : string }
    | Raised of { detail : string }

  type nonrec process_outcome = process_outcome =
    | Committed
    | Superseded_by of { authority : string }
    | Stalled of stop_cause

  let process_active_task ~task_id ~verification_id =
    match Atomic.get active_runtime with
    | None -> false
    | Some runtime ->
      let key = { task_id; verification_id } in
      let in_line = Completion_review_line.enter runtime.line key in
      if in_line then take_turn runtime key;
      in_line

  let retry_pending ~task_id ~verification_id =
    match Atomic.get active_runtime with
    | None -> false
    | Some runtime ->
      match Atomic.get runtime.retry_pending with
      | None -> false
      | Some batch -> batch.sweep || Review_keys.mem {task_id;verification_id} batch.keys

  let not_reviewed_of_result = not_reviewed_of_result
  let commit_failed_of_load_error = commit_failed_of_load_error
  let commit_failed_of_waiting = commit_failed_of_waiting
  let retry_request_of_stop_cause = retry_request_of_stop_cause
  let retry_delay_sec = retry_delay_sec
  let stall_disposition_of_scheduling = stall_disposition_of_scheduling
  let announce_stall = announce_stall

  type nonrec review_key = review_key =
    { task_id : string
    ; verification_id : string
    }

  type nonrec scan_scope = scan_scope =
    | Whole_backlog
    | Targets of review_key list

  let entries_in_scope = entries_in_scope

  let make_retry_scheduler ~sw ~wait ~dispatch =
    let pending = Atomic.make None in
    queue_retry ~sw ~wait ~dispatch pending
  ;;

  type nonrec admission = admission =
    | Review_completion
    | Not_awaiting

  let admission_of_status = admission_of_status
end
