open Test_verification_fixture

module V = Masc.Verification

module W = Workspace_core
module VP = Masc.Verification_protocol
module CA = Masc.Completion_authority_agent

let test_verdict_event_preserves_typed_authority () =
  let event =
    VP.For_testing.verdict_event_json
      ~authority:(Masc_domain.System_llm_agent { agent_run_id = "agent_core-agent-run-7" })
      ~task_id:"task-001"
      ~verification_id:"vrf-001"
      ~verdict:Masc_domain.Verdict_approved
      ~notes:"reviewed evidence"
      ~timestamp:1234.5
  in
  let open Yojson.Safe.Util in
  Alcotest.(check string)
    "event type"
    "masc/verification/verdict"
    (event |> member "type" |> to_string);
  Alcotest.(check string)
    "authority kind"
    "system_llm_agent"
    (event |> member "authority_kind" |> to_string);
  Alcotest.(check string)
    "authority actor"
    "agent_core-agent-run-7"
    (event |> member "authority_actor" |> to_string);
  Alcotest.(check bool)
    "event does not expose verifier role"
    false
    (match event with
     | `Assoc fields -> List.mem_assoc "verifier" fields
     | _ -> Alcotest.fail "verdict event must be an object")

(* Re-submitting one task posted the same 'Verify: <title>' each time
   (audit-adversarial-20260912 R10: 55 titles with three or more posts). The
   title carries the verification id, so two requests for one task are two
   posts a reader can tell apart. *)
let test_verify_title_names_the_verification () =
  with_eio_temp_dir (fun base_path ->
    with_prepared_board ~base_path @@ fun () ->
    let config = W.default_config base_path in
    ignore (W.init config ~agent_name:None);
    ignore
      (Masc_test_deps.add_task config ~title:"Ship the thing" ~priority:1 ~description:"");
    let task =
      match (W.read_backlog config).tasks with
      | [ task ] -> task
      | tasks ->
        Alcotest.failf "expected one task, got %d" (List.length tasks)
    in
    Masc.Board_dispatch.reset_for_test ();
    let verification_id = "vrf-r10-title" in
    VP.notify_submit_for_verification ~config ~task ~assignee:"omega"
      ~verification_id
      ~claim:(Masc_domain.Completion_evidence { evidence_refs = [] });
    let titles =
      Masc.Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~hearth:"verification" ~limit:200 ()
      |> List.filter_map (fun (post : Masc.Board.post) ->
        match post.meta_json with
        | Some (`Assoc fields)
          when List.assoc_opt "verification_id" fields
               = Some (`String verification_id) ->
          Some post.title
        | Some _ | None -> None)
    in
    Alcotest.(check (list string))
      "the title names the task and the request"
      [ "Verify: Ship the thing [vrf-r10-title]" ]
      titles)
;;

let test_rejected_verdict_event_preserves_wire_type () =
  let event =
    VP.For_testing.verdict_event_json
      ~authority:(Masc_domain.System_llm_agent { agent_run_id = "agent_core-agent-run-8" })
      ~task_id:"task-002"
      ~verification_id:"vrf-002"
      ~verdict:(Masc_domain.Verdict_rejected { reason = "insufficient evidence"; flaws = None })
      ~notes:""
      ~timestamp:1234.5
  in
  let open Yojson.Safe.Util in
  Alcotest.(check string)
    "rejected event type"
    "masc/verification/rejected"
    (event |> member "type" |> to_string);
  Alcotest.(check string)
    "rejected reason"
    "insufficient evidence"
    (event |> member "reason" |> to_string)

(* --- Criterion tests --- *)

let test_criterion_roundtrip () =
  let criteria = [ "output should be helpful"; "artifact exists" ] in
  List.iter (fun c ->
    let json = V.criterion_to_yojson c in
    match V.criterion_of_yojson json with
    | Ok result ->
        Alcotest.(check bool) "criterion roundtrip" true
          (V.equal_criterion c result)
    | Error e -> Alcotest.fail e
  ) criteria

let test_criterion_of_yojson_errors () =
  let bad_cases = [
    (`String "", "blank");
    (`String "  ", "whitespace");
    (`Assoc [], "object");
    (`Null, "null");
  ] in
  List.iter (fun (json, label) ->
    match V.criterion_of_yojson json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (Printf.sprintf "%s should fail" label)
  ) bad_cases

let valid_request_json =
  `Assoc
    [ "id", `String "vrf-1"
    ; "task_id", `String "task-1"
    ; "output", `Assoc [ "evidence_refs", `List [ `String "note:done" ] ]
    ; "criteria", `List [ `String "done" ]
    ; "worker", `String "worker-1"
    ; "created_at", `Float 1234.5
    ]

let test_request_of_yojson_is_strict () =
  let expect_error label json =
    match V.request_of_yojson json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (label ^ " must be rejected")
  in
  expect_error "missing output"
    (`Assoc
      [ "id", `String "vrf-1"
      ; "task_id", `String "task-1"
      ; "criteria", `List []
      ; "worker", `String "worker-1"
      ; "created_at", `Float 1234.5
      ]);
  expect_error "missing criteria"
    (`Assoc
      [ "id", `String "vrf-1"
      ; "task_id", `String "task-1"
      ; "output", `Null
      ; "worker", `String "worker-1"
      ; "created_at", `Float 1234.5
      ]);
  expect_error "malformed criterion"
    (`Assoc
      [ "id", `String "vrf-1"
      ; "task_id", `String "task-1"
      ; "output", `Null
      ; "criteria", `List [ `String "" ]
      ; "worker", `String "worker-1"
      ; "created_at", `Float 1234.5
      ]);
  expect_error "missing created_at"
    (`Assoc
      [ "id", `String "vrf-1"
      ; "task_id", `String "task-1"
      ; "output", `Null
      ; "criteria", `List []
      ; "worker", `String "worker-1"
      ]);
  expect_error "blank worker"
    (`Assoc
      [ "id", `String "vrf-1"
      ; "task_id", `String "task-1"
      ; "output", `Null
      ; "criteria", `List []
      ; "worker", `String "   "
      ; "created_at", `Float 1234.5
      ]);
  match V.request_of_yojson valid_request_json with
  | Ok request ->
    Alcotest.(check string) "strict parser preserves request id" "vrf-1" request.id
  | Error detail -> Alcotest.fail detail

(* --- ID generation property test (#7544) --- *)

module StringSet = Set.Make (String)

let test_generate_id_prefix () =
  let id = V.generate_id () in
  Alcotest.(check bool) "vrf- prefix" true
    (String.length id > 4 && String.sub id 0 4 = "vrf-")

let test_generate_id_no_collisions () =
  (* 10000 consecutive ids must be unique — the old Hashtbl.hash-based
     generator collided within the same millisecond. *)
  let n = 10_000 in
  let seen = ref StringSet.empty in
  for _ = 1 to n do
    let id = V.generate_id () in
    seen := StringSet.add id !seen
  done;
  Alcotest.(check int) "all 10k ids unique" n (StringSet.cardinal !seen)

(* [tool_task_completion_review.ml] says of [verification_evidence_fields]:
   "Shares the derived [verification_evidence_to_yojson] so the serialization
   tested by the roundtrip is the one production emits."

   There was no such roundtrip. The type reaches the verification request
   output, the Board meta and SSE through [verification_evidence_fields], so its
   wire shape is a contract with readers outside this repo's control, and
   nothing pinned it.

   Both expectations below are literals. Encoding with the function under test
   and comparing against itself would pass whatever the encoder became. *)

module CR = Masc.Task.Completion_review

let evidence_fixture : CR.verification_evidence =
  { required_artifacts = [ "artifact:spec.md"; "artifact:bench.json" ]
  ; submitted_evidence = [ "note:tsc passes"; "artifact:run.log" ]
  }

let evidence_wire : Yojson.Safe.t =
  `Assoc
    [ ( "required_artifacts"
      , `List [ `String "artifact:spec.md"; `String "artifact:bench.json" ] )
    ; ( "submitted_evidence"
      , `List [ `String "note:tsc passes"; `String "artifact:run.log" ] )
    ]

let test_verification_evidence_roundtrip () =
  Alcotest.(check string)
    "encodes to the stated wire shape"
    (Yojson.Safe.to_string evidence_wire)
    (Yojson.Safe.to_string (CR.verification_evidence_to_yojson evidence_fixture));
  match CR.verification_evidence_of_yojson evidence_wire with
  | Error detail -> Alcotest.failf "the stated wire shape must decode: %s" detail
  | Ok decoded ->
    Alcotest.(check (list string))
      "required_artifacts survives the trip"
      evidence_fixture.required_artifacts
      decoded.required_artifacts;
    Alcotest.(check (list string))
      "submitted_evidence survives the trip"
      evidence_fixture.submitted_evidence
      decoded.submitted_evidence

(* The half the comment is actually about: what production splices into the
   request, the Board meta and SSE is the encoder this roundtrip pins, not a
   second hand-built object beside it. *)
let test_verification_evidence_fields_are_the_encoded_object () =
  let fields = CR.verification_evidence_fields evidence_fixture in
  Alcotest.(check string)
    "the spliced fields are the encoded object"
    (Yojson.Safe.to_string evidence_wire)
    (Yojson.Safe.to_string (`Assoc fields))

(* An absent list is not an empty one: a reader that sees no key cannot tell
   "nothing was required" from "the producer did not say". *)
let test_verification_evidence_decode_requires_both_keys () =
  List.iter
    (fun (label, json) ->
       match CR.verification_evidence_of_yojson json with
       | Ok _ -> Alcotest.failf "%s must not decode" label
       | Error _ -> ())
    [ ("a missing submitted_evidence", `Assoc [ ("required_artifacts", `List []) ])
    ; ("a missing required_artifacts", `Assoc [ ("submitted_evidence", `List []) ])
    ; ("a non-object", `List [])
    ]

(* The request-to-question mapping. The request supplies the completion
   material; a stop never reaches this mapping, so a request shaped for one is
   a missing field rather than a question. *)
let request_with ~output =
  { V.id = "vrf-question"
  ; task_id = "task-question"
  ; output
  ; criteria = [ "the cancel record is written from the produced status" ]
  ; worker = "worker-1"
  ; created_at = 1234.5
  }
;;

let completion_output =
  `Assoc [ "required_artifacts", `List [ `String "note:done" ] ]
;;

(* An output with no completion material: nothing in a record stands in for
   [required_artifacts]. *)
let output_without_completion_material =
  `Assoc [ "task_title", `String "the upstream schema landed instead" ]
;;

let test_the_request_asks_the_completion_question () =
  match
    CA.For_testing.verdict_question_of_request
      (request_with ~output:completion_output)
  with
  | Error e -> Alcotest.fail ("completion question must be built: " ^ e)
  | Ok
      { Masc.Task.Anti_rationalization.completion_contract
      ; required_evidence
      ; evidence_posture
      ; few_shot_block
      ; confirmation
      } ->
    (* This function maps a request to a question and reads no store. The
       calibration block, the evidence posture and the confirmation are filled
       at the review site, where the snapshot, the ledger and the Task are
       opened; a value here would mean this mapping had grown a disk read. *)
    Alcotest.(check string)
      "the calibration block is not filled by the mapping" "" few_shot_block;
    Alcotest.(check bool)
      "the confirmation is not filled by the mapping" true (Option.is_none confirmation);
    Alcotest.(check bool)
      "the posture is the same placeholder, filled at the review site"
      true
      (evidence_posture = Masc.Task.Anti_rationalization.Note_only);
    Alcotest.(check (option (list string)))
      "the contract carries the request criteria"
      (Some [ "the cancel record is written from the produced status" ])
      completion_contract;
    Alcotest.(check (list string))
      "the required evidence is the request's required_artifacts"
      [ "note:done" ] required_evidence
;;

(* A record without the completion material is a missing field, not a
   question that happens to fit. *)
let test_a_record_without_completion_material_is_no_question () =
  let expect_error label output =
    match CA.For_testing.verdict_question_of_request (request_with ~output) with
    | Ok _ -> Alcotest.fail (label ^ " must not build a question")
    | Error _ -> ()
  in
  expect_error "an output without completion material" output_without_completion_material;
  expect_error "a non-object output" (`String "the upstream schema landed instead")
;;

let suites =
  [ ( "verification_evidence wire"
    , [ Alcotest.test_case "roundtrip" `Quick test_verification_evidence_roundtrip
      ; Alcotest.test_case "spliced fields are the encoded object" `Quick
        test_verification_evidence_fields_are_the_encoded_object
      ; Alcotest.test_case "decode requires both keys" `Quick
        test_verification_evidence_decode_requires_both_keys
      ] )
  ; ( "verdict question"
    , [ Alcotest.test_case "the request asks the completion question" `Quick
        test_the_request_asks_the_completion_question
      ; Alcotest.test_case "a record without completion material is no question" `Quick
        test_a_record_without_completion_material_is_no_question
      ] )
  ; ( "criterion"
    , [ Alcotest.test_case "roundtrip" `Quick test_criterion_roundtrip
      ; Alcotest.test_case "of_yojson errors" `Quick test_criterion_of_yojson_errors
      ; Alcotest.test_case "request parser is strict" `Quick
        test_request_of_yojson_is_strict
      ] )
  ; ( "id_generation"
    , [ Alcotest.test_case "vrf- prefix" `Quick test_generate_id_prefix
      ; Alcotest.test_case "10k ids collision-free" `Quick test_generate_id_no_collisions
      ] )
  ; ( "notifications"
    , [ Alcotest.test_case "verdict keeps typed authority" `Quick
        test_verdict_event_preserves_typed_authority
      ; Alcotest.test_case "rejected verdict keeps wire type" `Quick
        test_rejected_verdict_event_preserves_wire_type
      ; Alcotest.test_case "the Verify title names the verification" `Quick
        test_verify_title_names_the_verification
      ] )
  ]
