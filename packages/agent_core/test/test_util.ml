(** Unit tests for Util — pure helper functions extracted across the
    Agent Core. No IO, no Eio. *)

open Agent_core
open Alcotest

(* ── snoc / snoc_list ─────────────────────────────────── *)

let test_snoc_empty () = check (list int) "snoc to empty" [ 1 ] (Util.snoc [] 1)

let test_snoc_nonempty () =
  check (list int) "snoc appends to end" [ 1; 2; 3 ] (Util.snoc [ 1; 2 ] 3)
;;

let test_snoc_list_empty_left () =
  check (list int) "snoc_list [] xs" [ 1; 2 ] (Util.snoc_list [] [ 1; 2 ])
;;

let test_snoc_list_concat () =
  check
    (list int)
    "snoc_list concatenates"
    [ 1; 2; 3; 4 ]
    (Util.snoc_list [ 1; 2 ] [ 3; 4 ])
;;

(* ── clip ─────────────────────────────────────────────── *)

let test_clip_short () = check string "no change when shorter" "hi" (Util.clip "hi" 10)
let test_clip_exact () = check string "no change when equal" "hello" (Util.clip "hello" 5)

let test_clip_long () =
  check string "appends ellipsis" "abcde..." (Util.clip "abcdefghi" 5)
;;

(* A Hangul syllable is three bytes. A cut at byte 4 lands inside the second
   one; the clip stops after the first so the preview stays valid UTF-8. *)
let test_clip_keeps_multibyte_character_whole () =
  check string "cut inside a character backs up" "한..." (Util.clip "한글한글" 4);
  check string "cut on a boundary keeps both" "한글..." (Util.clip "한글한글" 6);
  check string "four-byte character" "..." (Util.clip "😀😀" 3)
;;

let test_ci_match_lower () =
  check
    bool
    "needle in haystack lower"
    true
    (Agent_core_strings.contains_substring_ci ~haystack:"hello world" ~needle:"world")
;;

let test_ci_match_upper () =
  check
    bool
    "case insensitive"
    true
    (Agent_core_strings.contains_substring_ci ~haystack:"Hello World" ~needle:"WORLD")
;;

let test_ci_match_mixed () =
  check
    bool
    "mixed case haystack/needle"
    true
    (Agent_core_strings.contains_substring_ci ~haystack:"FoOBaR" ~needle:"oobar")
;;

let test_ci_no_match () =
  check bool "no match" false (Agent_core_strings.contains_substring_ci ~haystack:"abc" ~needle:"xyz")
;;

let test_ci_empty_needle () =
  check
    bool
    "empty needle → true"
    true
    (Agent_core_strings.contains_substring_ci ~haystack:"abc" ~needle:"")
;;

let test_ci_needle_longer () =
  check
    bool
    "needle longer → false"
    false
    (Agent_core_strings.contains_substring_ci ~haystack:"abc" ~needle:"abcdef")
;;

let test_ci_literal_metacharacters () =
  check
    bool
    "regex metacharacters are literal"
    false
    (Agent_core_strings.contains_substring_ci ~haystack:"abc" ~needle:".*")
;;

(* ── error constructors (smoke tests) ─────────────────── *)

let test_json_parse_error_shape () =
  match Util.json_parse_error "bad token" with
  | Error.Serialization (Error.JsonParseError { detail }) ->
    check string "detail preserved" "bad token" detail
  | _ -> fail "expected Serialization JsonParseError"
;;

let () =
  run
    "Util"
    [ ( "snoc"
      , [ test_case "snoc empty" `Quick test_snoc_empty
        ; test_case "snoc nonempty" `Quick test_snoc_nonempty
        ; test_case "snoc_list empty left" `Quick test_snoc_list_empty_left
        ; test_case "snoc_list concat" `Quick test_snoc_list_concat
        ] )
    ; ( "clip"
      , [ test_case "shorter" `Quick test_clip_short
        ; test_case "equal" `Quick test_clip_exact
        ; test_case "longer" `Quick test_clip_long
        ; test_case "multibyte" `Quick test_clip_keeps_multibyte_character_whole
        ] )
    ; ( "contains_substring_ci"
      , [ test_case "lower" `Quick test_ci_match_lower
        ; test_case "upper" `Quick test_ci_match_upper
        ; test_case "mixed" `Quick test_ci_match_mixed
        ; test_case "no match" `Quick test_ci_no_match
        ; test_case "empty needle" `Quick test_ci_empty_needle
        ; test_case "needle longer" `Quick test_ci_needle_longer
        ; test_case "literal metacharacters" `Quick test_ci_literal_metacharacters
        ] )
    ; ( "error constructors"
      , [ test_case "json_parse_error" `Quick test_json_parse_error_shape
        ] )
    ]
;;
