open Test_keeper_memory_write_fixture

module Runtime = Masc.Keeper_tool_memory_runtime
module Current = Masc.Keeper_memory_os_current
module Render = Masc.Keeper_memory_os_render

let make_derived_args ~content ~rule_id ~premise_ids =
  `Assoc
    [ "content", `String content
    ; "rule_id", `String rule_id
    ; "premise_ids", `List (List.map (fun premise_id -> `String premise_id) premise_ids)
    ]
;;

let error_label = Runtime.memory_write_error_kind_to_string

let assert_invalid ~expected = function
  | Runtime.Memory_write_invalid { error_kind; _ } ->
    Alcotest.(check string) "error kind" expected (error_label error_kind)
  | Runtime.Memory_write_ok _ ->
    Alcotest.failf "expected invalid memory write: %s" expected
;;

let assert_ok ~body = function
  | Runtime.Memory_write_ok valid ->
    Alcotest.(check string) "body" body valid.body
  | Runtime.Memory_write_invalid { error_kind; _ } ->
    Alcotest.failf "unexpected validation error: %s" (error_label error_kind)
;;

let string_list_field key json =
  match json_field key json with
  | `List values ->
    List.map
      (function
        | `String value -> value
        | _ -> Alcotest.failf "expected string list field: %s" key)
      values
  | _ -> Alcotest.failf "expected list field: %s" key
;;

(* A Board reference names where an observation was read. It is an observation
   source, so it cannot ride a derivation or a source-bound claim, and a comment
   needs its post. The ids are checked against the Board grammar only. *)
let test_board_reference_validation () =
  let post_id = "p-0123456789abcdef0123456789abcdef" in
  let comment_id = "c-0123456789abcdef0123456789abcdef" in
  let board_ref ?comment_id post_id =
    match Masc.Keeper_memory_os_types.board_ref_of_ids ~post_id ~comment_id with
    | Ok board -> board
    | Error error ->
      Alcotest.failf
        "board ref fixture: %s"
        (Masc.Keeper_memory_os_types.wire_error_to_string error)
  in
  let board_args ?comment_id ?(content = "read on the board") extra =
    `Assoc
      ([ "content", `String content; "board_post_id", `String post_id ]
       @ (match comment_id with
          | None -> []
          | Some comment_id -> [ "board_comment_id", `String comment_id ])
       @ extra)
  in
  (match Runtime.validate_memory_write_args (board_args []) with
   | Runtime.Memory_write_ok { basis; _ } ->
     Alcotest.(check bool)
       "post reference is an observation from the board"
       true
       (basis
        = Masc.Keeper_memory_os_types.Observed
            (Masc.Keeper_memory_os_types.Board (board_ref post_id)))
   | Runtime.Memory_write_invalid { error_kind; _ } ->
     Alcotest.failf "post reference rejected: %s" (error_label error_kind));
  (match Runtime.validate_memory_write_args (board_args ~comment_id []) with
   | Runtime.Memory_write_ok { basis; _ } ->
     Alcotest.(check bool)
       "comment reference carries the comment id"
       true
       (basis
        = Masc.Keeper_memory_os_types.Observed
            (Masc.Keeper_memory_os_types.Board (board_ref ~comment_id post_id)))
   | Runtime.Memory_write_invalid { error_kind; _ } ->
     Alcotest.failf "comment reference rejected: %s" (error_label error_kind));
  Runtime.validate_memory_write_args
    (`Assoc [ "content", `String "x"; "board_post_id", `String "p-1 2" ])
  |> assert_invalid ~expected:"board_ref_invalid";
  Runtime.validate_memory_write_args
    (`Assoc [ "content", `String "x"; "board_post_id", `List [] ])
  |> assert_invalid ~expected:"board_ref_invalid";
  Runtime.validate_memory_write_args
    (`Assoc [ "content", `String "x"; "board_comment_id", `String comment_id ])
  |> assert_invalid ~expected:"board_comment_without_post";
  Runtime.validate_memory_write_args
    (board_args
       [ "rule_id", `String "rule"; "premise_ids", `List [ `String (memory_id 'a') ] ])
  |> assert_invalid ~expected:"board_ref_with_derivation_unsupported";
  Runtime.validate_memory_write_args (board_args [ "source_path", `String "notes.md" ])
  |> assert_invalid ~expected:"board_ref_with_source_path_unsupported";
  Runtime.validate_memory_write_args (make_args ~title:"" ~content:"plain")
  |> function
  | Runtime.Memory_write_ok { basis; _ } ->
    Alcotest.(check bool)
      "no board field means the transcript"
      true
      (basis
       = Masc.Keeper_memory_os_types.Observed Masc.Keeper_memory_os_types.Transcript)
  | Runtime.Memory_write_invalid { error_kind; _ } ->
    Alcotest.failf "plain write rejected: %s" (error_label error_kind)
;;

let test_validation_taxonomy () =
  Runtime.validate_memory_write_args (make_args ~title:"" ~content:"")
  |> assert_invalid ~expected:"content_empty";
  Runtime.validate_memory_write_args
    (make_source_args ~title:"" ~content:"body" ~source_path:"   ")
  |> assert_invalid ~expected:"source_path_invalid";
  Runtime.validate_memory_write_args
    (`Assoc
       [ "title", `String ""
       ; "content", `String "body"
       ; "source_path", `List []
       ])
  |> assert_invalid ~expected:"source_path_invalid";
  Runtime.validate_memory_write_args
    (`Assoc [ "content", `String "derived"; "rule_id", `String "rule" ])
  |> assert_invalid ~expected:"derivation_incomplete";
  Runtime.validate_memory_write_args
    (make_derived_args
       ~content:"derived"
       ~rule_id:"rule"
       ~premise_ids:[ memory_id 'a'; memory_id 'a' ])
  |> assert_invalid ~expected:"derivation_invalid";
  List.iter
    (fun premise_id ->
       Runtime.validate_memory_write_args
         (make_derived_args
            ~content:"derived"
            ~rule_id:"rule"
            ~premise_ids:[ premise_id ])
       |> assert_invalid ~expected:"derivation_invalid")
    [ "sha256:" ^ String.make 63 'a'
    ; "sha256:" ^ String.make 65 'a'
    ; "sha256:" ^ String.make 64 'A'
    ; memory_id 'a' ^ "\n"
    ];
  Runtime.validate_memory_write_args
    (`Assoc
       [ "content", `String "derived"
       ; "rule_id", `String "rule"
       ; "premise_ids", `List [ `String (memory_id 'a') ]
       ; "source_path", `String "evidence.txt"
       ])
  |> assert_invalid ~expected:"derived_source_path_unsupported"
;;

let mentions ~what text =
  let width = String.length what
  and length = String.length text in
  let rec scan index =
    index + width <= length
    && (String.equal (String.sub text index width) what || scan (index + 1))
  in
  scan 0
;;

(* A refusal that named only its kind left the model to pick a field, and the
   pick was to drop the derivation: of the 54 derivation refusals in
   2026-09-01..15, one was later written again with rule_id and premise_ids
   intact. The refusal has to name the field and what it takes. *)
let test_a_refused_derivation_names_the_field_and_what_it_takes () =
  let refusal args =
    match Runtime.validate_memory_write_args args with
    | Runtime.Memory_write_ok _ -> Alcotest.failf "expected a refused derivation"
    | Runtime.Memory_write_invalid { error_kind; _ } ->
      let fields = Runtime.memory_write_rejection_fields error_kind in
      let string_field name =
        match List.assoc_opt name fields with
        | Some (`String value) -> value
        | Some _ | None ->
          Alcotest.failf "%s refusal carries no %s" (error_label error_kind) name
      in
      string_field "rejected_field", string_field "expected"
  in
  let derived premise_ids =
    make_derived_args ~content:"derived" ~rule_id:"rule" ~premise_ids
  in
  let check_field what expected args =
    Alcotest.(check string) what expected (fst (refusal args))
  in
  check_field
    "a rule without premises names premise_ids"
    "premise_ids"
    (`Assoc [ "content", `String "derived"; "rule_id", `String "rule" ]);
  check_field
    "premises without a rule name rule_id"
    "rule_id"
    (`Assoc
       [ "content", `String "derived"
       ; "premise_ids", `List [ `String (memory_id 'a') ]
       ]);
  check_field
    "a blank rule names rule_id"
    "rule_id"
    (make_derived_args
       ~content:"derived"
       ~rule_id:"  "
       ~premise_ids:[ memory_id 'a' ]);
  check_field "an empty premise list names premise_ids" "premise_ids" (derived []);
  (* The index is the element that broke, not the first one. *)
  check_field
    "a repeated premise names the repeat"
    "premise_ids[1]"
    (derived [ memory_id 'a'; memory_id 'a' ]);
  check_field
    "a premise that is not a memory identity names its own position"
    "premise_ids[1]"
    (derived [ memory_id 'a'; "mem_01K4Z5BGD2FC555J0HVRNQ3959" ]);
  (* What the model actually needs: the value it sent back, the shape it
     missed, and a tool that hands out a real one. The shape is quoted from the
     predicate, so changing the grammar without the sentence fails here. *)
  let _, expected = refusal (derived [ "premise-1" ]) in
  Alcotest.(check bool)
    "the refusal quotes the value it rejected"
    true
    (mentions ~what:"premise-1" expected);
  Alcotest.(check bool)
    "the refusal states the shape the predicate accepts"
    true
    (mentions ~what:Masc.Keeper_memory_os_types.memory_id_shape expected);
  Alcotest.(check bool)
    "the refusal names a tool that returns one"
    true
    (mentions ~what:"keeper_memory_search" expected)
;;

let test_retract_validation_taxonomy () =
  let error_label = Runtime.memory_retract_error_kind_to_string in
  let assert_invalid expected = function
    | Runtime.Memory_retract_invalid kind ->
      Alcotest.(check string) "retract error kind" expected (error_label kind)
    | Runtime.Memory_retract_ok _ ->
      Alcotest.failf "expected invalid memory retraction: %s" expected
  in
  Runtime.validate_memory_retract_args
    (make_retract_args ~memory_id:"not-an-id" ~reason:"incorrect")
  |> assert_invalid "memory_id_invalid";
  Runtime.validate_memory_retract_args
    (make_retract_args ~memory_id:(memory_id 'a') ~reason:"   ")
  |> assert_invalid "reason_empty";
  match
    Runtime.validate_memory_retract_args
      (make_retract_args ~memory_id:(memory_id 'a') ~reason:"  corrected  ")
  with
  | Runtime.Memory_retract_ok { memory_id = identity; reason } ->
    Alcotest.(check string) "exact identity" (memory_id 'a') identity;
    Alcotest.(check string) "normalized reason" "corrected" reason
  | Runtime.Memory_retract_invalid kind ->
    Alcotest.failf "valid memory retraction rejected: %s" (error_label kind)
;;

let test_valid_body_composition () =
  Runtime.validate_memory_write_args (make_args ~title:"" ~content:"body")
  |> assert_ok ~body:"body";
  Runtime.validate_memory_write_args
    (make_args ~title:"hook" ~content:"body text")
  |> assert_ok ~body:"**hook** body text";
  let large_title = String.make 256 't' in
  let large_content = String.make 8192 'c' in
  Runtime.validate_memory_write_args
    (make_args ~title:large_title ~content:large_content)
  |> assert_ok ~body:(Printf.sprintf "**%s** %s" large_title large_content);
  (match
     Runtime.validate_memory_write_args
       (make_derived_args
          ~content:"derived"
          ~rule_id:"rule"
          ~premise_ids:[ memory_id 'a'; memory_id 'b' ])
   with
   | Runtime.Memory_write_ok
       { basis = Masc.Keeper_memory_os_types.Derived [ derivation ]; _ } ->
     Alcotest.(check string) "rule identity" "rule" derivation.rule_id;
     Alcotest.(check (list string))
       "exact premise identities"
       [ memory_id 'a'; memory_id 'b' ]
       derivation.premise_ids
   | Runtime.Memory_write_ok _ -> Alcotest.fail "derived input decoded as observed"
   | Runtime.Memory_write_invalid { error_kind; _ } ->
     Alcotest.failf "unexpected validation error: %s" (error_label error_kind))
;;

(* A plain observation commits to the current snapshot and is recallable
   immediately. *)
let test_an_ordinary_write_lands_in_current_memory () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "ordinary-write" in
  let args = make_args ~title:"t" ~content:"the standby region is eu-west-2" in
  let receipt =
    (write_tool ~config ~meta ~args)
      .Masc.Keeper_tool_execution.raw_output
  in
  let json = Yojson.Safe.from_string receipt in
  Alcotest.(check string) "the write lands in current Memory"
    "persisted_current_snapshot" (string_field "outcome" json);
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Alcotest.(check int) "the fact is recallable immediately" 1
    (List.length (current_facts ~keepers_dir ~keeper_id:meta.name))

(* Writing a claim Memory already holds moves the snapshot's stamps and nothing
   else, so the repeat guard reads every such rewrite as the same answer. *)
let test_a_rewrite_receipt_has_the_same_answer () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "rewrite-answer" in
  let args = make_args ~title:"t" ~content:"the deployment region is eu-west-1" in
  let write () =
    (write_tool ~config ~meta ~args)
      .Masc.Keeper_tool_execution.raw_output
  in
  let fingerprint receipt =
    match
      Masc.Keeper_tool_progress_identity.digest_tool_io
        ~tool_name:"keeper_memory_write" ~input:args ~output_text:receipt ()
    with
    | Some io ->
      Agent_core_sha256.to_hex io.Masc.Keeper_tool_progress_identity.output_fingerprint
    | None -> Alcotest.fail "no fingerprint for a memory write receipt"
  in
  let first = write () in
  let second = write () in
  let third = write () in
  let disposition receipt = string_field "identity_disposition" (Yojson.Safe.from_string receipt) in
  Alcotest.(check string) "the first write inserts the claim" "inserted" (disposition first);
  Alcotest.(check string) "the second sees it again" "reobserved" (disposition second);
  Alcotest.(check string) "snapshot stamps cannot manufacture progress"
    (fingerprint second) (fingerprint third);
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Alcotest.(check int) "Memory holds the claim once" 1
    (List.length (current_facts ~keepers_dir ~keeper_id:meta.name))
;;

let test_write_comes_back_through_recall () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "durable-write" in
  let execution =
    write_tool
      ~config
      ~meta
      ~args:
        (make_args
           ~title:""
           ~content:"reasoning_content must be replayed unmodified")
  in
  let response =
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check bool)
    "write succeeds"
    true
    (match json_field "ok" response with
     | `Bool value -> value
     | _ -> false);
  Alcotest.(check string) "stored in the current snapshot" "current_memory_snapshot"
    (string_field "store" response);
  let recorded_at = string_field "recorded_at" response in
  Alcotest.(check bool) "receipt carries a UTC stamp" true
    (String.length recorded_at = 20 && String.ends_with ~suffix:"Z" recorded_at);
  let search () = Runtime.keeper_memory_search_json ~config ~meta
    ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
    ~args:(`Assoc ["query",`String "reasoning_content";"source",`String "current"])
    |> Yojson.Safe.from_string |> match_texts in
  Alcotest.(check (list string)) "the claim reaches demand recall"
    ["reasoning_content must be replayed unmodified"] (search ())
;;

(* The commit lines of a Keeper's commit log, oldest first. The Memory tools
   write through the Keeper's writer, whose record of a write is that log. *)
let commit_lines ~keepers_dir ~keeper_id : Masc.Librarian_log.commit list =
  let module Store = Masc.Librarian_log_store in
  match
    Store.fold
      (Store.path_for_keepers_dir ~keepers_dir ~keeper_id)
      ~init:[]
      ~f:(fun seen (scanned : Store.scanned) ->
        match scanned.line with
        | Ok (Committed commit) -> commit :: seen
        | Ok (Started _) -> seen
        | Error (_ : Store.undecodable) -> Alcotest.fail "a commit log line does not decode")
  with
  | Ok seen -> List.rev seen
  | Error error -> Alcotest.fail (Masc.Private_jsonl_scan.error_to_string error)
;;

(* Each fact a commit removed, with why it left. *)
let removed_by (commit : Masc.Librarian_log.commit) =
  List.map
    (fun ((fact : Masc.Keeper_memory_os_types.fact), (removal : Masc.Librarian_effects.removal)) ->
       ( Masc.Keeper_memory_os_types.memory_id fact
       , match removal with
         | Retracted { by = Keeper; reason } -> "retracted by the keeper: " ^ reason
         | Retracted { by = Operator operator; reason } ->
           "retracted by " ^ operator ^ ": " ^ reason
         | Support_lost { missing } -> "support lost: " ^ String.concat "," missing
         | Superseded_by successor -> "superseded by " ^ successor
         | Dropped { reason } -> "dropped: " ^ reason
         | Merged_into successor -> "merged into " ^ successor
         | Revised_into successor -> "revised into " ^ successor
         | Molted { reason } -> "molted: " ^ reason ))
    commit.effects.removed
;;

let test_retract_cascades_through_public_tool_and_journals_reason () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "retract-support-chain" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let write args =
    write_tool ~config ~meta ~args
    |> fun execution ->
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  let first_id = seed_current ~config ~meta "manifest selects region A" in
  let second_id = seed_current ~config ~meta "region A capacity is healthy" in
  let conclusion =
    write
      (make_derived_args
         ~content:"deployment may proceed"
         ~rule_id:"deployment_ready"
         ~premise_ids:[ first_id; second_id ])
  in
  let conclusion_id = string_field "memory_id" conclusion in
  let consequence =
    write
      (make_derived_args
         ~content:"announce the rollout"
         ~rule_id:"announce_when_ready"
         ~premise_ids:[ conclusion_id ])
  in
  let consequence_id = string_field "memory_id" consequence in
  let execution =
    retract_tool
      ~config
      ~meta
      ~args:
        (make_retract_args
           ~memory_id:first_id
           ~reason:"manifest now selects region B")
  in
  let response =
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check bool)
    "retraction succeeds"
    true
    (json_field "ok" response = `Bool true);
  Alcotest.(check (list string))
    "direct target and both unsupported conclusions are removed"
    [ first_id; conclusion_id; consequence_id ]
    (string_list_field "removed_memory_ids" response);
  let invalidations =
    match json_field "support_invalidations" response with
    | `List values -> values
    | _ -> Alcotest.fail "support_invalidations is not a list"
  in
  Alcotest.(check (list string))
    "receipt names cascaded identities"
    [ conclusion_id; consequence_id ]
    (List.map (string_field "memory_id") invalidations);
  Alcotest.(check (list string))
    "first conclusion names the direct missing premise"
    [ first_id ]
    (string_list_field "missing_premise_ids" (List.hd invalidations));
  Alcotest.(check (list string))
    "second conclusion names its now-missing conclusion premise"
    [ conclusion_id ]
    (string_list_field "missing_premise_ids" (List.nth invalidations 1));
  (match Current.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
   | Ok (Some snapshot) ->
     Alcotest.(check int)
       "receipt revision names the committed snapshot"
       snapshot.Current.revision
       (int_field "revision" response)
   | Ok None -> Alcotest.fail "successful memory retract left no current snapshot"
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check (list string))
    "recall authority retains only the independent observation"
    [ second_id ]
    (current_facts ~keepers_dir ~keeper_id:meta.name
     |> List.map Masc.Keeper_memory_os_types.memory_id);
  (* The two premises were in the snapshot the writer's store opened on. The
     two derived writes and the retraction are its commit lines. *)
  let commits = commit_lines ~keepers_dir ~keeper_id:meta.name in
  Alcotest.(check int) "two writes and one retract are commit lines" 3 (List.length commits);
  (match List.rev commits with
   | retraction :: _ ->
     Alcotest.(check (list (pair string string)))
       "the line keeps each removed fact with why it left"
       [ first_id, "retracted by the keeper: manifest now selects region B"
       ; conclusion_id, "support lost: " ^ first_id
       ; consequence_id, "support lost: " ^ conclusion_id
       ]
       (removed_by retraction)
   | [] -> Alcotest.fail "no commit line");
  (* source=dropped reads the same line: each fact that left with nothing in
     its place, with why. *)
  let dropped =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc [ "query", `String ""; "source", `String "dropped"; "limit", `Int 10 ])
    |> Yojson.Safe.from_string
  in
  check_no_search_selection dropped;
  (match json_field "matches" dropped with
   | `List rows ->
     Alcotest.(check (list (pair string string)))
       "the retracted fact and the two conclusions that lost their premise"
       [ first_id, "retracted"; conclusion_id, "support_lost"; consequence_id, "support_lost" ]
       (List.map (fun row -> string_field "memory_id" row, string_field "removal" row) rows);
     (match rows with
      | first :: _ ->
        Alcotest.(check string) "the reason the Keeper gave"
          "manifest now selects region B" (string_field "reason" first);
        Alcotest.(check string) "and who removed it" "keeper" (string_field "removed_by" first)
      | [] -> Alcotest.fail "no dropped row")
   | _ -> Alcotest.fail "matches is a list");
  let revision_before_missing = int_field "revision" response in
  let missing =
    retract_tool
      ~config
      ~meta
      ~args:
        (make_retract_args
           ~memory_id:first_id
           ~reason:"duplicate retraction must not commit")
  in
  let missing_json =
    missing.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check string)
    "missing fact is typed"
    "fact_not_found"
    (string_field "error_kind" missing_json);
  Alcotest.(check bool)
    "missing fact is proven before domain effect"
    true
    (missing.Masc.Keeper_tool_execution.failure_effect_disposition
     = Tool_result.Proven_pre_effect);
  Alcotest.(check string)
    "the refusal tells the model nothing committed"
    (Tool_result.failure_effect_disposition_to_string Tool_result.Proven_pre_effect)
    (string_field "effect_disposition" missing_json);
  let current =
    match Current.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot
    | Ok None -> Alcotest.fail "retract snapshot disappeared"
    | Error detail -> Alcotest.fail detail
  in
  Alcotest.(check int) "missing target does not advance revision" revision_before_missing current.revision;
  Alcotest.(check int)
    "missing target does not append a commit line"
    3
    (List.length (commit_lines ~keepers_dir ~keeper_id:meta.name))
;;

let test_derived_write_uses_exact_premise_receipt () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "derived-write" in
  let write args =
    write_tool ~config ~meta ~args
  in
  let premise_id = seed_current ~config ~meta "dependency failed" in
  let conclusion =
    write
      (make_derived_args
         ~content:"rollout is blocked"
         ~rule_id:"RULE_ID_MUST_STAY_OUT_OF_WRITE_RECEIPT"
         ~premise_ids:[ premise_id ])
  in
  let response =
    conclusion.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check bool) "derived write succeeds" true
    (json_field "ok" response = `Bool true);
  let basis = json_field "basis" response in
  Alcotest.(check string) "receipt declares derived basis" "derived"
    (string_field "kind" basis);
  Alcotest.(check int) "one proof path" 1 (int_field "proof_count" basis);
  Alcotest.(check bool) "raw rule identity omitted from write receipt" false
    (String_util.contains_substring
       conclusion.Masc.Keeper_tool_execution.raw_output
       "RULE_ID_MUST_STAY_OUT_OF_WRITE_RECEIPT");
  let stored =
    current_facts
      ~keepers_dir:
        (Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path)
      ~keeper_id:meta.name
  in
  Alcotest.(check int) "premise and conclusion persist" 2 (List.length stored);
  Alcotest.(check string) "conclusion receipt resolves exact fact"
    (string_field "memory_id" response)
    (Masc.Keeper_memory_os_types.memory_id (List.nth stored 1))
;;

let test_unsupported_derived_write_is_proven_pre_effect () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "unsupported-derived-write" in
  let execution =
    write_tool
      ~config
      ~meta
      ~args:
        (make_derived_args
           ~content:"unsupported conclusion"
           ~rule_id:"requires_missing"
           ~premise_ids:[ memory_id 'c' ])
  in
  let response =
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check string) "typed rejection" "unsupported_derivation"
    (string_field "error_kind" response);
  Alcotest.(check string) "the payload names the field to change" "premise_ids"
    (string_field "rejected_field" response);
  Alcotest.(check bool) "no snapshot effect is possible" true
    (execution.Masc.Keeper_tool_execution.failure_effect_disposition
     = Tool_result.Proven_pre_effect);
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  Alcotest.(check int) "no ordinary fact was persisted" 0
    (List.length (current_facts ~keepers_dir ~keeper_id:meta.name))
;;

let test_invalid_write_is_proven_pre_effect () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let result =
    write_tool
      ~config
      ~meta:(make_meta "invalid-write")
      ~args:(make_args ~title:"" ~content:"")
  in
  (match result.Masc.Keeper_tool_execution.disposition with
   | Tool_result.Failed Tool_result.Policy_rejection -> ()
   | Tool_result.Completed () | Tool_result.Deferred () ->
     Alcotest.fail "invalid memory write did not fail"
   | Tool_result.Failed _ ->
     Alcotest.fail "invalid memory write used the wrong failure class");
  Alcotest.(check bool)
    "validation failure is known to precede persistence"
    true
    (result.Masc.Keeper_tool_execution.failure_effect_disposition
     = Tool_result.Proven_pre_effect)
;;

(* The source parser sits behind Safe_ops.json_string, which returns its
   default for both an absent key and a key holding a non-string. Before the
   fix {"source": ["current"]} reached Current while {"source": "currnt"} was
   refused, so a type error was treated more permissively than a value error.
   These pin the parser itself; the handler now feeds it the member directly. *)
let test_source_parser_accepts_every_supported_value () =
  List.iter
    (fun s ->
      match Runtime.memory_search_source_of_string_opt s with
      | Some _ -> ()
      | None -> Alcotest.failf "supported source %S rejected" s)
    Runtime.valid_memory_search_source_strings
;;

let test_source_parser_rejects_unknown_value () =
  Alcotest.(check bool)
    "misspelled source is not a source"
    true
    (Runtime.memory_search_source_of_string_opt "currnt" = None)
;;

let test_source_parser_rejects_removed_memory_alias () =
  Alcotest.(check bool)
    "the ambiguous memory alias is a hard-cut rejection"
    true
    (Runtime.memory_search_source_of_string_opt "memory" = None)
;;

let test_source_parser_rejects_json_rendering_of_a_non_string () =
  Alcotest.(check bool)
    "a rendered JSON array is not a source"
    true
    (Runtime.memory_search_source_of_string_opt
       (Yojson.Safe.to_string (`List [ `String "current" ]))
     = None)
;;

module Events = Masc.Keeper_memory_os_events

(* A successful retract records removal in its own journal row, which
   outlives the fact; it writes no sidecar event (#37433). A retract of an id
   no fact has records nothing. *)
let test_retract_records_a_retraction () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "retract-events" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let write () =
    (write_tool ~config ~meta ~args:(make_args ~title:"" ~content:"the deploy needs assets"))
      .Masc.Keeper_tool_execution.raw_output
    |> Yojson.Safe.from_string
  in
  let written_id = string_field "memory_id" (write ()) in
  let retract id =
    retract_tool
      ~config
      ~meta
      ~args:(make_retract_args ~memory_id:id ~reason:"superseded by the runbook")
  in
  let response =
    Yojson.Safe.from_string (retract written_id).Masc.Keeper_tool_execution.raw_output
  in
  Alcotest.(check bool) "retraction succeeds" true (json_field "ok" response = `Bool true);
  (* Every retraction the commit log holds, as the fact and why it left. *)
  let retractions () =
    List.concat_map removed_by (commit_lines ~keepers_dir ~keeper_id:meta.name)
  in
  let recorded = [ written_id, "retracted by the keeper: superseded by the runbook" ] in
  Alcotest.(check (list (pair string string)))
    "the commit line keeps the retracted fact with its reason" recorded (retractions ());
  Alcotest.(check int)
    "a retract writes no sidecar event" 0
    (List.length (events_for ~keepers_dir ~keeper_id:meta.name));
  ignore (retract (memory_id 'f'));
  Alcotest.(check (list (pair string string)))
    "a retract of an unknown id records nothing" recorded (retractions ());
  Alcotest.(check int) "the retracted fact is no longer current" 0
    (List.length (current_facts ~keepers_dir ~keeper_id:meta.name));
  let restored = write () in
  Alcotest.(check string)
    "the claim written again keeps its content identity" written_id
    (string_field "memory_id" restored);
  Alcotest.(check string)
    "and is a new fact, not the retracted one seen again" "inserted"
    (string_field "identity_disposition" restored);
  Alcotest.(check (list string))
    "it is current again" [ written_id ]
    (current_facts ~keepers_dir ~keeper_id:meta.name
     |> List.map Masc.Keeper_memory_os_types.memory_id);
  Alcotest.(check (list (pair string string)))
    "and the earlier retraction stays in the commit log" recorded (retractions ())
;;

(* task-1644: one turn wrote and retracted the same claim ten times each, and
   every write receipt said "inserted" as if for the first time. Each receipt
   now carries what the commit log says that id has been through, counting
   the commit it reports, while the answer the repeat guard reads stays the
   same so the loop still looks like a loop. *)
let test_alternating_write_and_retract_receipts_carry_the_id_history () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "alternating-write-retract" in
  let args = make_args ~title:"" ~content:"the build cache lives on volume b" in
  let write () =
    (write_tool ~config ~meta ~args).Masc.Keeper_tool_execution.raw_output
  in
  let retract id =
    (retract_tool
       ~config
       ~meta
       ~args:(make_retract_args ~memory_id:id ~reason:"rechecking the volume"))
      .Masc.Keeper_tool_execution.raw_output
    |> Yojson.Safe.from_string
  in
  let history json = json_field "memory_id_history" json in
  let count key json =
    match json_field key (history json) with
    | `Int n -> n
    | _ -> Alcotest.failf "expected int history field: %s" key
  in
  let check_counts label ~inserted ~retracted json =
    Alcotest.(check (pair int int))
      label
      (inserted, retracted)
      (count "inserted" json, count "retracted" json)
  in
  let fingerprint receipt =
    match
      Masc.Keeper_tool_progress_identity.digest_tool_io
        ~tool_name:"keeper_memory_write" ~input:args ~output_text:receipt ()
    with
    | Some io ->
      Agent_core_sha256.to_hex io.Masc.Keeper_tool_progress_identity.output_fingerprint
    | None -> Alcotest.fail "no fingerprint for a memory write receipt"
  in
  let first_raw = write () in
  let first = Yojson.Safe.from_string first_raw in
  let id = string_field "memory_id" first in
  check_counts "a first insert has no past" ~inserted:1 ~retracted:0 first;
  Alcotest.(check bool) "nothing was retracted yet" true
    (json_field "last_retracted_at" (history first) = `Null);
  check_counts "the retraction is counted with it" ~inserted:1 ~retracted:1 (retract id);
  let second_raw = write () in
  let second = Yojson.Safe.from_string second_raw in
  Alcotest.(check string) "the re-insert is still an insert" "inserted"
    (string_field "identity_disposition" second);
  check_counts "but it says the id was inserted and retracted before"
    ~inserted:2 ~retracted:1 second;
  (match json_field "last_retracted_at" (history second) with
   | `String _ -> ()
   | _ -> Alcotest.fail "the re-insert names when the id was last retracted");
  check_counts "the second retraction" ~inserted:2 ~retracted:2 (retract id);
  let third_raw = write () in
  check_counts "the third insert" ~inserted:3 ~retracted:2
    (Yojson.Safe.from_string third_raw);
  Alcotest.(check string) "the history stays out of the answer the repeat guard reads"
    (fingerprint first_raw) (fingerprint third_raw);
  ignore (fingerprint second_raw);
  ignore (retract id : Yojson.Safe.t);
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let path = Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
  let archive = Masc.Librarian_log_store.archive_path_of_log_path path in
  let old = `List [`String "librarian.id_count.v1"; `String id; `Int 0;
                   `Int 1; `Int 0; `Float 1e18] in
  let left = List.hd (Result.get_ok (Masc.Librarian_archive.read path ~current:[])).left in
  let sidecar = `Assoc
    [ "fact", Masc.Keeper_memory_os_types.fact_to_json left.fact
    ; "removal", Masc.Librarian_log_codec.removal_to_json left.removal
    ; "at", `Float 1e18
    ; "line_at", `Int left.line_at ]
  in
  Fs_compat.save_file archive
    (Yojson.Safe.to_string sidecar ^ "\n[\"librarian.id_counts.v1\",0,true]\n"
     ^ Yojson.Safe.to_string old ^ "\n");
  let committed = Yojson.Safe.from_string (write ()) in
  Alcotest.(check string) "the successful insert survives an invalid historical date"
    "inserted" (string_field "identity_disposition" committed);
  Alcotest.(check bool) "only the history is unavailable" true
    (String.length (string_field "memory_id_history_unavailable" committed) > 0)
;;

(* A folded log keeps only the last removal per id, so retractions can vanish
   with the folded detail rows; the receipt must then say every count is a
   lower bound, not only inserts (reviews on #55484). *)
let test_of_history_marks_folded_history_as_lower_bounds () =
  with_temp_dir
  @@ fun base_path ->
  let log_path = Filename.concat base_path "keeper-log.jsonl" in
  let base = Result.get_ok (Masc.Librarian_archive.history log_path) in
  let folded_fact = fact "folded away" in
  let id = Masc.Keeper_memory_os_types.memory_id folded_fact in
  let left : Masc.Librarian_archive.left =
    { fact = folded_fact
    ; removal =
        Masc.Librarian_effects.Retracted
          { by = Masc.Librarian_effects.Keeper; reason = "folded away" }
    ; at = 5.
    ; line_at = 0
    }
  in
  let folded_marker : Masc.Librarian_archive.folded =
    { through_seq = 10; min_revision = 1; max_revision = 10; min_at = 1.; max_at = 10. }
  in
  let check_folded label ~retracted history =
    let t = Masc.Keeper_memory_id_history.of_history ~memory_id:id history in
    Alcotest.(check bool) (label ^ ": folded flag set") true t.folded;
    Alcotest.(check int) (label ^ ": retracted count") retracted t.retracted;
    let key, json = Masc.Keeper_memory_id_history.receipt_field (Ok t) in
    Alcotest.(check string) (label ^ ": receipt key") "memory_id_history" key;
    (match json with
     | `Assoc fields ->
       Alcotest.(check bool)
         (label ^ ": every count is marked a lower bound")
         true
         (List.assoc "older_history_folded" fields = `Bool true)
     | _ -> Alcotest.fail (label ^ ": receipt is not an object"))
  in
  check_folded "compaction fold + sidecar" ~retracted:1
    { base with folded = Some folded_marker; unsequenced = [left] };
  check_folded "sidecar left row only" ~retracted:1 { base with unsequenced = [left] };
  check_folded "compaction marker alone" ~retracted:0
    { base with folded = Some folded_marker };
  let old = Masc.Keeper_memory_id_history.of_history ~memory_id:id
      { base with unsequenced = [{ left with at = 1e18 }] } in
  (match Masc.Keeper_memory_id_history.receipt_field (Ok old) with
   | "memory_id_history_unavailable", `String reason when String.length reason > 0 -> ()
   | _ -> Alcotest.fail "invalid archive time should affect only the history field");
  let plain = Masc.Keeper_memory_id_history.of_history ~memory_id:id base in
  Alcotest.(check bool) "unfolded log: folded flag clear" false plain.folded;
  (match Masc.Keeper_memory_id_history.receipt_field (Ok plain) with
   | key, `Assoc fields ->
     Alcotest.(check string) "unfolded log: receipt key" "memory_id_history" key;
     Alcotest.(check bool) "unfolded log: no folded marker"
       false (List.mem_assoc "older_history_folded" fields)
   | _ -> Alcotest.fail "unfolded log: receipt is not an object");
  ()
;;

let test_source_revision_boundary () =
  let module Source = Masc.Keeper_memory_source_current in
  let module Notifications = Masc.Keeper_memory_commit_notifications in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-revision" in
  let keeper_id = meta.name in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox;
  let source_path = "plan.txt" in
  let source = Filename.concat sandbox source_path in
  let path = Source.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let save ?(now = 1.) claim =
    Source.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id)
      ~config ~meta ~keepers_dir ~now ~claim ~source_path ()
    |> Result.map_error Source.write_error_to_string
  in
  let revalidate () = Source.revalidate ~config ~meta ~keepers_dir ~now:2. () in
  let retire delivered = Source.retire_delivered_invalidations ~keepers_dir ~keeper_id ~delivered () in
  let expect = function Ok row -> row | Error detail -> Alcotest.fail detail in
  let read () = match expect (Source.read_for_keepers_dir ~keepers_dir ~keeper_id) with
    | Some snapshot -> snapshot
    | None -> Alcotest.fail "source snapshot lost"
  in
  let near_limit (saved : Source.t) =
    Fs_compat.save_file path
      (Yojson.Safe.to_string (Source.to_json { saved with revision = Int.max_int - 1 }))
  in
  Fs_compat.save_file source "v1";
  let initial = expect (save ~now:253402300799. "initial") in
  Alcotest.(check int) "first revision" 1 initial.revision;
  near_limit initial;
  let revisions = ref [] in
  let stop = Notifications.subscribe (fun (event : Notifications.event) ->
    if event.store = Source_bound && String.equal event.keeper_id keeper_id then
      revisions := event.revision :: !revisions)
  in
  Fun.protect ~finally:stop @@ fun () ->
  let refuses label f =
    let before = Fs_compat.load_file path in
    let published = !revisions in
    (match f () with
     | Error reason ->
       Alcotest.(check bool) label true (contains ~needle:"revision exhausted" reason)
     | Ok _ -> Alcotest.fail (label ^ " published after the final revision"));
    Alcotest.(check string) "refusal preserves the exact snapshot" before (Fs_compat.load_file path);
    Alcotest.(check (list int)) "refusal sends no receipt" published !revisions
  in
  let before = Fs_compat.load_file path in
  Alcotest.(check bool) "unrenderable source time is refused" true
    (Result.is_error (save ~now:1e18 "initial"));
  Alcotest.(check string) "timestamp refusal precedes publication" before (Fs_compat.load_file path);
  Alcotest.(check (list int)) "no receipt for invalid time" [] !revisions;
  ignore (expect (save "last"));
  Alcotest.(check int) "last readable revision" Int.max_int (read ()).revision;
  Alcotest.(check int) "unchanged read at capacity" 1 (List.length (expect (revalidate ())).facts);
  refuses "upsert" (fun () -> save "too late");
  Fs_compat.save_file source "v2";
  refuses "invalidating read" revalidate;
  near_limit initial;
  let removed = (expect (revalidate ())).invalidations in
  Alcotest.(check int) "last invalidation" 1 (List.length removed);
  let pending = read () in
  let capture () = match expect (Source.read_for_recall ~keepers_dir ~keeper_id) with
    | Some (_, delivered) -> delivered
    | None -> Alcotest.fail "missing source revision"
  in
  let other = List.map (fun (inv : Source.invalidation) -> { inv with invalidated_at = 99. }) removed in
  Fs_compat.save_file path (Yojson.Safe.to_string (Source.to_json {pending with invalidations = other}));
  let unrelated = capture () in
  Fs_compat.save_file path (Yojson.Safe.to_string (Source.to_json pending));
  Alcotest.(check int) "unrelated retirement is a no-op" 0 (expect (retire unrelated));
  refuses "retirement" (fun () -> retire (capture ()));
  near_limit pending;
  Alcotest.(check int) "last retirement" 1 (expect (retire (capture ())));
  Alcotest.(check int) "no invalidations remain" 0 (List.length (read ()).invalidations);
  Alcotest.(check (list int)) "only the three final commits publish"
    [Int.max_int; Int.max_int; Int.max_int] !revisions
;;

let test_source_snapshot_commit_notifications () =
  let module Source = Masc.Keeper_memory_source_current in
  let module Notifications = Masc.Keeper_memory_commit_notifications in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-commit-notifications" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
  Fs_compat.mkdir_p keepers_dir;
  let physical_keepers_dir = Unix.realpath keepers_dir in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let source_path = "source.txt" in
  let absolute = Filename.concat sandbox_root source_path in
  let write_bytes bytes = match Fs_compat.save_file_atomic absolute bytes with
    | Ok () -> () | Error detail -> Alcotest.fail detail
  in
  let observed = ref [] in
  let stop = Notifications.subscribe (fun (event : Notifications.event) ->
    if String.equal event.keepers_dir physical_keepers_dir then (
      let snapshot =
        File_lock_eio.with_lock
          (Source.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name)
          (fun () -> Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name)
      in
      observed := (event, snapshot) :: !observed))
  in
  let upsert ~ordinary_facts =
    Source.upsert_file_fact ~ordinary_facts ~config ~meta ~keepers_dir
      ~now:100. ~claim:"source-backed fact" ~source_path ()
  in
  let write () = match upsert ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name) with
    | Ok _ -> ()
    | Error failure -> Alcotest.fail (Source.write_error_to_string failure)
  in
  let revalidate () = match Source.revalidate ~config ~meta ~keepers_dir ~now:200. () with
    | Ok projection -> projection | Error detail -> Alcotest.fail detail
  in
  let for_this_keeper f ~keepers_dir ~keeper_id =
    if String.equal keepers_dir physical_keepers_dir && String.equal keeper_id meta.name then f ()
  in
  let observed_commits_at_attempt = ref [] in
  let restore = Source.install_commit_observer (for_this_keeper (fun () ->
    observed_commits_at_attempt := List.length !observed :: !observed_commits_at_attempt))
  in
  Fun.protect ~finally:(fun () -> restore (); stop ()) (fun () ->
    ignore (revalidate ());
    Alcotest.(check int) "absent revalidation is not a write" 0 (List.length !observed);
    write_bytes "first source\n";
    (match upsert ~ordinary_facts:(fun ~keepers_dir:_ -> Error "ordinary facts unavailable") with
     | Error (Source.Store_write_failed detail) ->
       Alcotest.(check string) "rejected write" "ordinary facts unavailable" detail
     | Ok _ | Error (Source.Source_read_failed _ | Source.Source_changed_since_read) -> Alcotest.fail "expected a rejected write");
    let cancelled = Eio.Cancel.Cancelled Exit in
    Alcotest.check_raises "interrupted write" cancelled (fun () ->
      ignore (upsert ~ordinary_facts:(fun ~keepers_dir:_ -> raise cancelled)));
    write ();
    ignore (revalidate ());
    Alcotest.(check int) "unchanged revalidation emits nothing" 1 (List.length !observed);
    Alcotest.(check (list int)) "attempt observer sees the commits already announced"
      [0; 0; 0; 1; 1] (List.rev !observed_commits_at_attempt);
    let override_calls = ref 0 in
    let release_from_callback = ref (fun () -> ()) in
    let override = for_this_keeper (fun () -> incr override_calls; !release_from_callback ()) in
    let release_older = Source.install_commit_observer override in
    let release_newer = Source.install_commit_observer override in
    release_from_callback := release_newer;
    Fun.protect ~finally:(fun () -> release_newer (); release_older ()) (fun () ->
      release_older ();
      release_older ();
      let previous_attempts = !observed_commits_at_attempt in
      write_bytes "changed source\n";
      let invalidated = revalidate () in
      Alcotest.(check int) "source change persists invalidation" 1 (List.length invalidated.invalidations);
      Alcotest.(check int) "newer registration of the same callback is still active" 1 !override_calls;
      Alcotest.(check (list int)) "only the newest registration receives the attempt"
        previous_attempts !observed_commits_at_attempt;
      ignore (revalidate ());
      Alcotest.(check int) "a released registration stays retired" 1 !override_calls;
      Alcotest.(check (list int)) "the original observer resumes after the override"
        (2 :: previous_attempts) !observed_commits_at_attempt);
    Alcotest.(check int) "pending invalidation recheck emits nothing" 2 (List.length !observed);
    write ();
    Sys.remove absolute;
    ignore (revalidate ());
    (match Source.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name) ~config ~meta ~keepers_dir ~now:300.
      ~claim:"missing source" ~source_path () with
     | Error (Source.Source_read_failed _) -> ()
     | Error failure -> Alcotest.fail (Source.write_error_to_string failure)
     | Ok _ -> Alcotest.fail "missing source unexpectedly committed");
    Alcotest.(check int) "only four snapshot commits notify" 4 (List.length !observed);
    List.rev !observed |> List.iteri (fun index (event, snapshot) ->
      Alcotest.(check int) "source revision" (index + 1) event.Notifications.revision;
      Alcotest.(check bool) "source-bound store" true (event.store = Notifications.Source_bound);
      match snapshot with
      | Ok (Some snapshot) -> Alcotest.(check int) "committed state readable outside locks" event.revision snapshot.Source.revision
      | Ok None | Error _ -> Alcotest.fail "notification preceded source commit");
    stop ();
    write_bytes "recreated source\n";
    write ();
    Alcotest.(check int) "unsubscribe detaches source listener" 4 (List.length !observed))
;;

let test_source_tool_persistence_evidence () =
  let module Source = Masc.Keeper_memory_source_current in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-effect" in
  let keeper_id = meta.name in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let source_path = "input.txt" in
  let path = Source.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox;
  Fs_compat.mkdir_p keepers_dir;
  Fs_compat.save_file (Filename.concat sandbox source_path) "bytes";
  let attempt expected =
    let args = make_source_args ~title:"Observation" ~content:"read the file" ~source_path in
    let result = Runtime.keeper_memory_write_with_outcome ~config ~meta ~args in
    let json = Yojson.Safe.from_string result.raw_output in
    Alcotest.(check bool) "failed" true (json_field "ok" json = `Bool false);
    Alcotest.(check string) "wire error kind" "persistence_failed" (string_field "error_kind" json);
    Alcotest.(check bool) "execution effect" true (result.failure_effect_disposition = expected);
    Alcotest.(check string) "wire effect"
      (Tool_result.failure_effect_disposition_to_string expected) (string_field "effect_disposition" json);
    json
  in
  let lock = File_lock_eio.lock_file_path path in
  Unix.mkdir lock 0o700;
  ignore (attempt Tool_result.Proven_pre_effect);
  Alcotest.(check bool) "no file after lock refusal" false (Sys.file_exists path);
  Unix.rmdir lock;
  let refused =
    Source.upsert_file_fact_with_outcome
      ~ordinary_facts:(fun ~keepers_dir:_ -> Unix.mkdir path 0o700; Ok [])
      ~config ~meta ~keepers_dir ~now:1. ~claim:"replace a directory" ~source_path ()
  in
  (match refused with
   | Error (Store_write_failed _, Pre) -> ()
   | _ -> Alcotest.fail "failed rename did not resolve to pre-effect");
  Unix.rmdir path;
  let stop = Source.install_commit_observer (fun ~keepers_dir:_ ~keeper_id:_ -> raise Exit) in
  let json = Fun.protect ~finally:stop (fun () -> attempt Tool_result.Proven_post_effect) in
  Alcotest.(check int) "confirmed revision" 1 (Yojson.Safe.Util.to_int (json_field "revision" json));
  (match Source.read_for_keepers_dir ~keepers_dir ~keeper_id with
   | Ok (Some row) ->
     Alcotest.(check int) "actual installed revision" 1 row.revision;
     Fs_compat.save_file path (Yojson.Safe.to_string (Source.to_json { row with revision = Int.max_int }))
   | Ok None | Error _ -> Alcotest.fail "missing write after observer failure");
  let before = Fs_compat.load_file path in
  ignore (attempt Tool_result.Proven_pre_effect);
  Alcotest.(check string) "exhaustion cannot change the file" before (Fs_compat.load_file path);
  let evidence =
    fst (Masc.Keeper_tool_memory_validation.memory_write_failure_effect (Source_persistence_failed Unknown))
  in
  Alcotest.(check bool) "an unconfirmed replacement stays unknown" true
    (evidence = Tool_result.Effect_outcome_unknown)
;;

let test_source_tool_preserves_cancellation () =
  let module Events = Masc.Keeper_memory_commit_notifications in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-interruption" in
  let source_path = "report.txt" in
  let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox;
  Fs_compat.save_file (Filename.concat sandbox source_path) "evidence";
  let failure = Fun.Finally_raised (Eio.Cancel.Cancelled Exit) in
  let stop =
    Events.subscribe (fun event ->
      if event.store = Source_bound && String.equal event.keeper_id meta.name then raise failure)
  in
  Fun.protect ~finally:stop @@ fun () ->
  let args = make_source_args ~title:"Observation" ~content:"file was read" ~source_path in
  Alcotest.check_raises "the tool preserves a wrapped cancellation after save" failure
    (fun () -> ignore (Runtime.keeper_memory_write_with_outcome ~config ~meta ~args));
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  match Masc.Keeper_memory_source_current.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
  | Ok (Some snapshot) -> Alcotest.(check int) "already visible" 1 snapshot.revision
  | Ok None | Error _ -> Alcotest.fail "the source write was not visible"
;;

let test_source_recall_preserves_cancellation () =
  let module Events = Masc.Keeper_memory_commit_notifications in
  let module Source = Masc.Keeper_memory_source_current in
  let module Recall = Masc.Keeper_memory_os_recall in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-recall-interruption" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let source_path = "report.txt" in
  let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox;
  let host_path = Filename.concat sandbox source_path in
  Fs_compat.save_file host_path "before";
  (match
     Source.upsert_file_fact
       ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
       ~config
       ~meta
       ~keepers_dir
       ~now:1700000000.0
       ~claim:"file was read"
       ~source_path
       ()
   with
   | Ok _ -> ()
   | Error failure -> Alcotest.fail (Source.write_error_to_string failure));
  Fs_compat.save_file host_path "after";
  let failure = Fun.Finally_raised (Eio.Cancel.Cancelled Exit) in
  let stop =
    Events.subscribe (fun event ->
      if event.store = Source_bound && String.equal event.keeper_id meta.name
      then raise failure)
  in
  Fun.protect ~finally:stop @@ fun () ->
  Alcotest.check_raises
    "recall revalidation preserves wrapped cancellation after save"
    failure
    (fun () ->
       ignore
         (Recall.render_if_enabled_with_delivered
            ~artifact_reader_available:true
            ~memory_search_available:false
            ~config
            ~meta
            ~keepers_dir
            ~keeper_id:meta.name
            ~now:1700000100.0
            ()));
  let delivered =
    match Source.read_for_recall ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some (snapshot, delivered)) ->
      Alcotest.(check int) "revalidation committed" 2 snapshot.revision;
      Alcotest.(check int) "one invalidation recorded" 1 (List.length snapshot.invalidations);
      delivered
    | Ok None | Error _ -> Alcotest.fail "the revalidated snapshot was not visible"
  in
  let stop_second =
    Events.subscribe (fun event ->
      if event.store = Source_bound && String.equal event.keeper_id meta.name
      then raise (Eio.Cancel.Cancelled Not_found))
  in
  Fun.protect ~finally:stop_second @@ fun () ->
  (match
     Recall.retire_after_turn_settlement
       ~keepers_dir
       ~keeper_id:meta.name
       ~settlement:Recall.Turn_committed
       ~delivered
       ()
   with
   | Ok _ | Error _ ->
     Alcotest.fail "turn settlement retirement must not swallow combined cancellation"
   | exception Eio.Exn.Multiple failures ->
     Alcotest.(check int) "both cancellations preserved" 2 (List.length failures)
   | exception exn ->
     Alcotest.fail ("unexpected exception: " ^ Printexc.to_string exn));
  match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
  | Ok (Some snapshot) ->
    Alcotest.(check int) "retirement committed" 3 snapshot.revision;
    Alcotest.(check int) "invalidation retired" 0 (List.length snapshot.invalidations)
  | Ok None | Error _ -> Alcotest.fail "the retired snapshot was not visible"
;;

let test_ordinary_commit_budget_preserves_store_on_rejection () =
  with_temp_dir @@ fun keepers_dir ->
  with_env Env_config.KeeperMemoryOs.facts_max_bytes_env_key "500" @@ fun () ->
  with_molt_observer @@ fun signals ->
  let location : Render.location = { base_path = keepers_dir; keepers_dir } in
  let keeper_id = "ordinary-budget" in
  let initial = [ fact "small current fact" ] in
  let initial_budget =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:0 ~ordinary_facts:initial ~source_lines:[]
  in
  (match initial_budget with
   | Render.Within_threshold _ -> ()
   | Render.Molt_recommended _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "small initial fact should be within threshold");
  Render.notify_molt_if_recommended ~location ~keeper_id initial_budget;
  replace_current_facts ~keepers_dir ~keeper_id initial;
  Alcotest.(check int) "within-threshold commit emits no molt signal" 0 (List.length !signals);
  let prev_bytes = Render.facts_payload_bytes ~ordinary_facts:initial ~source_lines:[] in
  let proposed = current_facts ~keepers_dir ~keeper_id @ [ fact (String.make 600 'x') ] in
  let outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:prev_bytes ~ordinary_facts:proposed ~source_lines:[]
  in
  (match outcome with
   | Render.Molt_recommended _ -> ()
   | Render.Within_threshold _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "growth past soft threshold with healthy receiver must recommend molt");
  let snapshot =
    write_current_snapshot
      ~keepers_dir ~keeper_id ~revision:2
      ~now:(Time_compat.now ())
      ~source:{ Current.kind = Current.Librarian; trace_id = "oversize" }
      ~facts:proposed ()
  in
  Render.notify_molt_if_recommended ~location ~keeper_id outcome;
  Alcotest.(check int) "commit succeeds without hard budget refusal" 2 snapshot.revision;
  Alcotest.(check int) "all proposed facts persisted" 2 (List.length snapshot.facts);
  (match !signals with
   | [ (notified_keeper, budget) ] ->
     Alcotest.(check string) "molt notified for exact keeper" keeper_id notified_keeper;
     Alcotest.(check bool) "molt reports payload above soft threshold" true
       (budget.Render.total_bytes > budget.Render.maximum_bytes)
   | other ->
     Alcotest.failf "expected 1 non-blocking molt signal, got %d" (List.length other))
;;

let test_over_budget_retraction_recovers_incrementally () =
  with_temp_dir @@ fun keepers_dir ->
  with_molt_observer @@ fun signals ->
  let location : Render.location = { base_path = keepers_dir; keepers_dir } in
  let keeper_id = "retraction-budget" in
  let first = fact (String.make 300 'a') in
  let second = fact (String.make 300 'b') in
  with_env Env_config.KeeperMemoryOs.facts_max_bytes_env_key "1000" @@ fun () ->
  let seed_facts = [ first; second ] in
  let seed_outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:0 ~ordinary_facts:seed_facts ~source_lines:[]
  in
  Render.notify_molt_if_recommended ~location ~keeper_id seed_outcome;
  replace_current_facts ~keepers_dir ~keeper_id seed_facts;
  Alcotest.(check int) "seed within threshold emits no molt" 0 (List.length !signals);
  with_env Env_config.KeeperMemoryOs.facts_max_bytes_env_key "200" @@ fun () ->
  let prev_bytes = Render.facts_payload_bytes ~ordinary_facts:seed_facts ~source_lines:[] in
  let after_retract = [ second ] in
  let retract_outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:prev_bytes ~ordinary_facts:after_retract ~source_lines:[]
  in
  (match retract_outcome with
   | Render.Within_threshold _ -> ()
   | Render.Molt_recommended _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "a reducing over-budget retraction was rejected");
  Render.notify_molt_if_recommended ~location ~keeper_id retract_outcome;
  replace_current_facts ~expected_revision:1 ~keepers_dir ~keeper_id after_retract;
  Alcotest.(check int) "shrinking commit emits no new molt signal" 0 (List.length !signals);
  let remaining = current_facts ~keepers_dir ~keeper_id in
  Alcotest.(check int) "one fact remains" 1 (List.length remaining);
  let remaining_bytes = Render.facts_payload_bytes ~ordinary_facts:remaining ~source_lines:[] in
  Alcotest.(check bool) "remaining fact is still over the reduced threshold" true
    (remaining_bytes > 200);
  Alcotest.(check bool) "the second fact remains" true
    (String.equal (List.hd remaining).claim second.claim);
  (* Growth past threshold commits cleanly and notifies the Librarian to molt. *)
  let grown = remaining @ [ fact "new fact" ] in
  let grow_outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:remaining_bytes ~ordinary_facts:grown ~source_lines:[]
  in
  (match grow_outcome with
   | Render.Molt_recommended _ -> ()
   | Render.Within_threshold _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "growth should commit and signal molt");
  replace_current_facts ~expected_revision:2 ~keepers_dir ~keeper_id grown;
  Render.notify_molt_if_recommended ~location ~keeper_id grow_outcome;
  Alcotest.(check int) "growth commit succeeded" 2
    (List.length (current_facts ~keepers_dir ~keeper_id));
  Alcotest.(check int) "growth past threshold fired molt signal" 1 (List.length !signals);
  let grown_bytes = Render.facts_payload_bytes ~ordinary_facts:grown ~source_lines:[] in
  let recovered = List.filter (fun (f : Masc.Keeper_memory_os_types.fact) -> not (String.equal f.claim second.claim)) grown in
  let recover_outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:grown_bytes ~ordinary_facts:recovered ~source_lines:[]
  in
  (match recover_outcome with
   | Render.Within_threshold _ -> ()
   | Render.Molt_recommended _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "final recovery retraction was rejected");
  replace_current_facts ~expected_revision:3 ~keepers_dir ~keeper_id recovered;
  Alcotest.(check int) "one remaining fact after retracting second" 1
    (List.length (current_facts ~keepers_dir ~keeper_id))
;;

let test_ordinary_commit_budget_counts_source_facts () =
  with_temp_dir @@ fun base_path ->
  with_env Env_config.KeeperMemoryOs.facts_max_bytes_env_key "500" @@ fun () ->
  with_molt_observer @@ fun signals ->
  let module Source = Masc.Keeper_memory_source_current in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "ordinary-aggregate-budget" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let source_path = "source.txt" in
  (match Fs_compat.save_file_atomic
     (Filename.concat sandbox_root source_path) "source value\n" with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  (match
     Source.upsert_file_fact
       ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
       ~config ~meta ~keepers_dir ~now:(Time_compat.now ())
       ~claim:(String.make 180 's') ~source_path ()
   with
   | Ok _ -> ()
   | Error failure -> Alcotest.fail (Source.write_error_to_string failure));
  Alcotest.(check int) "initial source fact within threshold" 0 (List.length !signals);
  let source_lines =
    match Source.read_budget_lines ~keepers_dir ~keeper_id:meta.name with
    | Ok lines -> lines
    | Error detail -> Alcotest.fail detail
  in
  let previous_bytes = Render.facts_payload_bytes ~ordinary_facts:[] ~source_lines in
  let location : Render.location = { base_path = config.base_path; keepers_dir } in
  let ordinary_facts = [ fact (String.make 180 'o') ] in
  let outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id:meta.name ~previous_bytes ~ordinary_facts ~source_lines
  in
  (match outcome with
   | Render.Molt_recommended _ -> ()
   | Render.Within_threshold _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "combined ordinary + source must recommend molt");
  let snapshot =
    write_current_snapshot
      ~keepers_dir ~keeper_id:meta.name ~revision:1
      ~now:(Time_compat.now ())
      ~source:{ Current.kind = Current.Librarian; trace_id = "oversize" }
      ~facts:ordinary_facts ()
  in
  Render.notify_molt_if_recommended ~location ~keeper_id:meta.name outcome;
  Alcotest.(check int) "ordinary fact committed without hard refusal" 1
    (List.length snapshot.facts);
  (match !signals with
   | [ (notified_keeper, budget) ] ->
     Alcotest.(check string) "molt notified for ordinary keeper" meta.name notified_keeper;
     Alcotest.(check bool) "combined ordinary + source exceeded soft threshold" true
       (budget.Render.total_bytes > budget.Render.maximum_bytes)
   | other ->
     Alcotest.failf "expected 1 molt signal on combined ordinary commit, got %d" (List.length other))
;;

let suites =
  [ ( "commit notification"
    , [ tool_case "source writes and invalidations notify after locks" `Quick test_source_snapshot_commit_notifications
      ; tool_case "source revision at capacity" `Quick test_source_revision_boundary
      ; tool_case "source persistence effect by phase" `Quick test_source_tool_persistence_evidence
      ; tool_case "source tool preserves cancellation" `Quick test_source_tool_preserves_cancellation
      ; tool_case "source recall preserves cancellation" `Quick test_source_recall_preserves_cancellation
      ] )
  ; ( "repeat guard answer"
    , [ tool_case
            "a rewrite receipt has the same answer"
            `Quick
            test_a_rewrite_receipt_has_the_same_answer
      ] )
  ; ( "ordinary write"
    , [ tool_case
            "an ordinary write lands in current Memory"
            `Quick
            test_an_ordinary_write_lands_in_current_memory
      ] )
  ; ( "validation"
    , [ tool_case "typed validation failures" `Quick test_validation_taxonomy
      ; tool_case
            "a refused derivation names the field and what it takes"
            `Quick
            test_a_refused_derivation_names_the_field_and_what_it_takes
      ; tool_case
            "board reference validation"
            `Quick
            test_board_reference_validation
      ; tool_case
            "typed retract validation failures"
            `Quick
            test_retract_validation_taxonomy
      ; tool_case
            "runtime validation is proven pre-effect"
            `Quick
            test_invalid_write_is_proven_pre_effect
      ; tool_case
            "valid input composes the stored body"
            `Quick
            test_valid_body_composition
      ; tool_case
            "unsupported derived write is proven pre-effect"
            `Quick
            test_unsupported_derived_write_is_proven_pre_effect
      ] )
  ; ( "commits and receipts"
    , [ tool_case
            "ordinary commit budget preserves snapshot and journal"
            `Quick
            test_ordinary_commit_budget_preserves_store_on_rejection
      ; tool_case
            "over-budget retractions recover incrementally"
            `Quick
            test_over_budget_retraction_recovers_incrementally
      ; tool_case
            "ordinary commit budget counts source facts"
            `Quick
            test_ordinary_commit_budget_counts_source_facts
      ; tool_case
            "write comes back through recall"
            `Quick
            test_write_comes_back_through_recall
      ; tool_case
            "derived write uses exact premise receipt"
            `Quick
            test_derived_write_uses_exact_premise_receipt
      ; tool_case
            "retract cascades and journals durable reason"
            `Quick
            test_retract_cascades_through_public_tool_and_journals_reason
      ; tool_case
            "retract records removal and survives re-adding the claim"
            `Quick
            test_retract_records_a_retraction
      ; tool_case
            "alternating write and retract receipts carry the id history"
            `Quick
            test_alternating_write_and_retract_receipts_carry_the_id_history
      ; tool_case
            "folded history marks every count as a lower bound"
            `Quick
            test_of_history_marks_folded_history_as_lower_bounds
      ; tool_case
            "source parser accepts every supported value"
            `Quick
            test_source_parser_accepts_every_supported_value
      ; tool_case
            "source parser rejects unknown value"
            `Quick
            test_source_parser_rejects_unknown_value
      ; tool_case
            "source parser rejects removed memory alias"
            `Quick
            test_source_parser_rejects_removed_memory_alias
      ; tool_case
            "source parser rejects a non-string rendering"
            `Quick
            test_source_parser_rejects_json_rendering_of_a_non_string
      ] )
  ]
