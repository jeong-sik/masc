(* Edge cases the line editor must read: an '=' inside a quoted key, a
   quoted first segment of a dotted path, and the \u/\U escapes the
   escape_string writer emits. *)

open Alcotest

let key_of_line = Toml_line_editor.key_of_line
let key_path_of_line = Toml_line_editor.key_path_of_line

let test_quoted_key_holds_equals () =
  check (option string) "quoted key with '='" (Some "a=b") (key_of_line "\"a=b\" = 1")
;;

let test_quoted_first_segment_joins_dotted_rest () =
  check (option string) "first quoted segment joins the rest"
    (Some "a.b") (key_of_line "\"a\".b = 1");
  check (option string) "spaced dotted rest joins" (Some "a.b") (key_of_line "\"a\" . b = 1")
;;

let test_unicode_escapes_decode () =
  check (option string) "four-digit escape" (Some "A") (key_of_line "\"\\u0041\" = 1");
  check (option string) "eight-digit escape"
    (Some "\xF0\x9F\x98\x80") (key_of_line "\"\\U0001F600\" = 1")
;;

let test_literal_first_segment_joins_dotted_rest () =
  check (option string) "literal first segment joins the rest"
    (Some "a.b") (key_of_line "'a'.b = 1")
;;

let test_key_path_distinguishes_quoted_dots_from_bare_dots () =
  check (option (list string)) "quoted dot stays one segment"
    (Some [ "a.b" ]) (key_path_of_line "\"a.b\" = 1");
  check (option (list string)) "bare dotted splits into path"
    (Some [ "a"; "b" ]) (key_path_of_line "a.b = 1");
  check (option (list string)) "quoted first segment then bare rest"
    (Some [ "a"; "b" ]) (key_path_of_line "\"a\".b = 1");
  check (option (list string)) "three segments with quoted head"
    (Some [ "a"; "b"; "c" ]) (key_path_of_line "\"a\".b.c = 1");
  check (option (list string)) "three segments with literal head"
    (Some [ "a"; "b"; "c" ]) (key_path_of_line "'a'.b.c = 1")
;;

let test_edit_leaves_quoted_dotted_spelling_alone () =
  let content = "[t]\n\"a\".b = 1\n\"a.b\" = 2\n" in
  let out =
    Toml_line_editor.edit_table_scalar content ~path:"t" ~key:"a.b" ~value:(Some "9")
    |> Result.get_ok
  in
  check string "only the same-path line is replaced"
    "[t]\n\"a\".b = 1\n\"a.b\" = \"9\"\n" out
;;

let test_comment_and_blank_lines_have_no_key () =
  check (option string) "comment" None (key_of_line "#a=b");
  check (option string) "blank" None (key_of_line "   ")
;;

let () =
  run "TOML line editor edges"
    [ ( "quoted_keys"
      , [ test_case "quoted key holds '='" `Quick test_quoted_key_holds_equals
        ; test_case "first segment joins dotted rest"
            `Quick
            test_quoted_first_segment_joins_dotted_rest
        ; test_case "literal first segment joins dotted rest"
            `Quick
            test_literal_first_segment_joins_dotted_rest
        ; test_case "unicode escapes decode" `Quick test_unicode_escapes_decode
        ; test_case "comment and blank have no key"
            `Quick
            test_comment_and_blank_lines_have_no_key
        ; test_case "key path distinguishes quoted dots" `Quick test_key_path_distinguishes_quoted_dots_from_bare_dots
        ; test_case "edit leaves quoted dotted spelling alone" `Quick test_edit_leaves_quoted_dotted_spelling_alone
        ] ) ]
;;
