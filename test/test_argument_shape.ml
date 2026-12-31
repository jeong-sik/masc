open Argument_shape

(* A worker can clear a label, but an empty label is still a supplied field. *)
let edit =
  closed
    (let+ label = need "label" any_text
     and+ visible = need "display" (one_of [ "show", true; "hide", false ])
     and+ columns =
       need "columns"
         (checked (function 0 -> Error "must be positive" | n -> Ok n) count)
     in
     label, visible, columns)

let send ?(label = `String "") ?(display = "hide") ?(columns = 1) () =
  read edit "edit"
    (`Assoc [ "label", label; "display", `String display; "columns", `Int columns ])

let test_edit () =
  let answer = Alcotest.(result (triple string bool int) string) in
  Alcotest.check answer "clear the label" (Ok ("", false, 1)) (send ());
  Alcotest.check answer "show a label" (Ok ("소식", true, 2))
    (send ~label:(`String "소식") ~display:"show" ~columns:2 ())

let refuses what reply = Alcotest.(check bool) what true (Result.is_error reply)

let test_refusals () =
  refuses "missing text is different from empty text" (send ~label:`Null ());
  refuses "invalid UTF-8" (send ~label:(`String "\xff") ());
  refuses "undeclared display" (send ~display:"toggle" ());
  refuses "valid count refused by the worker" (send ~columns:0 ());
  refuses "invalid count refused before the worker" (send ~columns:(-1) ())

(* Whoever draws a page names its parts. One name for two would lose one of them. *)
let test_names_of_the_caller () =
  let parts given = read (by_name any_text) "parts" (`Assoc given) in
  Alcotest.(check (result (list (pair string string)) string)) "in the order that they came"
    (Ok [ "하단", "<p>"; "card", "" ]) (parts [ "하단", `String "<p>"; "card", `String "" ]);
  refuses "one name for two" (parts [ "card", `String "<p>"; "card", `String "<b>" ]);
  refuses "another kind of value" (parts [ "card", `Int 1 ])

let test_fixed_selection () =
  let seen = ref 0 in
  let rows = many ~least:2 ~most:2 (checked (fun value -> incr seen; Ok value) text) in
  let accept values = read rows "rows" (`List (List.map (fun value -> `String value) values)) in
  refuses "too few" (accept ["one"]);
  refuses "too many" (accept ["one"; "two"; "three"]);
  Alcotest.(check int) "invalid lengths never read an item" 0 !seen;
  refuses "a wide blank is not a value" (accept ["one"; "　 "]);
  refuses "invalid bytes after a non-blank" (accept ["one"; "two\xff"]);
  Alcotest.(check (result (list string) string)) "inclusive bounds, in order"
    (Ok ["two"; "one"]) (accept ["two"; "one"])

let test_choices () =
  let subject = one_of ["z", 3; "a", 1; "z", 7; "b", 2] in
  let shown = Yojson.Safe.Util.(schema subject |> member "enum" |> to_list |> List.map to_string) in
  Alcotest.(check (list string)) "each word is offered once in declaration order" ["z"; "a"; "b"] shown;
  let parse ids = read (many subject) "subjects" (`List (List.map (fun id -> `String id) ids)) in
  Alcotest.(check (result (list int) string)) "lookup uses the first meaning in answer order"
    (Ok [2; 3; 1]) (parse ["b"; "z"; "a"]);
  refuses "an unlisted word" (parse ["a"; "Z"])

(* A server starts no worker that lists a schema with a member twice. *)
let test_words_about_a_value () =
  match schema (told "the last words" (told "the first words" text)) with
  | `Assoc members ->
    let names = List.sort String.compare (List.map fst members) in
    Alcotest.(check (list string)) "every member once" (List.sort_uniq String.compare names) names;
    Alcotest.(check bool) "what is said last stays" true
      (List.assoc_opt "description" members = Some (`String "the last words"))
  | _ -> Alcotest.fail "the schema is no object"

let () =
  Alcotest.run "Add-on arguments"
    [ "edit",
      [ Alcotest.test_case "accepted values" `Quick test_edit
      ; Alcotest.test_case "refused values" `Quick test_refusals
      ; Alcotest.test_case "names that the caller chooses" `Quick test_names_of_the_caller
      ; Alcotest.test_case "fixed selection" `Quick test_fixed_selection
      ; Alcotest.test_case "indexed choices" `Quick test_choices
      ; Alcotest.test_case "words about a value" `Quick test_words_about_a_value
      ] ]
