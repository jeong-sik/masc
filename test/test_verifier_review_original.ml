module AR = Masc.Task.Anti_rationalization
module V = Masc.Verifier_review_original

let sample_image : AR.evidence_image =
  { image_reference = "artifact:repos/masc/evidence/shot.png"
  ; image_sha256 = "abc123"
  ; image_bytes = 42
  ; image_media_type = "image/png"
  ; image_body_base64 = "aGVsbG8="
  }

let sample_request : AR.review_request =
  { task_title = "Repair checkout discovery"
  ; task_description = "Keep .git symlink boundaries"
  ; completion_notes = "Merged and verified"
  ; agent_name = "jazz-developer"
  ; task_id = "task-2500"
  ; evidence_refs = [ "note:merge commit 07e85f32"; "note:runner 39902404391" ]
  ; evidence_images = [ sample_image ]
  }

let sample_question : AR.verdict_question =
  { completion_contract = Some [ "dune build @check passes" ]
  ; required_evidence = [ "minimal build green" ]
  ; evidence_posture = AR.Usable_artifacts 1
  ; few_shot_block = ""; confirmation = None
  }

let sample_root : AR.lookup_root = AR.Producer_tree [ "repos/masc/lib"; "repos/masc/test" ]

let sample_schemas = [ "lookup_read"; "lookup_list" ]

let sample_lookup : V.lookup =
  { V.granted_root = sample_root
  ; granted_tools = sample_schemas
  ; question_digest = String.make 64 'a'
  ; authority_digest = String.make 64 'b'
  }

let successor_or_fail ~lookup parent =
  match V.successor ~lookup parent with
  | Ok child -> child
  | Error V.Question_changed -> failwith "successor refused the same question"
  | Error (V.Prompt_unavailable detail | V.Successor_unavailable detail) ->
    failwith ("successor failed: " ^ detail)

let make_original ~verification_id ~attempt =
  match
    V.prepare ~generator_runtime:(Some "captured-producer")
      ~verification_id
      ~attempt
      ~question:sample_question
      ~lookup:sample_lookup
      sample_request
  with
  | Ok original -> original
  | Error detail -> failwith ("prepare failed: " ^ detail)

let test_round_trip_preserves_lookup_and_image () =
  let original = make_original ~verification_id:"vrf-test" ~attempt:0 in
  let restored = match V.of_json (V.to_json original) with
    | Ok value -> value
    | Error detail -> failwith ("of_json failed: " ^ detail)
  in
  assert (V.generator_runtime restored = Some "captured-producer");
  assert (V.generator_runtime (successor_or_fail ~lookup:sample_lookup restored) = Some "captured-producer");
  (* both digests survive the round trip *)
  assert (String.equal (V.question_binding restored) sample_lookup.question_digest);
  assert (String.equal (V.authority_binding restored) sample_lookup.authority_digest);
  (* lookup grants survive the round trip *)
  (match V.lookup_root restored with
   | AR.Producer_tree paths -> assert (paths = [ "repos/masc/lib"; "repos/masc/test" ])
   | _ -> failwith "lookup_root did not survive round trip");
  assert (V.lookup_schemas restored = sample_schemas);
  (* evidence image survives the round trip byte-for-byte *)
  let req = V.review_request restored in
  (match req.evidence_images with
   | [ image ] ->
     assert (image.image_reference = sample_image.image_reference);
     assert (image.image_sha256 = sample_image.image_sha256);
     assert (image.image_bytes = sample_image.image_bytes);
     assert (image.image_media_type = sample_image.image_media_type);
     assert (image.image_body_base64 = sample_image.image_body_base64)
   | _ -> failwith "evidence image did not survive round trip");
  (* digest is stable across the round trip *)
  let d1 = match V.digest original with Ok d -> d | Error e -> failwith e in
  let d2 = match V.digest restored with Ok d -> d | Error e -> failwith e in
  assert (Agent_core_sha256.equal d1 d2)

let test_other_verification_original_is_rejected () =
  (* an original prepared for one verification must not apply to a different
     attempt: the identity lives in the value, so reusing its pieces under a
     different verification_id is a different original. *)
  let original = make_original ~verification_id:"vrf-aaaa" ~attempt:0 in
  let json = V.to_json original in
  (* re-tag the same bytes under a different verification_id *)
  let retagged = match json with
    | `Assoc fields ->
      `Assoc (List.map (fun (k, v) -> if k = "verification_id" then k, `String "vrf-bbbb" else k, v) fields)
    | _ -> failwith "unexpected json"
  in
  match V.of_json retagged with
  | Ok other ->
    (* parsing succeeds but the identity differs, so the digest differs and
       the value cannot be passed off as the first verification's original *)
    let d1 = match V.digest original with Ok d -> d | Error e -> failwith e in
    let d2 = match V.digest other with Ok d -> d | Error e -> failwith e in
    assert (not (Agent_core_sha256.equal d1 d2));
    assert (not (String.equal (V.verification_id other) (V.verification_id original)))
  | Error detail -> failwith ("of_json rejected retagged original: " ^ detail)

let test_round_trip_with_blank_notes () =
  (* the runtime can carry an empty completion_notes, so a stored original
     must read back the same blank string rather than reject it. *)
  let blank_request : AR.review_request = { sample_request with completion_notes = "" } in
  let original =
    match
      V.prepare ~generator_runtime:None
        ~verification_id:"vrf-blank"
        ~attempt:0
        ~question:sample_question
        ~lookup:sample_lookup
        blank_request
    with
    | Ok original -> original
    | Error detail -> failwith ("prepare with blank notes failed: " ^ detail)
  in
  match V.of_json (V.to_json original) with
  | Ok restored ->
    assert ((V.review_request restored).completion_notes = "")
  | Error detail -> failwith ("blank completion_notes must round trip: " ^ detail)

let flaw_list named =
  match
    Rejection_flaws.of_list
      (List.map (fun (id, description) -> { Rejection_flaws.id; description }) named)
  with
  | Ok flaws -> flaws
  | Error refusal -> failwith (Rejection_flaws.refusal_to_string refusal)

let original_with confirmation =
  match
    V.prepare ~generator_runtime:None
      ~verification_id:"vrf-confirm"
      ~attempt:0
      ~question:{ sample_question with confirmation }
      ~lookup:sample_lookup
      sample_request
  with
  | Ok original -> original
  | Error detail -> failwith ("prepare failed: " ^ detail)

let question_keys original =
  match V.to_json original with
  | `Assoc fields ->
    (match List.assoc_opt "question" fields with
     | Some (`Assoc question) -> List.sort String.compare (List.map fst question)
     | Some _ | None -> failwith "the original holds no question object")
  | _ -> failwith "unexpected json"

let with_question_field key value original =
  match V.to_json original with
  | `Assoc fields ->
    `Assoc
      (List.map
         (fun (name, field) ->
            match name, field with
            | "question", `Assoc question ->
              name, `Assoc ((key, value) :: List.remove_assoc key question)
            | _ -> name, field)
         fields)
  | _ -> failwith "unexpected json"

(* A review with earlier flaws to confirm asks the same question after a
   restart. One with nothing to confirm carries no confirmation field. *)
let test_the_confirmation_survives_the_round_trip () =
  let confirmation ~new_flaws =
    match
      Flaw_rejection_chain.confirmation_of
        ~baseline:(flaw_list [ "a", "fix a"; "b", "fix b" ])
        ~new_flaws
    with
    | Ok confirmation -> confirmation
    | Error detail -> failwith ("confirmation: " ^ detail)
  in
  let same (left : Flaw_rejection_chain.confirmation) (right : Flaw_rejection_chain.confirmation) =
    Rejection_flaws.equal left.baseline right.baseline
    && List.equal Rejection_flaws.equal_flaw left.new_flaws right.new_flaws
  in
  List.iter
    (fun confirmation ->
       let original = original_with (Some confirmation) in
       match V.of_json (V.to_json original) with
       | Error detail -> failwith ("of_json failed: " ^ detail)
       | Ok restored ->
         (match (V.question restored).confirmation with
          | Some restored -> assert (same confirmation restored)
          | None -> failwith "the confirmation did not survive the round trip"))
    [ confirmation ~new_flaws:[ { Rejection_flaws.id = "c"; description = "fix c" } ]
    ; confirmation ~new_flaws:[]
    ];
  let plain = original_with None in
  assert (question_keys plain
          = [ "completion_contract"; "evidence_posture"; "few_shot_block"; "required_evidence" ]);
  (match V.of_json (V.to_json plain) with
   | Ok restored -> assert (Option.is_none (V.question restored).confirmation)
   | Error detail -> failwith ("of_json failed: " ^ detail));
  let refused json = match V.of_json json with Ok _ -> false | Error _ -> true in
  let confirmation_json baseline new_flaws =
    `Assoc [ "baseline", `List baseline; "new_flaws", `List new_flaws ]
  in
  let flaw id = `Assoc [ "id", `String id; "description", `String ("fix " ^ id) ] in
  assert (refused (with_question_field "confirmation" `Null plain));
  assert (refused (with_question_field "confirmation" (confirmation_json [] []) plain));
  assert (refused (with_question_field "confirmation" (confirmation_json [ flaw "a" ] [ flaw "c"; flaw "c" ]) plain));
  assert (refused (with_question_field "confirmation" (confirmation_json [ flaw "a" ] [ flaw "a" ]) plain));
  assert (refused
            (with_question_field "confirmation"
               (`Assoc [ "baseline", `List [ flaw "a" ]; "new_flaws", `List []; "extra", `Null ])
               plain));
  assert (not (refused (with_question_field "confirmation" (confirmation_json [ flaw "a" ] []) plain)))

let test_unknown_field_rejected () =
  let original = make_original ~verification_id:"vrf-cccc" ~attempt:0 in
  let json = match V.to_json original with
    | `Assoc fields -> `Assoc (("extra", `String "x") :: fields)
    | _ -> failwith "unexpected json"
  in
  match V.of_json json with
  | Ok _ -> failwith "unknown field must be rejected"
  | Error _ -> ()

let test_missing_field_rejected () =
  let original = make_original ~verification_id:"vrf-dddd" ~attempt:0 in
  let json = match V.to_json original with
    | `Assoc fields -> `Assoc (List.filter (fun (k, _) -> k <> "lookup_schemas") fields)
    | _ -> failwith "unexpected json"
  in
  match V.of_json json with
  | Ok _ -> failwith "missing field must be rejected"
  | Error _ -> ()

let test_empty_lookup_schemas_rejected () =
  match
    V.prepare ~generator_runtime:None
      ~verification_id:"vrf-eeee"
      ~attempt:0
      ~question:sample_question
      ~lookup:{ sample_lookup with V.granted_tools = [] }
      sample_request
  with
  | Ok _ -> failwith "empty lookup_schemas must be rejected"
  | Error _ -> ()

let test_namespace_round_trip_and_strict_decode () =
  let recorded = { sample_lookup with V.granted_root = AR.Producer_evidence_only;
    granted_tools = ["masc_web_fetch"; "keeper_artifact_read"] } in
  let held = match V.prepare ~generator_runtime:None ~verification_id:"vrf-recorded"
      ~attempt:0 ~question:sample_question ~lookup:recorded sample_request with
    | Ok value -> value | Error detail -> failwith detail in
  (match V.of_json (V.to_json held) with
   | Ok value ->
     assert (V.lookup_root value = AR.Producer_evidence_only);
     assert (V.lookup_schemas value = recorded.granted_tools)
   | Error detail -> failwith detail);
  List.iter (fun tool ->
    let grant = { recorded with granted_tools = tool :: recorded.granted_tools } in
    assert (Result.is_error (V.prepare ~generator_runtime:None ~verification_id:"vrf-recorded"
      ~attempt:0 ~question:sample_question ~lookup:grant sample_request));
    let altered = match V.to_json held with
      | `Assoc fields ->
        `Assoc (("lookup_schemas", `List [`String tool]) :: List.remove_assoc "lookup_schemas" fields)
      | _ -> assert false in
    assert (Result.is_error (V.of_json altered))) ["tool_read_file"; "tool_search_files"];
  let original = match V.prepare ~generator_runtime:None
    ~verification_id:"vrf-namespace" ~attempt:0 ~question:sample_question
    ~lookup:{ sample_lookup with V.granted_root = AR.Producer_namespace {root="/owned/root"} }
    sample_request with
    | Ok value -> value | Error detail -> failwith detail in
  let json = V.to_json original in
  (match V.of_json json with
   | Ok value -> assert (V.lookup_root value = AR.Producer_namespace {root="/owned/root"})
   | Error detail -> failwith detail);
  List.iter (fun invalid ->
    let bad = match json with
      | `Assoc fields -> `Assoc (List.map (fun (key,value) ->
          key, if key="lookup_root" then invalid else value) fields)
      | _ -> assert false in
    match V.of_json bad with
    | Error _ -> () | Ok _ -> failwith "invalid namespace decoded")
    [`Assoc ["producer_evidence_only", `Bool false];
     `Assoc ["producer_evidence_only", `Bool true; "producer_namespace", `String "old"];
     `Assoc ["producer_namespace", `String ""];
     `Assoc ["producer_namespace", `String "/owned/root";"producer_tree", `List []];
     `Assoc ["producer_namespace", `String "/owned/root";"producer_namespace", `String "/other"]]

let test_digest_fields_are_strict () =
  let json = V.to_json (make_original ~verification_id:"vrf-digest" ~attempt:0) in
  List.iter (fun key ->
    let bad = match json with
      | `Assoc fields -> `Assoc (List.map (fun (name, value) ->
          name, if name = key then `String "not-a-digest" else value) fields)
      | _ -> failwith "unexpected json" in
    match V.of_json bad with
    | Ok _ -> failwith (key ^ " must be a canonical digest")
    | Error _ -> ())
    [ "question_binding"; "authority_binding" ];
  match V.prepare ~generator_runtime:None ~verification_id:"vrf-digest" ~attempt:0
    ~question:sample_question ~lookup:{ sample_lookup with V.question_digest = "short" }
    sample_request with
  | Ok _ -> failwith "a non-canonical question digest must be rejected"
  | Error _ -> ()

let test_successor_asks_the_parent_question_with_current_lookup () =
  let parent = make_original ~verification_id:"vrf-next" ~attempt:0 in
  let current : V.lookup =
    { V.granted_root = AR.Producer_namespace {root = "/current/root"}
    ; granted_tools = [ "lookup_read"; "lookup_grep"; "lookup_list" ]
    ; question_digest = V.question_binding parent
    ; authority_digest = String.make 64 'c'
    }
  in
  let child = successor_or_fail ~lookup:current parent in
  assert (V.attempt child = 1);
  (* the question and the captured producer runtime come from the parent *)
  assert (String.equal (V.verification_id child) (V.verification_id parent));
  assert (V.review_request child = V.review_request parent);
  assert (V.question child = V.question parent);
  assert (V.generator_runtime child = V.generator_runtime parent);
  assert (String.equal (V.question_binding child) (V.question_binding parent));
  (* the lookup grants, prompt and answer format are the current ones *)
  assert (String.equal (V.authority_binding child) current.authority_digest);
  assert (V.lookup_root child = current.granted_root);
  assert (V.lookup_schemas child = current.granted_tools);
  assert (String.equal (V.output_contract child) (V.canonical_output_contract ()));
  let expected_prompt =
    match V.system_prompt ~lookup_schemas:current.granted_tools ~question:(V.question parent)
      ~lookup_root:current.granted_root (V.review_request parent) with
    | Ok text -> text
    | Error detail -> failwith detail
  in
  assert (String.equal (V.system_prompt_text child) expected_prompt);
  assert (not (String.equal (V.system_prompt_text child) (V.system_prompt_text parent)));
  assert (V.is_successor_of ~parent child)

let test_successor_refuses_a_changed_question () =
  let parent = make_original ~verification_id:"vrf-moved" ~attempt:0 in
  match V.successor ~lookup:{ sample_lookup with V.question_digest = String.make 64 'd' } parent with
  | Error V.Question_changed -> ()
  | Error (V.Prompt_unavailable detail | V.Successor_unavailable detail) ->
    failwith ("a changed question must be Question_changed: " ^ detail)
  | Ok _ -> failwith "a changed question must not open the next attempt"

let test_is_successor_of_compares_only_the_question () =
  let parent = make_original ~verification_id:"vrf-link" ~attempt:0 in
  let child ?(question = sample_question) ?(generator_runtime = Some "captured-producer")
      ?(attempt = 1) lookup =
    match V.prepare ~generator_runtime ~verification_id:"vrf-link" ~attempt ~question ~lookup
      sample_request with
    | Ok value -> value
    | Error detail -> failwith detail
  in
  let regranted =
    { sample_lookup with V.granted_tools = [ "lookup_read" ]; authority_digest = String.make 64 'e' }
  in
  assert (V.is_successor_of ~parent (child regranted));
  assert (not (V.is_successor_of ~parent (child ~generator_runtime:(Some "another-producer") sample_lookup)));
  assert (not (V.is_successor_of ~parent (child ~attempt:2 sample_lookup)));
  assert (not (V.is_successor_of ~parent
    (child { sample_lookup with V.question_digest = String.make 64 'f' })));
  assert (not (V.is_successor_of ~parent
    (child ~question:{ sample_question with AR.required_evidence = [ "another proof" ] } sample_lookup)))

module Change = Masc.Verifier_review_authority_change

let test_authority_change_is_closed_and_strict () =
  let a = String.make 64 'a' and b = String.make 64 'b' in
  let retained_format = "earlier answer format" and current_format = "current answer format" in
  let retained_digest = Change.answer_format_digest retained_format
  and current_digest = Change.answer_format_digest current_format in
  let between current_authority current_format =
    match Change.between ~retained_authority:a ~current_authority ~retained_format ~current_format with
    | Ok change -> change
    | Error detail -> failwith ("between refused two digests: " ^ detail) in
  (* What moved, as (before, after) for the authority and the answer format. *)
  let values (p : Change.pair) = p.Change.before, p.Change.after in
  let moved = function
    | Change.Authority p -> Some (values p), None
    | Change.Output_contract p -> None, Some (values p)
    | Change.Both { authority; output_contract } -> Some (values authority), Some (values output_contract) in
  assert (between a retained_format = None);
  assert (Option.map moved (between b retained_format) = Some (Some (a, b), None));
  assert (Option.map moved (between a current_format)
          = Some (None, Some (retained_digest, current_digest)));
  assert (Option.map moved (between b current_format)
          = Some (Some (a, b), Some (retained_digest, current_digest)));
  (* Only digests name an authority. *)
  assert (Result.is_error (Change.between ~retained_authority:"not-a-digest" ~current_authority:b
    ~retained_format ~current_format));
  (* A change belongs to the original whose authority and answer format it
     moved away from. *)
  (match between b current_format with
   | Some change ->
     assert (Change.begins_at ~authority:a ~answer_format:retained_format change);
     assert (not (Change.begins_at ~authority:b ~answer_format:retained_format change));
     assert (not (Change.begins_at ~authority:a ~answer_format:current_format change))
   | None -> failwith "the authority and the answer format both moved");
  (* The round trip passes only because both pairs hold SHA-256 digests: the
     evidence keeps the digests of the two answer formats, not their text. *)
  List.iter (fun change -> assert (Change.of_json (Change.to_json change) = Ok change))
    (List.filter_map Fun.id
       [ between b retained_format; between a current_format; between b current_format ]);
  let rejected json = match Change.of_json json with Ok _ -> false | Error _ -> true in
  let pair before after = `Assoc [ "before", `String before; "after", `String after ] in
  let moved = pair (String.make 64 'a') (String.make 64 'b') in
  let fields = [ "schema", `String Change.schema; "authority", moved; "output_contract", `Null ] in
  assert (not (rejected (`Assoc fields)));
  (* An unmoved pair is not evidence, and a change must name something. *)
  assert (rejected (`Assoc [ "schema", `String Change.schema
    ; "authority", pair (String.make 64 'a') (String.make 64 'a'); "output_contract", `Null ]));
  assert (rejected (`Assoc [ "schema", `String Change.schema; "authority", `Null; "output_contract", `Null ]));
  (* Both pairs hold digests; answer format text is not evidence. *)
  assert (rejected (`Assoc [ "schema", `String Change.schema
    ; "authority", pair "not-a-digest" (String.make 64 'b'); "output_contract", `Null ]));
  assert (rejected (`Assoc [ "schema", `String Change.schema
    ; "authority", `Null; "output_contract", pair retained_format current_format ]));
  (* The key sets are exact at both levels, and the schema is this one. *)
  assert (rejected (`Assoc (("evaluator_runtime", `String "rt-a") :: fields)));
  assert (rejected (`Assoc (List.remove_assoc "output_contract" fields)));
  assert (rejected (`Assoc (fields @ [ "authority", `Null ])));
  assert (rejected (`Assoc [ "schema", `String Change.schema
    ; "authority", `Assoc [ "before", `String (String.make 64 'a'); "after", `String (String.make 64 'b')
      ; "result", `Null ]
    ; "output_contract", `Null ]));
  assert (rejected (`Assoc (("schema", `String "verifier_review_authority_change/v0")
    :: List.remove_assoc "schema" fields)))

let () =
  test_authority_change_is_closed_and_strict ();
  test_digest_fields_are_strict ();
  test_successor_asks_the_parent_question_with_current_lookup ();
  test_successor_refuses_a_changed_question ();
  test_is_successor_of_compares_only_the_question ();
  test_namespace_round_trip_and_strict_decode ();
  test_round_trip_preserves_lookup_and_image ();
  test_round_trip_with_blank_notes ();
  test_the_confirmation_survives_the_round_trip ();
  test_other_verification_original_is_rejected ();
  test_unknown_field_rejected ();
  test_missing_field_rejected ();
  test_empty_lookup_schemas_rejected ();
  print_endline "test_verifier_review_original: all tests passed"
