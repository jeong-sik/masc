(** Which tool payloads the tool card shows as a file's text, and which of
    their fields it still lists. The dashboard's [decodeSourcePayload]
    (dashboard/src/components/common/source-payload.ts) makes the same
    decision. *)

open Masc_tui_ui

let describe = function
  | None -> "none"
  | Some (Source_payload.File_text { path; first_line; text }, rest) ->
      Printf.sprintf "text %s from %s %S | %s" path
        (match first_line with None -> "-" | Some line -> Int.to_string line)
        text
        (Yojson.Safe.to_string rest)
  | Some (Source_payload.File_edit { path; old_text; new_text }, rest) ->
      Printf.sprintf "edit %s %S -> %S | %s" path old_text new_text
        (Yojson.Safe.to_string rest)

let decide json = describe (Source_payload.of_json json)
let check label ~expected json = Alcotest.(check string) label expected (decide json)

let test_a_read_result_is_text_from_its_offset () =
  check "Read result"
    ~expected:
      {|text lib/a.ml from 40 "let x = 1\n" | {"ok":true,"path":"lib/a.ml","offset":40,"via":"sandbox"}|}
    (`Assoc
       [
         ("ok", `Bool true);
         ("path", `String "lib/a.ml");
         ("offset", `Int 40);
         ("content", `String "let x = 1\n");
         ("via", `String "sandbox");
       ])

let test_an_edit_input_is_an_edit () =
  check "Edit input"
    ~expected:{|edit q.sql "-- a" -> "-- b" | {"file_path":"q.sql","replace_all":false}|}
    (`Assoc
       [
         ("file_path", `String "q.sql");
         ("old_string", `String "-- a");
         ("new_string", `String "-- b");
         ("replace_all", `Bool false);
       ])

let test_a_write_input_has_no_line_numbers () =
  check "Write input" ~expected:{|text a.ts from - "x" | {"file_path":"a.ts"}|}
    (`Assoc [ ("file_path", `String "a.ts"); ("content", `String "x") ])

let test_file_path_names_the_file_before_path () =
  check "file_path first"
    ~expected:{|text a.ml from - "x" | {"file_path":"a.ml","path":"b.ts"}|}
    (`Assoc
       [
         ("file_path", `String "a.ml"); ("path", `String "b.ts"); ("content", `String "x");
       ])

let test_half_an_edit_falls_back_to_content () =
  check "old_string alone"
    ~expected:{|text a.ml from - "y" | {"path":"a.ml","old_string":"x"}|}
    (`Assoc
       [ ("path", `String "a.ml"); ("old_string", `String "x"); ("content", `String "y") ])

let test_an_offset_that_is_not_a_line_numbers_nothing () =
  List.iter
    (fun offset ->
      let json =
        `Assoc [ ("path", `String "a.ml"); ("offset", offset); ("content", `String "x") ]
      in
      match Source_payload.of_json json with
      | Some (Source_payload.File_text { first_line = None; _ }, _) -> ()
      | (Some (Source_payload.File_text { first_line = Some _; _ }, _)
        | Some (Source_payload.File_edit _, _)
        | None) as other ->
          Alcotest.failf "offset %s: %s" (Yojson.Safe.to_string offset) (describe other))
    [ `Int 0; `Int (-3); `Float 1.5; `String "4"; `Null ]

let test_other_payloads_are_refused () =
  List.iter
    (fun (label, json) -> check label ~expected:"none" json)
    [
      ("no path", `Assoc [ ("content", `String "x") ]);
      ("a non-string path", `Assoc [ ("path", `Int 3); ("content", `String "x") ]);
      ("no text", `Assoc [ ("path", `String "a.ml"); ("bytes", `Int 3) ]);
      ("empty content", `Assoc [ ("path", `String "a.ml"); ("content", `String "") ]);
      ( "non-string content",
        `Assoc [ ("path", `String "a.ml"); ("content", `Assoc [ ("lines", `List []) ]) ] );
      ("an array", `List [ `Assoc [ ("path", `String "a.ml"); ("content", `String "x") ] ]);
      ("a string", `String "path: a.ml");
    ]

let () =
  Alcotest.run "source_payload"
    [
      ( "of_json",
        [
          Alcotest.test_case "a Read result is text from its offset" `Quick
            test_a_read_result_is_text_from_its_offset;
          Alcotest.test_case "an Edit input is an edit" `Quick test_an_edit_input_is_an_edit;
          Alcotest.test_case "a Write input has no line numbers" `Quick
            test_a_write_input_has_no_line_numbers;
          Alcotest.test_case "file_path names the file before path" `Quick
            test_file_path_names_the_file_before_path;
          Alcotest.test_case "half an edit falls back to content" `Quick
            test_half_an_edit_falls_back_to_content;
          Alcotest.test_case "an offset that is not a line numbers nothing" `Quick
            test_an_offset_that_is_not_a_line_numbers_nothing;
          Alcotest.test_case "other payloads are refused" `Quick
            test_other_payloads_are_refused;
        ] );
    ]
