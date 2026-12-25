open Alcotest

module Q = Keeper_approval_queue_rules_types

let yojson = testable Yojson.Safe.pretty_print Yojson.Safe.equal

module Origin = Keeper_approval_origin

let origin_turn n = Ids.Turn_ref.make ~trace_id:"origin-test" ~absolute_turn:n

let direct_origin id turn =
  let operation_id = match Keeper_operation_id.of_string id with
    | Ok id -> id | Error reason -> fail reason in
  Origin.direct_operation ~operation_id ~turn_ref:(origin_turn turn)

let admitted_origin hash revision post turn =
  let source = match Origin.admitted_source ~snapshot_ref:(Agent_core_sha256.digest_string hash)
      ~admitted_revision:revision ~board_post_id:post with
    | Ok source -> source | Error reason -> fail reason in
  match Origin.admitted_sources ~sources:[source] ~turn_ref:(origin_turn turn) with
  | Ok origin -> origin | Error reason -> fail reason

let test_origin_identity_ignores_physical_turns () =
  let a = direct_origin "operation-a" 1 in
  let resumed = direct_origin "operation-a" 2 in
  check bool "same operation across turns" true (Origin.same_logical_source a resumed);
  check bool "distinct operations on one surface" false
    (Origin.same_logical_source a (direct_origin "operation-b" 1));
  let board = admitted_origin "a" 1L (Some "post-a") 1 in
  check bool "same admitted Board request across turns" true
    (Origin.same_logical_source board (admitted_origin "a" 1L (Some "post-a") 2));
  check bool "distinct admitted Board requests" false
    (Origin.same_logical_source board (admitted_origin "b" 1L (Some "post-b") 1));
  check bool "readmission revision is a different intent" false
    (Origin.same_logical_source board (admitted_origin "a" 2L (Some "post-a") 1));
  check bool "explicit absence is not an admitted operation" false
    (Origin.same_logical_source Origin.unavailable a)
;;

let test_origin_source_sets_are_canonical () =
  let source text = match Origin.admitted_source ~snapshot_ref:(Agent_core_sha256.digest_string text)
      ~admitted_revision:0L ~board_post_id:None with
    | Ok source -> source | Error reason -> fail reason in
  let a, b = source "a", source "b" in
  let make sources = match Origin.admitted_sources ~sources ~turn_ref:(origin_turn 1) with
    | Ok value -> value | Error reason -> fail reason in
  check yojson "source order has no identity effect"
    (Origin.to_yojson (make [a;b])) (Origin.to_yojson (make [b;a]));
  List.iter (fun sources -> match Origin.admitted_sources ~sources ~turn_ref:(origin_turn 1) with
    | Error _ -> () | Ok _ -> fail "invalid source set accepted") [ []; [a;a] ];
  List.iter (fun (admitted_revision, board_post_id) ->
    match Origin.admitted_source ~snapshot_ref:(Agent_core_sha256.digest_string "a")
        ~admitted_revision ~board_post_id with
    | Error _ -> () | Ok _ -> fail "invalid admitted source accepted")
    [ -1L, None; 0L, Some " post-a" ];
  let written = Origin.to_yojson (make [a]) in
  let rec with_snapshot_ref text = function
    | `Assoc fields ->
      `Assoc (List.map (fun (key, value) ->
        key, if String.equal key "snapshot_ref" then `String text else with_snapshot_ref text value) fields)
    | `List values -> `List (List.map (with_snapshot_ref text) values)
    | other -> other
  in
  List.iter (fun text ->
    check bool "a stored source reference must be a digest" true
      (Result.is_error (Origin.of_yojson (with_snapshot_ref text written))))
    [ "invented"; String.make 64 'G' ]
;;

let test_origin_json_is_closed_and_retains_original_witness () =
  List.iter (fun value ->
    match Origin.of_yojson (Origin.to_yojson value) with
    | Ok actual -> check yojson "origin round trip" (Origin.to_yojson value) (Origin.to_yojson actual)
    | Error reason -> fail reason)
    [ Origin.unavailable; direct_origin "operation-a" 1; admitted_origin "a" 1L (Some "post-a") 1 ];
  let replace key value = function
    | `Assoc fields -> `Assoc ((key,value) :: List.remove_assoc key fields)
    | _ -> fail "expected object" in
  let direct = Origin.to_yojson (direct_origin "operation-a" 1) in
  let board = Origin.to_yojson (admitted_origin "a" 1L (Some "post-a") 1) in
  let source = Yojson.Safe.Util.member "source" board in
  let item = match Yojson.Safe.Util.member "sources" source with
    | `List [item] -> item | _ -> fail "expected exact source" in
  let source_item item = replace "source" (replace "sources" (`List [item]) source) board in
  let rejects json = match Origin.of_yojson json with
    | Error _ -> () | Ok _ -> fail "malformed origin accepted" in
  List.iter rejects
    [ `Assoc ["source", Yojson.Safe.Util.member "source" direct]
    ; (match direct with `Assoc fields -> `Assoc (("turn_ref", `Null) :: fields) | _ -> fail "object")
    ; replace "unexpected" `Null direct
    ; replace "source" (`Assoc ["kind", `String "prompt_guess"]) direct
    ; replace "turn_ref" `Null direct
    ; replace "turn_ref" (`String "bad-turn") direct
    ; replace "turn_ref" (Ids.Turn_ref.to_yojson (origin_turn 1)) (Origin.to_yojson Origin.unavailable)
    ; source_item (replace "admitted_revision" (`String "01") item)
    ; source_item (replace "admitted_revision" (`Int 1) item)
    ; source_item (replace "board_post_id" (`Bool true) item)
    ]
;;

let test_origin_admission_uses_actual_source_envelopes () =
  let turn_ref = origin_turn 1 in
  let board : Keeper_event_queue.stimulus =
    { post_id = "board-post-a"; urgency = Normal; arrived_at = 1.0
    ; payload = Board_signal
        { kind = Post_created; author = "author"; title = "request"; content = "do this"
        ; hearth = None; updated_at = None; audience = Keeper_event_queue.Audience_discoverable } } in
  let bootstrap = {board with post_id = "bootstrap-is-not-a-board-post"; payload = Bootstrap} in
  let queue = Keeper_event_queue.enqueue
      (Keeper_event_queue.enqueue Keeper_event_queue.empty board) bootstrap in
  let state = Keeper_event_queue_state.with_pending queue
      (Keeper_event_queue_state.with_revision 7L Keeper_event_queue_state.empty) in
  let selections = Keeper_event_queue_state.pending_selections state in
  let value = match Origin.from_admission (Origin.Admitted selections) ~turn_ref with
    | Ok value -> value | Error reason -> fail reason in
  (match value.source with
   | Origin.Admitted_sources sources ->
     check int "both actual selections retained" 2 (List.length sources);
     List.iter (fun (selection : Keeper_event_queue_state.pending_selection) ->
       let snapshot_ref = Keeper_event_queue_state.source_snapshot_ref selection.source in
       let source = List.find (fun (source : Origin.admitted_source) -> source.snapshot_ref = snapshot_ref) sources in
       check int64 "durable admission revision" selection.admitted_revision source.admitted_revision;
       check (option string) "only Board source owns Board witness"
         (if selection.source.post_id = board.post_id then Some board.post_id else None) source.board_post_id)
       selections
   | Direct_operation _ | No_admitted_source -> fail "actual source batch disappeared");
  List.iter (fun admission -> match Origin.from_admission admission ~turn_ref with
    | Ok value -> check yojson "absence is explicit, no invented turn"
        (Origin.to_yojson Origin.unavailable) (Origin.to_yojson value)
    | Error reason -> fail reason) [Origin.Unavailable; Origin.Admitted []];
  let operation_id = match Keeper_operation_id.of_string "admitted-direct" with
    | Ok value -> value | Error reason -> fail reason in
  match Origin.from_admission (Origin.Direct_request operation_id) ~turn_ref with
  | Ok value -> check yojson "direct operation comes from admission"
      (Origin.to_yojson (Origin.direct_operation ~operation_id ~turn_ref)) (Origin.to_yojson value)
  | Error reason -> fail reason
;;

let sample_rule =
  { Q.id = "rule-1"
  ; keeper_name = "keeper"
  ; tool_name = "external-effect"
  ; request_fingerprint = "abcdef1234567890"
  ; created_at = 1780587600.0
  ; created_by = Some "operator"
  ; source_approval_id = Some "approval-1"
  ; expires_at = None
  }
;;

(* ── what the box refused ────────────────────────────────────────────── *)

let refusal_testable =
  testable
    (fun fmt (r : Q.observed_refusal) ->
      Format.pp_print_string fmt (Yojson.Safe.to_string (Q.observed_refusal_to_yojson r)))
    ( = )
;;

(* Every refusal kind the shim can name comes back as itself after the row
   is written and read, so the judge reads the kind the gate saw. *)
let test_observed_refusal_json_round_trips () =
  List.iter
    (fun refusal_kind ->
      List.iter
        (fun status ->
          let refusal =
            Q.observed_refusal
              ~max_stderr_bytes:4096
              ~refusal_kind
              ~status
              ~stderr:"masc-exec-shim: Failure(\"box setup refused by unknown rule: \")"
          in
          check (result refusal_testable string) "round trip" (Ok refusal)
            (Q.observed_refusal_of_yojson (Q.observed_refusal_to_yojson refusal)))
        [ Q.Observed_exit 127; Q.Observed_signal 15; Q.Observed_stopped 19 ])
    Q.observed_refusal_kinds;
  List.iter
    (fun kind ->
      check bool (Q.observed_refusal_kind_to_string kind) true
        (Q.observed_refusal_kind_of_string (Q.observed_refusal_kind_to_string kind)
         = Some kind))
    Q.observed_refusal_kinds
;;

(* The tail is kept, the cut lands on a character boundary, and the bytes
   dropped are counted rather than marked inside the text. *)
let test_observed_stderr_is_bounded_to_its_tail () =
  let whole = Q.observed_refusal ~max_stderr_bytes:64 ~refusal_kind:Q.Unattributed ~status:(Q.Observed_exit 1) ~stderr:"short" in
  check string "under the bound, untouched" "short" whole.observed_stderr;
  check int "nothing dropped" 0 whole.observed_stderr_omitted_bytes;
  let long = String.make 100 'a' ^ "tail" in
  let cut = Q.observed_refusal ~max_stderr_bytes:8 ~refusal_kind:Q.Unattributed ~status:(Q.Observed_exit 1) ~stderr:long in
  check string "the last bytes survive" "aaaatail" cut.observed_stderr;
  check int "the dropped count is the prefix length" 96 cut.observed_stderr_omitted_bytes;
  (* "가" is three bytes; a bound landing inside it moves forward to the
     next character rather than splitting it. *)
  let korean = "x가나" in
  let boundary = Q.observed_refusal ~max_stderr_bytes:4 ~refusal_kind:Q.Unattributed ~status:(Q.Observed_exit 1) ~stderr:korean in
  check string "no split character" "나" boundary.observed_stderr;
  check int "the partial character counts as dropped" 4 boundary.observed_stderr_omitted_bytes;
  let none = Q.observed_refusal ~max_stderr_bytes:0 ~refusal_kind:Q.Unattributed ~status:(Q.Observed_exit 1) ~stderr:"abc" in
  check string "a zero bound keeps nothing" "" none.observed_stderr;
  check int "and drops everything" 3 none.observed_stderr_omitted_bytes
;;

(* The list is walked through a successor match, which compiles even when an
   arm ends the walk early. Every constructor is named here so the list is
   checked against the type, not against itself. *)
let test_observed_refusal_kinds_list_every_constructor () =
  let every_constructor =
    [ Q.Socket_rule_not_applied; Q.Write_rule_not_applied; Q.Setup_failed; Q.Unattributed ]
  in
  (* Adding a constructor makes this match non-exhaustive, which points here. *)
  List.iter
    (fun (kind : Q.observed_refusal_kind) ->
      match kind with
      | Q.Socket_rule_not_applied | Q.Write_rule_not_applied | Q.Setup_failed | Q.Unattributed ->
        check bool (Q.observed_refusal_kind_to_string kind ^ " is listed") true
          (List.mem kind Q.observed_refusal_kinds);
        check bool (Q.observed_refusal_kind_to_string kind ^ " round-trips") true
          (Q.observed_refusal_kind_of_string (Q.observed_refusal_kind_to_string kind)
           = Some kind))
    every_constructor;
  check int "one entry per constructor" (List.length every_constructor)
    (List.length Q.observed_refusal_kinds);
  check int "no kind listed twice" (List.length Q.observed_refusal_kinds)
    (List.length (List.sort_uniq compare Q.observed_refusal_kinds));
  check int "no two kinds share a tag" (List.length Q.observed_refusal_kinds)
    (List.length
       (List.sort_uniq String.compare
          (List.map Q.observed_refusal_kind_to_string Q.observed_refusal_kinds)))
;;

let test_observed_refusal_decoder_is_closed () =
  let rejects label json =
    match Q.observed_refusal_of_yojson json with
    | Ok _ -> failf "%s decoded" label
    | Error _ -> ()
  in
  let exit_1 = `Assoc [ "kind", `String "exit"; "code", `Int 1 ] in
  rejects "unknown status kind"
    (`Assoc
       [ "refusal_kind", `String "setup_failed"
       ; "status", `Assoc [ "kind", `String "crashed"; "code", `Int 1 ]
       ; "stderr", `String ""
       ; "stderr_omitted_bytes", `Int 0
       ]);
  rejects "missing stderr"
    (`Assoc
       [ "refusal_kind", `String "setup_failed"
       ; "status", exit_1
       ; "stderr_omitted_bytes", `Int 0
       ]);
  rejects "negative omitted"
    (`Assoc
       [ "refusal_kind", `String "setup_failed"
       ; "status", exit_1
       ; "stderr", `String ""
       ; "stderr_omitted_bytes", `Int (-1)
       ]);
  (* An unknown refusal kind is an error, never read as some default kind. *)
  rejects "unknown refusal kind"
    (`Assoc
       [ "refusal_kind", `String "socket_denied"
       ; "status", exit_1
       ; "stderr", `String ""
       ; "stderr_omitted_bytes", `Int 0
       ]);
  rejects "missing refusal kind"
    (`Assoc [ "status", exit_1; "stderr", `String ""; "stderr_omitted_bytes", `Int 0 ]);
  rejects "refusal kind not a string"
    (`Assoc
       [ "refusal_kind", `Null
       ; "status", exit_1
       ; "stderr", `String ""
       ; "stderr_omitted_bytes", `Int 0
       ]);
  rejects "not an object" (`String "exit 1")
;;

let test_advisory_judgment_round_trip () =
  List.iter
    (fun judgment ->
       let wire = Q.advisory_judgment_to_string judgment in
       check bool wire true (Q.advisory_judgment_of_string wire = Some judgment))
    [ Q.Approve; Q.Deny; Q.Require_human ];
  check (option reject) "unknown" None (Q.advisory_judgment_of_string "unknown")
;;

let test_summary_json_is_nonhierarchical () =
  let summary : Q.hitl_context_summary =
    { summary_version = 2
    ; generated_at = 1780587600.0
    ; model_run_id = "run-1"
    ; context_summary = "The exact action matches the active task."
    ; key_questions = [ "Is the target current?" ]
    ; judgment = Q.Approve
    ; rationale = "The visible evidence supports this exact request."
    }
  in
  let json = Q.hitl_context_summary_to_yojson summary in
  let member name = Yojson.Safe.Util.member name json in
  check yojson "judgment" (`String "approve") (member "judgment");
  check yojson "rationale" (`String summary.rationale) (member "rationale");
  check yojson "no numeric score" `Null (member "score");
  check yojson "no hierarchy" `Null (member "level");
  match
    Q.summary_status_of_yojson_with_error
      (Q.summary_status_to_yojson (Q.Summary_available summary))
  with
  | Error reason -> fail reason
  | Ok (Q.Summary_available parsed) ->
    check bool "judgment persisted" true (parsed.judgment = Q.Approve)
  | Ok (Q.Summary_not_requested | Q.Summary_pending | Q.Summary_failed _) ->
    fail "available summary did not round trip"
;;

let without_field field = function
  | `Assoc fields -> `Assoc (List.remove_assoc field fields)
  | json -> json
;;

let test_approval_rule_json_round_trip () =
  match Q.approval_rule_of_yojson (Q.approval_rule_to_yojson sample_rule) with
  | None -> fail "expected exact approval rule to parse"
  | Some parsed ->
    check string "id" sample_rule.id parsed.id;
    check string "fingerprint" sample_rule.request_fingerprint parsed.request_fingerprint
;;

let test_approval_rule_expiry_round_trip () =
  let rule = { sample_rule with Q.expires_at = Some 1780591200.0 } in
  let json = Q.approval_rule_to_yojson rule in
  check yojson "expires_at persisted" (`Float 1780591200.0)
    (Yojson.Safe.Util.member "expires_at" json);
  match Q.approval_rule_of_yojson json with
  | None -> fail "expected expiring approval rule to parse"
  | Some parsed ->
    check (option (float 0.0)) "expires_at round trip" rule.expires_at parsed.expires_at
;;

let test_approval_rule_without_expiry_round_trip () =
  let json = Q.approval_rule_to_yojson sample_rule in
  check yojson "expires_at serialized as null" `Null
    (Yojson.Safe.Util.member "expires_at" json);
  let legacy = without_field "expires_at" json in
  match Q.approval_rule_of_yojson legacy with
  | None -> fail "pre-expiry persisted rule must still parse"
  | Some parsed ->
    check (option (float 0.0)) "missing expires_at is no expiry" None parsed.expires_at
;;

let test_rule_parser_rejects_malformed_expiry () =
  let malformed =
    match Q.approval_rule_to_yojson sample_rule with
    | `Assoc fields ->
      `Assoc (("expires_at", `String "soon") :: List.remove_assoc "expires_at" fields)
    | json -> json
  in
  match Q.approval_rule_of_yojson_with_error malformed with
  | Ok _ -> fail "malformed expires_at must not silently become a permanent rule"
  | Error reason ->
    check string "failure names expires_at" "expires_at must be a number or null"
      reason
;;

let test_rule_expired_is_deterministic () =
  let expiring = { sample_rule with Q.expires_at = Some 1000.0 } in
  check bool "no expiry never expires" false (Q.rule_expired ~now:1e12 sample_rule);
  check bool "before expiry is active" false (Q.rule_expired ~now:999.0 expiring);
  check bool "expiry boundary is expired" true (Q.rule_expired ~now:1000.0 expiring);
  check bool "after expiry is expired" true (Q.rule_expired ~now:1000.5 expiring)
;;

let test_rule_parser_is_closed_and_explicit () =
  let valid = Q.approval_rule_to_yojson sample_rule in
  check
    (option reject)
    "missing identity"
    None
    (Q.approval_rule_of_yojson (without_field "keeper_name" valid));
  let extended =
    match valid with
    | `Assoc fields -> `Assoc (("classification", `String "legacy") :: fields)
    | json -> json
  in
  match Q.approval_rule_of_yojson_with_error extended with
  | Ok _ -> fail "unsupported persisted fields must require explicit re-approval"
  | Error reason ->
    check
      string
      "failure names unsupported field"
      "approval rule contains unsupported field classification; explicit re-approval is required"
      reason
;;

let test_rule_parser_rejects_duplicate_fields () =
  let duplicated =
    match Q.approval_rule_to_yojson sample_rule with
    | `Assoc fields -> `Assoc (("keeper_name", `String "other") :: fields)
    | json -> json
  in
  match Q.approval_rule_of_yojson_with_error duplicated with
  | Ok _ -> fail "duplicate persisted fields must require explicit re-approval"
  | Error reason ->
    check
      string
      "failure names duplicate field"
      "approval rule contains duplicate field keeper_name; explicit re-approval is required"
      reason
;;

let test_summary_failed_has_no_retryable () =
  let failed = Q.Summary_failed { reason = "provider down" } in
  (match Q.summary_status_to_yojson failed with
   | `Assoc fields ->
     check
       (list string)
       "serialized fields"
       [ "status"; "reason" ]
       (List.map fst fields)
   | _ -> fail "Summary_failed must serialize as an object");
  let decode json = Q.summary_status_of_yojson_with_error json in
  (match
     decode (`Assoc [ "status", `String "failed"; "reason", `String "provider down" ])
   with
   | Ok status -> check bool "modern decode" true (status = failed)
   | Error e -> fail e);
  List.iter
    (fun retryable ->
       match
         decode
           (`Assoc
               [ "status", `String "failed"
               ; "reason", `String "provider down"
               ; "retryable", retryable
               ])
       with
       | Ok _ -> fail "removed retryable field must reject"
       | Error reason ->
         check
           string
           "removed field is explicit"
           "summary_status contains unsupported field retryable"
           reason)
    [ `Bool true; `String "yes" ]
;;

let test_approval_queue_phase_round_trip () =
  List.iter
    (fun phase ->
       let tag = Q.approval_queue_phase_to_string phase in
       check
         (option (testable (fun ppf p -> Format.pp_print_string ppf (Q.approval_queue_phase_to_string p)) ( = )))
         "of_string"
         (Some phase)
         (Q.approval_queue_phase_of_string tag);
       let json = Q.approval_queue_phase_to_yojson phase in
       check
         (testable (fun ppf j -> Format.pp_print_string ppf (Yojson.Safe.to_string j)) ( = ))
         "to_yojson is string"
         (`String tag)
         json;
       match Q.approval_queue_phase_of_yojson_with_error json with
       | Ok roundtrip ->
         check bool "round trip equality" true (roundtrip = phase)
       | Error err -> fail ("round trip failed: " ^ err))
    Q.approval_queue_phases
;;

let test_approval_queue_phase_decoder_is_closed () =
  check
    (option (testable (fun ppf p -> Format.pp_print_string ppf (Q.approval_queue_phase_to_string p)) ( = )))
    "unknown string gives None"
    None
    (Q.approval_queue_phase_of_string "unknown");
  (match Q.approval_queue_phase_of_yojson_with_error (`String "not_a_phase") with
   | Ok _ -> fail "unknown string tag must reject"
   | Error _ -> ());
  match Q.approval_queue_phase_of_yojson_with_error (`Int 123) with
  | Ok _ -> fail "non-string must reject"
  | Error _ -> ()
;;

module L = Keeper_approval_lifecycle

let lifecycle_phase =
  testable
    (fun ppf phase -> Format.pp_print_string ppf (L.approval_lifecycle_phase_to_label phase))
    ( = )
;;

(* The persisted labels, spelled out: the chat store journals one row per
   phase under these bytes, so a rename here is a wire change. *)
let pinned_lifecycle_labels =
  [ L.Approval_requested, "requested"
  ; L.Approval_resolved_approved, "resolved_approved"
  ; L.Approval_resolved_rejected, "resolved_rejected"
  ; L.Approval_replay_applied, "replay_applied"
  ; L.Approval_replay_applied_with_warning, "replay_applied_with_warning"
  ; L.Approval_replay_failed, "replay_failed"
  ; L.Approval_replay_indeterminate, "replay_indeterminate"
  ; L.Approval_continuation_recorded, "continuation_recorded"
  ; L.Approval_continuation_failed, "continuation_failed"
  ]
;;

let test_approval_lifecycle_labels_are_pinned () =
  check
    (list lifecycle_phase)
    "every phase once, in declaration order"
    (List.map fst pinned_lifecycle_labels)
    L.approval_lifecycle_phases;
  List.iter
    (fun (phase, label) ->
       check string "to_label" label (L.approval_lifecycle_phase_to_label phase);
       check
         (option lifecycle_phase)
         "of_label"
         (Some phase)
         (L.approval_lifecycle_phase_of_label label))
    pinned_lifecycle_labels
;;

let test_approval_lifecycle_decoder_is_closed () =
  List.iter
    (fun label ->
       check
         (option lifecycle_phase)
         (Printf.sprintf "%S is not a phase" label)
         None
         (L.approval_lifecycle_phase_of_label label))
    [ ""; "unknown"; "Requested"; "approval_requested"; "requested "; "queued" ]
;;

let test_phase_of_summary_attempt () =
  let available_summary judgment =
    Q.Summary_available
      { summary_version = 1
      ; generated_at = 100.0
      ; model_run_id = "run-1"
      ; context_summary = "test summary"
      ; key_questions = []
      ; judgment
      ; rationale = "test rationale"
      }
  in
  let pre_worker_unavailable code =
    Q.Summary_attempt_pre_worker_unavailable
      { reason_code = code
      ; operator_detail = "unavailable"
      }
  in
  let phase_unbound = Q.phase_of_summary_attempt ~exact_attempt:Q.Exact_unbound in
  (* Identity unbound -> blocked *)
  check bool "identity_unbound -> blocked" true
    (phase_unbound
       ~disposition:Q.Summary_attempt_identity_unbound
       ~summary_status:Q.Summary_not_requested
     = Q.Phase_blocked);
  (* Persistence uncertain -> blocked *)
  check bool "persistence_uncertain -> blocked" true
    (phase_unbound
       ~disposition:Q.Summary_attempt_persistence_uncertain
       ~summary_status:Q.Summary_pending
     = Q.Phase_blocked);
  (* Pre-worker unavailable (start_reserved) -> blocked *)
  check bool "start_reserved -> blocked" true
    (phase_unbound
       ~disposition:(pre_worker_unavailable Q.Summary_pre_worker_start_reserved)
       ~summary_status:Q.Summary_pending
     = Q.Phase_blocked);
  (* Pre-worker unavailable (auto_judge_unavailable) -> blocked *)
  check bool "auto_judge_unavailable -> blocked" true
    (phase_unbound
       ~disposition:(pre_worker_unavailable Q.Summary_pre_worker_auto_judge_unavailable)
       ~summary_status:Q.Summary_not_requested
     = Q.Phase_blocked);
  (* Summary failed -> blocked *)
  check bool "summary_failed -> blocked" true
    (phase_unbound
       ~disposition:Q.Summary_attempt_ready
       ~summary_status:(Q.Summary_failed { reason = "model error" })
     = Q.Phase_blocked);
  (* Require human -> human_required *)
  check bool "require_human -> human_required" true
    (phase_unbound
       ~disposition:Q.Summary_attempt_settled
       ~summary_status:(available_summary Q.Require_human)
     = Q.Phase_human_required);
  (* In flight -> judging *)
  check bool "in_flight -> judging" true
    (phase_unbound
       ~disposition:Q.Summary_attempt_in_flight
       ~summary_status:Q.Summary_not_requested
     = Q.Phase_judging);
  (* Summary pending -> judging *)
  check bool "summary_pending -> judging" true
    (phase_unbound
       ~disposition:Q.Summary_attempt_ready
       ~summary_status:Q.Summary_pending
     = Q.Phase_judging);
  (* Settled + Approve -> judging *)
  check bool "settled + approve -> judging" true
    (phase_unbound
       ~disposition:Q.Summary_attempt_settled
       ~summary_status:(available_summary Q.Approve)
     = Q.Phase_judging);
  (* Settled + Deny -> judging *)
  check bool "settled + deny -> judging" true
    (phase_unbound
       ~disposition:Q.Summary_attempt_settled
       ~summary_status:(available_summary Q.Deny)
     = Q.Phase_judging);
  (* Ready + not_requested -> queued *)
  check bool "ready + not_requested -> queued" true
    (phase_unbound
       ~disposition:Q.Summary_attempt_ready
       ~summary_status:Q.Summary_not_requested
     = Q.Phase_queued);
  (* In flight and pending: the bound identity says whether a call is in flight *)
  let phase_bound status =
    Q.phase_of_summary_attempt
      ~disposition:Q.Summary_attempt_in_flight
      ~exact_attempt:
        (Q.Exact_bound
           (Q.exact_attempt_binding_with_status
              (Q.make_exact_attempt_binding
                 ~approval_id:"approval-1"
                 ~input_hash:"input-1"
                 ~sequence:1
                 ~slot_id:"slot-1"
                 ~call_id:"call-1"
                 ~plan_fingerprint:"plan-1"
                 ~request_body_sha256:"body-1"
                 ())
              status))
      ~summary_status:Q.Summary_pending
  in
  check bool "in_flight + bound call -> judging" true
    (phase_bound Q.Exact_dispatch_uncertain = Q.Phase_judging);
  check bool "in_flight + released call -> blocked" true
    (phase_bound Q.Exact_released_before_dispatch = Q.Phase_blocked)
;;

let () =
  run
    "Keeper_approval_queue_rules_types"
    [ ( "approval origin"
      , [ test_case "logical identity survives physical turns" `Quick test_origin_identity_ignores_physical_turns
        ; test_case "admitted source sets are canonical" `Quick test_origin_source_sets_are_canonical
        ; test_case "actual admission owns origin coordinates" `Quick test_origin_admission_uses_actual_source_envelopes
        ; test_case "strict origin JSON retains witness" `Quick test_origin_json_is_closed_and_retains_original_witness
        ] )
    ; ( "judgment"
      , [ test_case "typed judgment round trip" `Quick test_advisory_judgment_round_trip
        ; test_case "summary has no hierarchy" `Quick test_summary_json_is_nonhierarchical
        ] )
    ; ( "summary status"
      , [ test_case
            "retryable is rejected by the current contract"
            `Quick
            test_summary_failed_has_no_retryable
        ] )
    ; ( "exact rule"
      , [ test_case "JSON round trip" `Quick test_approval_rule_json_round_trip
        ; test_case "expiry JSON round trip" `Quick test_approval_rule_expiry_round_trip
        ; test_case
            "missing expiry parses as no expiry"
            `Quick
            test_approval_rule_without_expiry_round_trip
        ; test_case
            "malformed expiry rejected"
            `Quick
            test_rule_parser_rejects_malformed_expiry
        ; test_case "expiry check is deterministic" `Quick test_rule_expired_is_deterministic
        ; test_case "closed explicit parser" `Quick test_rule_parser_is_closed_and_explicit
        ; test_case
            "duplicate fields rejected"
            `Quick
            test_rule_parser_rejects_duplicate_fields
        ] )
    ; ( "observed refusal"
      , [ test_case "JSON round trip" `Quick test_observed_refusal_json_round_trips
        ; test_case "stderr is bounded to its tail" `Quick test_observed_stderr_is_bounded_to_its_tail
        ; test_case "refusal kinds list every constructor" `Quick
            test_observed_refusal_kinds_list_every_constructor
        ; test_case "decoder is closed" `Quick test_observed_refusal_decoder_is_closed
        ] )
    ; ( "phase"
      , [ test_case "round trip" `Quick test_approval_queue_phase_round_trip
        ; test_case "decoder is closed" `Quick test_approval_queue_phase_decoder_is_closed
        ; test_case "phase derivation from the summary attempt" `Quick
            test_phase_of_summary_attempt
        ] )
    ; ( "approval lifecycle phase"
      , [ test_case "labels are pinned and round trip" `Quick
            test_approval_lifecycle_labels_are_pinned
        ; test_case "decoder is closed" `Quick test_approval_lifecycle_decoder_is_closed
        ] )
    ]
;;
