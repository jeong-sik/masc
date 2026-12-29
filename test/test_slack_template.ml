(* Slack Block Kit templates: how a template is read and refused, how values
   are checked, and how a slot node becomes a value. No files, clock, or
   network. *)

module T = Slack_template

let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

let fill_error =
  Alcotest.testable (fun fmt error -> Format.pp_print_string fmt (T.fill_error_to_string error)) ( = )
;;

let refusal =
  Alcotest.testable (fun fmt error -> Format.pp_print_string fmt (T.refusal_to_string error)) ( = )
;;

let parsed = function
  | Ok template -> template
  | Error error -> Alcotest.fail (T.refusal_to_string error)
;;

let filled = function
  | Ok blocks -> blocks
  | Error error -> Alcotest.fail (T.fill_error_to_string error)
;;

(* The three blocks, the second one optional. *)
let table_toml =
  {|
category = "Lists of Information"
summary = "A title, an optional note and a table."
blocks = '''
[
  {"type": "header", "text": {"type": "plain_text", "text": {"$slot": "title"}}},
  {"type": "section", "text": {"type": "mrkdwn", "text": {"$slot": "note"}}},
  {"type": "data_table", "caption": {"$slot": "title"}, "rows": {"$slot": "rows"}, "page_size": {"$slot": "page_size"}}
]
'''

[slots]
title = { type = "text", max_chars = 150 }
note = { type = "text", max_chars = 300, optional = true }
page_size = { type = "integer", min = 1, max = 100 }
rows = { type = "rows" }

[example]
title = "Overdue"
page_size = 10
rows = [["Key", "Due"], ["PK-1", "12-01"]]
|}
;;

let table () = parsed (T.parse ~id:"table" table_toml)
let str text : Yojson.Safe.t = `String text
let row cells : Yojson.Safe.t = `List cells

let sample_rows =
  [ "rows", row [ row [ str "Key"; str "Count" ]; row [ str "PK-1"; `Int 3 ] ] ]
;;

let values ?(title = "Overdue") ?(page_size = 10) extra =
  [ "title", str title; "page_size", `Int page_size ] @ extra
;;

let fill_rows rows = T.fill (table ()) (values [ "rows", rows ])

let rows_refusal rows =
  match fill_rows rows with
  | Error (T.Rows_refused { reason; _ }) -> reason
  | Error other -> Alcotest.failf "expected a rows refusal, got %s" (T.fill_error_to_string other)
  | Ok _ -> Alcotest.fail "expected a rows refusal"
;;

let rows_error =
  Alcotest.testable
    (fun fmt error ->
       Format.pp_print_string fmt (T.fill_error_to_string (T.Rows_refused { slot = "rows"; reason = error })))
    ( = )
;;

let header = row [ str "A"; str "B" ]

(* --- reading --- *)

let test_reads_slots_sorted () =
  let names = List.map (fun (slot : T.slot) -> slot.name) (T.slots (table ())) in
  Alcotest.(check (list string)) "sorted by name" [ "note"; "page_size"; "rows"; "title" ] names;
  Alcotest.(check string) "id" "table" (T.id (table ()))
;;

let test_refuses_what_a_template_cannot_do () =
  let with_blocks blocks slots =
    Printf.sprintf
      "category = \"c\"\nsummary = \"s\"\nblocks = '''%s'''\n[slots]\n%s\n"
      blocks
      slots
  in
  let text_slot name = name ^ " = { type = \"text\", max_chars = 10 }" in
  let refused toml =
    match T.parse ~id:"t" toml with
    | Error error -> error
    | Ok _ -> Alcotest.fail "expected the template to be refused"
  in
  Alcotest.check
    refusal
    "slot used but not declared"
    (T.Slot_not_declared "a")
    (refused (with_blocks {|[{"type":"header","text":{"$slot":"a"}}]|} (text_slot "b")));
  Alcotest.check
    refusal
    "slot declared but not used"
    (T.Slot_unused "b")
    (refused
       (with_blocks
          {|[{"type":"header","text":{"$slot":"a"}}]|}
          (text_slot "a" ^ "\n" ^ text_slot "b")));
  Alcotest.check
    refusal
    "an optional slot would drop a required one"
    (T.Optional_block_has_required_slot { optional = "a"; required = "b" })
    (refused
       (with_blocks
          {|[{"type":"section","fields":[{"$slot":"a"},{"$slot":"b"}]}]|}
          ("a = { type = \"text\", max_chars = 10, optional = true }\n" ^ text_slot "b")));
  Alcotest.check
    refusal
    "unknown slot type"
    (T.Unknown_slot_kind { slot = "a"; kind = "carousel" })
    (refused (with_blocks {|[{"type":"header","text":{"$slot":"a"}}]|} "a = { type = \"carousel\" }"));
  Alcotest.check
    refusal
    "text slot without max_chars"
    (T.Bad_slot_field { slot = "a"; field = "max_chars" })
    (refused (with_blocks {|[{"type":"header","text":{"$slot":"a"}}]|} "a = { type = \"text\" }"));
  Alcotest.check
    refusal
    "blocks is not an array"
    T.Skeleton_not_block_array
    (refused (with_blocks {|{"type":"header"}|} ""));
  Alcotest.check
    refusal
    "the example must fill the template"
    (T.Example_refused (T.Missing_value "a"))
    (refused
       (with_blocks {|[{"type":"header","text":{"$slot":"a"}}]|} (text_slot "a")))
;;

let test_refuses_bad_id_and_bad_toml () =
  Alcotest.(check bool)
    "id with a capital"
    true
    (match T.parse ~id:"Table" table_toml with
     | Error (T.Invalid_id _) -> true
     | Ok _ | Error _ -> false);
  Alcotest.(check bool)
    "not TOML"
    true
    (match T.parse ~id:"t" "category = " with
     | Error (T.Not_toml _) -> true
     | Ok _ | Error _ -> false)
;;

(* --- filling --- *)

let expected_blocks ~note =
  let header_block =
    {|{"type":"header","text":{"type":"plain_text","text":"Overdue"}}|}
  in
  let note_block =
    {|{"type":"section","text":{"type":"mrkdwn","text":"Check these"}}|}
  in
  let table_block =
    {|{"type":"data_table","caption":"Overdue","rows":[[{"type":"raw_text","text":"Key"},{"type":"raw_text","text":"Count"}],[{"type":"raw_text","text":"PK-1"},{"type":"raw_number","value":3,"text":"3"}]],"page_size":10}|}
  in
  List.map
    (fun text -> Yojson.Safe.from_string text)
    (if note then [ header_block; note_block; table_block ] else [ header_block; table_block ])
;;

let test_fills_the_whole_node () =
  let blocks = filled (T.fill (table ()) (values (("note", str "Check these") :: sample_rows))) in
  Alcotest.(check (list json)) "three blocks" (expected_blocks ~note:true) blocks
;;

let test_drops_the_block_of_a_missing_optional () =
  let without = filled (T.fill (table ()) (values sample_rows)) in
  Alcotest.(check (list json)) "no note block" (expected_blocks ~note:false) without;
  let with_null = filled (T.fill (table ()) (values (("note", `Null) :: sample_rows))) in
  Alcotest.(check (list json)) "null is the same as missing" (expected_blocks ~note:false) with_null
;;

let test_a_value_cannot_change_the_skeleton () =
  let hostile = {|"}], "x": [{"$slot": "rows"}|} in
  let blocks = filled (T.fill (table ()) (values ~title:hostile sample_rows)) in
  match blocks with
  | `Assoc [ ("type", `String "header"); ("text", `Assoc [ ("type", _); ("text", `String text) ]) ] :: _ ->
    Alcotest.(check string) "kept as plain text" hostile text
  | _ -> Alcotest.fail "the header block changed shape"
;;

let test_a_slot_node_is_not_a_value () =
  let node : Yojson.Safe.t = `Assoc [ "$slot", str "rows" ] in
  Alcotest.check
    (Alcotest.result (Alcotest.list json) fill_error)
    "an object for a text slot"
    (Error (T.Wrong_value_type { slot = "title"; expected = "string" }))
    (T.fill (table ()) [ "title", node; "page_size", `Int 10; "rows", `List [ header; row [ str "x"; str "y" ] ] ])
;;

let test_refuses_wrong_values () =
  let check label expected given =
    Alcotest.check (Alcotest.result (Alcotest.list json) fill_error) label (Error expected) (T.fill (table ()) given)
  in
  let rows = "rows", row [ header; row [ str "x"; str "y" ] ] in
  check "missing required" (T.Missing_value "title") [ "page_size", `Int 10; rows ];
  check "unknown slot" (T.Unknown_value "extra") [ "title", str "t"; "page_size", `Int 10; rows; "extra", str "x" ];
  check "empty text" (T.Text_empty "title") [ "title", str ""; "page_size", `Int 10; rows ];
  check
    "page_size above the limit"
    (T.Integer_out_of_range { slot = "page_size"; min = 1; max = 100; actual = 101 })
    [ "title", str "t"; "page_size", `Int 101; rows ];
  check
    "page_size as text"
    (T.Wrong_value_type { slot = "page_size"; expected = "integer" })
    [ "title", str "t"; "page_size", str "10"; rows ]
;;

let test_counts_characters_not_bytes () =
  let repeat count text = String.concat "" (List.init count (fun _ -> text)) in
  Alcotest.(check bool)
    "150 Hangul syllables fit a 150 limit"
    true
    (Result.is_ok (T.fill (table ()) (values ~title:(repeat 150 "가") sample_rows)));
  Alcotest.check
    (Alcotest.result (Alcotest.list json) fill_error)
    "151 do not"
    (Error (T.Text_too_long { slot = "title"; max_chars = 150; actual = 151 }))
    (T.fill (table ()) (values ~title:(repeat 151 "가") sample_rows))
;;

(* --- rows --- *)

let test_rows_limits () =
  let cells count = List.init count (fun index -> str (string_of_int index)) in
  let wide count = row [ row (cells count); row (cells count) ] in
  Alcotest.check rows_error "21 columns" (T.Too_many_columns 21) (rows_refusal (wide 21));
  Alcotest.(check bool) "20 columns" true (Result.is_ok (fill_rows (wide 20)));
  Alcotest.check rows_error "header only" (T.Too_few_rows 1) (rows_refusal (row [ header ]));
  let many count = row (header :: List.init (count - 1) (fun _ -> row [ str "x"; str "y" ])) in
  Alcotest.check rows_error "202 rows" (T.Too_many_rows 202) (rows_refusal (many 202));
  Alcotest.(check bool) "201 rows" true (Result.is_ok (fill_rows (many 201)));
  let emoji = String.concat "" (List.init 9_998 (fun _ -> "📁")) in
  (* A, B, x and y take four units. Each folder takes two. *)
  let with_emoji more = row [header; row [str (emoji ^ more); str "xy"]] in
  Alcotest.(check bool) "table at the shared UTF-16 limit" true
    (Result.is_ok (fill_rows (with_emoji "")));
  Alcotest.check rows_error "one unit past the shared limit"
    (T.Too_many_chars 20_001) (rows_refusal (with_emoji "x"));
  let long = String.make 20_001 'x' in
  Alcotest.check
    rows_error
    "20,001 characters"
    (T.Too_many_chars 20_004)
    (rows_refusal (row [ header; row [ str long; str "y" ] ]))
;;

let second_cell_of_second_row blocks =
  match List.rev blocks with
  | `Assoc fields :: _ ->
    (match List.assoc_opt "rows" fields with
     | Some (`List [ _; `List [ _; cell ] ]) -> cell
     | _ -> Alcotest.fail "the table rows changed shape")
  | _ -> Alcotest.fail "the last block is not the table"
;;

let test_number_cells () =
  let cell value = second_cell_of_second_row (filled (fill_rows (row [ header; row [ str "x"; value ] ]))) in
  let number value text : Yojson.Safe.t = `Assoc [ "type", str "raw_number"; "value", value; "text", str text ] in
  Alcotest.check json "an integer keeps its digits" (number (`Int 1234567) "1234567") (cell (`Int 1234567));
  Alcotest.check
    json
    "a fraction is not cut to six digits"
    (number (`Float 1234567.5) "1234567.5")
    (cell (`Float 1234567.5));
  Alcotest.check json "no binary noise" (number (`Float 0.1) "0.1") (cell (`Float 0.1));
  Alcotest.check
    rows_error
    "NaN is not a number cell"
    (T.Cell_not_text_or_number { row = 1; col = 1 })
    (rows_refusal (row [ header; row [ str "x"; `Float Float.nan ] ]))
;;

let test_rows_shape () =
  Alcotest.check
    rows_error
    "an empty cell is not filled in"
    (T.Empty_cell { row = 1; col = 1 })
    (rows_refusal (row [ header; row [ str "x"; str "" ] ]));
  Alcotest.check
    rows_error
    "a short row"
    (T.Ragged_row { row = 1; expected = 2; actual = 1 })
    (rows_refusal (row [ header; row [ str "x" ] ]));
  Alcotest.check
    rows_error
    "a number in the header"
    (T.Header_not_text { col = 0 })
    (rows_refusal (row [ row [ `Int 1; str "B" ]; row [ str "x"; str "y" ] ]));
  Alcotest.check
    rows_error
    "a cell that is a boolean"
    (T.Cell_not_text_or_number { row = 1; col = 0 })
    (rows_refusal (row [ header; row [ `Bool true; str "y" ] ]));
  Alcotest.check
    rows_error
    "a row that is not an array"
    (T.Row_not_array 1)
    (rows_refusal (row [ header; str "x" ]));
  Alcotest.check rows_error "no columns" T.No_columns (rows_refusal (row [ row []; row [] ]))
;;

let () =
  Alcotest.run
    "slack_template"
    [ ( "reading"
      , [ Alcotest.test_case "slots sorted" `Quick test_reads_slots_sorted
        ; Alcotest.test_case "refusals" `Quick test_refuses_what_a_template_cannot_do
        ; Alcotest.test_case "id and TOML" `Quick test_refuses_bad_id_and_bad_toml
        ] )
    ; ( "filling"
      , [ Alcotest.test_case "whole node" `Quick test_fills_the_whole_node
        ; Alcotest.test_case "optional block" `Quick test_drops_the_block_of_a_missing_optional
        ; Alcotest.test_case "skeleton stays" `Quick test_a_value_cannot_change_the_skeleton
        ; Alcotest.test_case "slot node as value" `Quick test_a_slot_node_is_not_a_value
        ; Alcotest.test_case "wrong values" `Quick test_refuses_wrong_values
        ; Alcotest.test_case "characters" `Quick test_counts_characters_not_bytes
        ] )
    ; ( "rows"
      , [ Alcotest.test_case "limits" `Quick test_rows_limits
        ; Alcotest.test_case "shape" `Quick test_rows_shape
        ; Alcotest.test_case "number cells" `Quick test_number_cells
        ] )
    ]
;;
