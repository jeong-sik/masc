(* Edge cases the line editor must read: an '=' inside a quoted key, a
   quoted first segment of a dotted path, and the \u/\U escapes the
   escape_string writer emits. *)

open Alcotest

let key_of_line = Toml_line_editor.key_of_line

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
        ] ) ]
;;
