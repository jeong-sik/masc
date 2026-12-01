(** Exhaustive current Keeper-meta schema conformance proof. *)

open Alcotest
open Masc

let current_json () =
  Masc_test_deps.current_meta_json_fixture ~name:"current-meta" ()
;;

let fields_exn = function
  | `Assoc fields -> fields
  | _ -> Alcotest.fail "current fixture must be an object"
;;

let replace_field name value json =
  let fields = fields_exn json in
  `Assoc ((name, value) :: List.remove_assoc name fields)
;;

let remove_field name json =
  `Assoc (List.remove_assoc name (fields_exn json))
;;

let duplicate_field name json =
  let fields = fields_exn json in
  `Assoc ((name, List.assoc name fields) :: fields)
;;

let expect_rejected label json =
  match Keeper_meta_json_parse.meta_of_json json with
  | Error detail ->
    check bool (label ^ " has stable classification") true
      (Astring.String.is_prefix
         ~affix:"invalid current keeper meta:"
         detail);
    check bool (label ^ " requires reset") true
      (Astring.String.is_infix ~affix:"runtime reset required" detail)
  | Ok _ -> Alcotest.failf "%s unexpectedly decoded" label
;;

let expect_current label json =
  match Keeper_meta_json_parse.meta_of_json json with
  | Ok _ -> ()
  | Error detail -> Alcotest.failf "%s rejected: %s" label detail
;;

let wrong_value = function
  | `Bool _ -> `String "not-a-boolean"
  | `Float _ | `Int _ | `Intlit _ -> `String "not-a-number"
  | `String _ -> `Bool false
  | `List _ | `Assoc _ | `Null -> `Bool false
;;

let nullable_field_names =
  [ "message_scope_ack_id"
  ; "last_usage_resolution"
  ; "latched_reason"
  ; "current_task_id"
  ; "keeper_id"
  ]
;;

let test_current_writer_roundtrip_and_keyset () =
  let meta =
    match Keeper_meta_json_parse.meta_of_json (current_json ()) with
    | Ok meta -> meta
    | Error detail -> Alcotest.fail detail
  in
  let writer_fields = Keeper_meta_json.meta_to_json meta |> fields_exn in
  let expected = List.sort String.compare Keeper_meta_json.current_field_names in
  let actual = List.map fst writer_fields |> List.sort String.compare in
  check (list string) "writer emits exactly the current key set" expected actual;
  expect_current "writer roundtrip" (Keeper_meta_json.meta_to_json meta)
;;

let test_current_writer_rejects_non_finite_values () =
  let meta =
    match Keeper_meta_json_parse.meta_of_json (current_json ()) with
    | Ok meta -> meta
    | Error detail -> Alcotest.fail detail
  in
  let invalid =
    { meta with
      runtime =
        { meta.runtime with
          usage =
            { meta.runtime.usage with last_turn_ts = Float.nan }
        }
    }
  in
  match Keeper_meta_json.current_write_json invalid with
  | Error detail ->
    check bool
      "write-side non-finite rejection is current-schema classified"
      true
      (Astring.String.is_infix ~affix:"must be finite" detail)
  | Ok _ -> Alcotest.fail "current writer accepted a non-finite value"
;;

let test_every_current_field_is_required () =
  List.iter
    (fun key ->
       expect_rejected
         ("missing " ^ key)
         (current_json () |> remove_field key))
    Keeper_meta_json.current_field_names
;;

let test_every_duplicate_is_rejected () =
  List.iter
    (fun key ->
       expect_rejected
         ("duplicate " ^ key)
         (current_json () |> duplicate_field key))
    Keeper_meta_json.current_field_names
;;

let test_every_field_rejects_a_wrong_type () =
  current_json ()
  |> fields_exn
  |> List.iter (fun (key, value) ->
    expect_rejected
      ("wrong type " ^ key)
      (current_json () |> replace_field key (wrong_value value)))
;;

(* #52839: a turn number below zero names no turn the Owner handed out. *)
let test_negative_last_turn_id_is_rejected () =
  expect_rejected "negative last_turn_id"
    (current_json () |> replace_field "last_turn_id" (`Int (-1)))
;;

let test_nullability_is_exact () =
  List.iter
    (fun key ->
       let json = current_json () |> replace_field key `Null in
       if List.mem key nullable_field_names
       then expect_current ("nullable " ^ key) json
       else expect_rejected ("non-null " ^ key) json)
    Keeper_meta_json.current_field_names
;;

let test_every_outside_field_has_one_classification () =
  [ "outside_current_a"; "outside_current_b" ]
  |> List.iter (fun key ->
    expect_rejected
      ("outside current " ^ key)
      (current_json () |> replace_field key (`String "ignored-value")))
;;

let test_key_validation_order () =
  let module Schema = Keeper_meta_json_current_schema in
  let fields = fields_exn (current_json ()) in
  let diagnostic label expected fields =
    match Schema.validate_current_object (`Assoc fields) with
    | Ok _ -> failf "%s unexpectedly accepted" label
    | Error error ->
      check string label
        ("invalid current keeper meta: " ^ expected ^ "; runtime reset required")
        (Schema.validation_error_detail error)
  in
  diagnostic "first repeated key wins over extras and missing fields"
    "duplicate field outside_b"
    [ "outside_a", `Null; "outside_b", `Null; "outside_b", `Bool true
    ; "outside_a", `Bool false ];
  diagnostic "extras retain input order and outrank missing fields"
    "fields outside the current schema: outside_b, outside_a"
    [ "outside_b", `Null; "name", `String "observed"; "outside_a", `Null ];
  let first = List.hd Schema.current_field_names in
  let last = List.hd (List.rev Schema.current_field_names) in
  diagnostic "missing fields retain schema order"
    ("missing required fields: " ^ first ^ ", " ^ last)
    (List.rev (List.filter (fun (key, _) -> key <> first && key <> last) fields));
  let reordered = List.rev fields in
  match Schema.validate_current_object (`Assoc reordered) with
  | Error error -> fail (Schema.validation_error_detail error)
  | Ok observed ->
    check bool "successful validation preserves field order and values"
      true (observed = reordered)
;;

let test_retired_active_goal_ids_requires_reset () =
  expect_rejected
    "retired active_goal_ids"
    (current_json ()
     |> replace_field "active_goal_ids" (`List [ `String "goal-a" ]))
;;

let test_retired_compaction_failure_authority_requires_reset () =
  expect_rejected
    "retired compaction failure authority"
    (current_json ()
     |> replace_field "compaction_consecutive_failures" (`Int 3))
;;

let test_v1_requires_reset_and_v2_usage_state_roundtrips () =
  expect_rejected
    "v1 schema"
    (current_json () |> replace_field "schema" (`String "masc.keeper_meta.v1"));
  (* The cache write is unreported: the cursor and the resolution keep it
     null through the meta. *)
  let sample : Keeper_usage_resolution.sample =
    { input_tokens = 160
    ; output_tokens = 20
    ; cache_creation_input_tokens = None
    ; cache_read_input_tokens = Some 100
    ; cost_usd = Some 1.6
    }
  in
  let basis =
    Keeper_usage_resolution.Conversation_counter
      { client_kind = Keeper_semantic_execution.Antigravity
      ; runtime_id = "antigravity"
      ; conversation_id = "conversation-1"
      ; position = Keeper_usage_resolution.Resumed
      }
  in
  let resolution, cursors =
    Keeper_usage_resolution.resolve
      ~cursors:Keeper_usage_resolution.no_cursors
      ~basis
      ~observation:(Some sample)
      ~observed_at:1_700_000_000.0
  in
  let json =
    current_json ()
    |> replace_field "usage_cursors" (Keeper_usage_resolution.cursors_to_json cursors)
    |> replace_field
         "last_usage_resolution"
         (Keeper_usage_resolution.to_json resolution)
  in
  let inconsistent_resolution =
    match Keeper_usage_resolution.to_json resolution with
    | `Assoc fields ->
      `Assoc (("status", `String "exact") :: List.remove_assoc "status" fields)
    | _ -> fail "usage resolution encoder did not return an object"
  in
  expect_rejected
    "contradictory exact resolution"
    (json |> replace_field "last_usage_resolution" inconsistent_resolution);
  match Keeper_meta_json_parse.meta_of_json json with
  | Error detail -> failf "v2 usage state rejected: %s" detail
  | Ok meta ->
    check bool "cursors roundtrip" true (meta.runtime.usage_cursors = cursors);
    check bool
      "last resolution roundtrips"
      true
      (meta.runtime.last_usage_resolution = Some resolution)
;;

let test_client_turn_totals_do_not_use_the_conversation_cursor () =
  let module Usage = Keeper_usage_resolution in
  let sample : Usage.sample =
    { input_tokens = 160; output_tokens = 20
    ; cache_creation_input_tokens = Some 4; cache_read_input_tokens = Some 100
    ; cost_usd = None
    }
  in
  let prior : Usage.cursors =
    Usage.with_cursor Usage.no_cursors
      { client_kind = Keeper_semantic_execution.Codex
      ; runtime_id = "cumulative-runtime"; conversation_id = "conversation-1"
      ; cumulative = { sample with input_tokens = 1000; output_tokens = 200 }
      }
  in
  let first, cursors =
    Usage.resolve ~cursors:prior ~basis:Usage.Turn_total
      ~observation:(Some sample) ~observed_at:1.
  in
  check bool "first client-turn total is its exact delta" true
    (first.observation = Some sample && first.delta = Some sample
     && first.status = Usage.Exact_cost_unavailable);
  check bool "a client turn leaves the conversation cursor alone" true (cursors = prior);
  let smaller = { sample with input_tokens = 120; output_tokens = 10 } in
  let second, cursors =
    Usage.resolve ~cursors ~basis:Usage.Turn_total
      ~observation:(Some smaller) ~observed_at:2.
  in
  check bool "next smaller client turn is not a counter regression or subtraction" true
    (second.observation = Some smaller && second.delta = Some smaller
     && second.status = Usage.Exact_cost_unavailable);
  check bool "next client turn still preserves the unrelated cursor" true (cursors = prior);
  let json =
    current_json ()
    |> replace_field "usage_cursors" (Usage.cursors_to_json cursors)
    |> replace_field "last_usage_resolution" (Usage.to_json second)
  in
  (match Keeper_meta_json_parse.meta_of_json json with
   | Error detail -> failf "client-turn accounting state rejected: %s" detail
   | Ok meta ->
     check bool "typed client-turn resolution roundtrips" true
       (meta.runtime.last_usage_resolution = Some second);
     check bool "conversation cursor roundtrips unchanged" true
       (meta.runtime.usage_cursors = prior));
  let inconsistent = { second with delta = Some sample } in
  (match Usage.of_json (Usage.to_json inconsistent) with
   | Error _ -> ()
   | Ok _ -> fail "a client-turn delta differing from its observation was accepted")
;;

(* Before cursors were kept for each client and runtime, a meta held one
   cursor or null under usage_cursor. That meta is not current. *)
let test_the_single_cursor_key_requires_reset () =
  let old_cursor =
    `Assoc
      [ "runtime_id", `String "codex"
      ; "conversation_id", `String "thread-1"
      ; ( "cumulative"
        , Keeper_usage_resolution.sample_to_json
            { input_tokens = 100
            ; output_tokens = 10
            ; cache_creation_input_tokens = Some 0
            ; cache_read_input_tokens = Some 0
            ; cost_usd = None
            } )
      ]
  in
  let single = current_json () |> remove_field "usage_cursors" in
  expect_rejected "a meta with one cursor" (single |> replace_field "usage_cursor" old_cursor);
  expect_rejected "a meta with no cursor" (single |> replace_field "usage_cursor" `Null);
  expect_rejected "the old key beside the new"
    (current_json () |> replace_field "usage_cursor" `Null)
;;

let usage_cursor ~client_kind ~runtime_id ~conversation_id input
  : Keeper_usage_resolution.cursor
  =
  { client_kind
  ; runtime_id
  ; conversation_id
  ; cumulative =
      { input_tokens = input
      ; output_tokens = 1
      ; cache_creation_input_tokens = Some 0
      ; cache_read_input_tokens = Some 0
      ; cost_usd = None
      }
  }
;;

(* The writer keeps one cursor for each client and runtime, ordered by
   client and then runtime; the reader refuses any other array. *)
let test_usage_cursors_name_each_pair_once_in_order () =
  let module Usage = Keeper_usage_resolution in
  let cursors =
    List.fold_left
      Usage.with_cursor
      Usage.no_cursors
      [ usage_cursor ~client_kind:Keeper_semantic_execution.Codex ~runtime_id:"runtime-a"
          ~conversation_id:"thread-a" 100
      ; usage_cursor ~client_kind:Keeper_semantic_execution.Antigravity ~runtime_id:"runtime-b"
          ~conversation_id:"cascade-b" 40
      ; usage_cursor ~client_kind:Keeper_semantic_execution.Codex ~runtime_id:"runtime-a"
          ~conversation_id:"thread-a" 130
      ]
  in
  check (list (pair string string)) "one cursor for each pair, in order"
    [ "antigravity", "runtime-b"; "codex", "runtime-a" ]
    (List.map
       (fun (cursor : Usage.cursor) ->
          Keeper_semantic_execution.official_client_kind_to_string cursor.client_kind,
          cursor.runtime_id)
       (cursors :> Usage.cursor list));
  let items =
    match Usage.cursors_to_json cursors with
    | `List items -> items
    | _ -> fail "usage cursors must encode as an array"
  in
  (match Keeper_meta_json_parse.meta_of_json
           (current_json () |> replace_field "usage_cursors" (`List items)) with
   | Error detail -> failf "ordered cursors rejected: %s" detail
   | Ok meta -> check bool "ordered cursors roundtrip" true (meta.runtime.usage_cursors = cursors));
  let with_cursors label value =
    expect_rejected label (current_json () |> replace_field "usage_cursors" value)
  in
  with_cursors "cursors out of order" (`List (List.rev items));
  with_cursors "one pair twice" (`List (List.hd items :: items));
  with_cursors "a client no build names"
    (`List
       (List.map
          (function
            | `Assoc fields ->
              `Assoc (("client_kind", `String "unknown") :: List.remove_assoc "client_kind" fields)
            | other -> other)
          items))
;;

let () =
  run
    "keeper_meta_current_schema"
    [ ( "current-schema"
      , [ test_case "writer roundtrip and keyset" `Quick
            test_current_writer_roundtrip_and_keyset
        ; test_case "every field is required" `Quick
            test_every_current_field_is_required
        ; test_case "every duplicate is rejected" `Quick
            test_every_duplicate_is_rejected
        ; test_case "every field rejects a wrong type" `Quick
            test_every_field_rejects_a_wrong_type
        ; test_case "negative last_turn_id is rejected" `Quick
            test_negative_last_turn_id_is_rejected
        ; test_case "nullability is exact" `Quick
            test_nullability_is_exact
        ; test_case "outside fields share one classification" `Quick
            test_every_outside_field_has_one_classification
        ; test_case "key validation preserves diagnostic and field order" `Quick
            test_key_validation_order
        ; test_case "retired active_goal_ids requires reset" `Quick
            test_retired_active_goal_ids_requires_reset
        ; test_case
            "retired compaction failure authority requires reset"
            `Quick
            test_retired_compaction_failure_authority_requires_reset
        ; test_case "writer rejects non-finite values" `Quick
            test_current_writer_rejects_non_finite_values
        ; test_case "v1 cut and v2 usage state roundtrip" `Quick
            test_v1_requires_reset_and_v2_usage_state_roundtrips
        ; test_case "client-turn totals preserve the conversation cursor" `Quick
            test_client_turn_totals_do_not_use_the_conversation_cursor
        ; test_case "the single cursor key requires reset" `Quick
            test_the_single_cursor_key_requires_reset
        ; test_case "usage cursors name each pair once, in order" `Quick
            test_usage_cursors_name_each_pair_once_in_order
        ] )
    ]
;;
