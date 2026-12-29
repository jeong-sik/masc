(* The label an auto-judge resume failure travels under.

   [auto_judge_resume_failure_code_to_string] is the only exported way into
   two closed variants -- six resume codes, and the ten completion rejections
   one of them carries -- and no case named a single constructor of either.
   The mapping underneath is ten arms of copy-paste from
   [Keeper_approval_queue.Exact_attempt_*], which is where two arms end up
   sharing a label and an operator reads someone else's reason.

   Two things are pinned. Each label is spelled out, because the string is what
   leaves the process and a rename is a contract change rather than a
   refactor. And all fifteen are checked distinct, which is the half that
   survives someone updating an expectation to match a collision. *)

open Alcotest
module Gate = Masc.Keeper_gate

let rejections =
  [ Gate.Completion_not_found
  ; Gate.Completion_key_mismatch
  ; Gate.Completion_invalid_identity
  ; Gate.Completion_summary_not_pending
  ; Gate.Completion_unbound_state
  ; Gate.Completion_disposition_conflict
  ; Gate.Completion_identity_conflict
  ; Gate.Completion_status_conflict
  ; Gate.Completion_provenance_mismatch
  ; Gate.Completion_content_conflict
  ]

let plain_codes =
  [ Gate.Resume_worker_start_failed
  ; Gate.Resume_identity_unbound
  ; Gate.Resume_completion_persistence_uncertain
  ; Gate.Resume_judgment_resolution_failed
  ; Gate.Resume_exact_state_not_completed
  ]

let label code = Gate.auto_judge_resume_failure_code_to_string code

(* All fifteen labels must stay distinct so two arms never collapse onto one
   reason. *)
let test_no_two_codes_share_a_label () =
  let labels =
    List.map label plain_codes
    @ List.map
        (fun rejection -> label (Gate.Resume_completion_rejected rejection))
        rejections
  in
  let sorted = List.sort String.compare labels in
  let deduped = List.sort_uniq String.compare labels in
  check int "fifteen codes" 15 (List.length sorted);
  check (list string) "and fifteen distinct labels" sorted deduped

(* The prefix is the wire's own reading: a resume failure that a completion
   rejected is one code with a reason inside it, not fifteen flat names. A
   consumer splitting on the colon reads the reason; one that does not still
   reads a code it can compare. *)
let test_a_rejection_label_is_prefixed_by_its_code () =
  List.iter
    (fun rejection ->
      let text = label (Gate.Resume_completion_rejected rejection) in
      check bool
        (text ^ " starts with completion_rejected:")
        true
        (String.length text > String.length "completion_rejected:"
         && String.equal
              (String.sub text 0 (String.length "completion_rejected:"))
              "completion_rejected:"))
    rejections

let () =
  run "keeper_gate_auto_judge_labels"
    [ ( "labels"
      , [ test_case "no two codes share a label" `Quick
            test_no_two_codes_share_a_label
        ; test_case "a rejection label is prefixed by its code" `Quick
            test_a_rejection_label_is_prefixed_by_its_code
        ] )
    ]
