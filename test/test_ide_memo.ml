(* The memo grammar: how a memo a writer composes is spelled. *)

open Ide_memo

let plain author text = { author; kind = Agent_observation.Comment; text }

let test_a_kind_word_names_the_kind () =
  let spelled label expected memo =
    Alcotest.(check string) label expected (to_body memo)
  in
  spelled "the plain comment carries no word" "masc(alpha): x" (plain "alpha" "x");
  spelled "question" "masc(alpha) question: why not batch this"
    { author = "alpha"; kind = Agent_observation.Question; text = "why not batch this" };
  spelled "decision" "masc(alpha) decision: batch later"
    { author = "alpha"; kind = Agent_observation.Decision; text = "batch later" };
  spelled "bookmark" "masc(ci.bot-2) bookmark: start here"
    { author = "ci.bot-2"; kind = Agent_observation.Bookmark; text = "start here" };
  spelled "the text keeps its own colons" "masc(a): see: this, and: that"
    (plain "a" "see: this, and: that")

let test_a_marker_goes_around_the_body () =
  Alcotest.(check string) "a line marker leads the body"
    "// masc(alpha): x"
    (to_line (Line "//") (plain "alpha" "x"));
  Alcotest.(check string) "a block marker encloses the body"
    "(* masc(alpha): x *)"
    (to_line (Block { opens = "(*"; closes = "*)" }) (plain "alpha" "x"))

let test_make_trims_the_text () =
  List.iter
    (fun kind ->
      match make ~author:"alpha" ~kind ~text:"  the text  " with
      | Error why -> Alcotest.failf "make refused %s" why
      | Ok t ->
        Alcotest.(check string) "trimmed" "the text" t.text;
        Alcotest.(check bool) "the kind is kept" true (t.kind = kind))
    Agent_observation.all_annotation_kinds

let test_make_refuses_what_one_line_cannot_hold () =
  let refused label ~author ~text =
    match make ~author ~kind:Agent_observation.Comment ~text with
    | Ok t -> Alcotest.failf "%s: made %s" label (to_body t)
    | Error _ -> ()
  in
  refused "author with a space" ~author:"al pha" ~text:"x";
  refused "author with a paren" ~author:"a)" ~text:"x";
  refused "empty author" ~author:"" ~text:"x";
  refused "empty text" ~author:"a" ~text:"   ";
  refused "two lines" ~author:"a" ~text:"one\ntwo"

let () =
  Alcotest.run "ide_memo"
    [ ( "writing"
      , [ Alcotest.test_case "a kind word names the kind" `Quick
            test_a_kind_word_names_the_kind
        ; Alcotest.test_case "a marker goes around the body" `Quick
            test_a_marker_goes_around_the_body
        ; Alcotest.test_case "make trims the text" `Quick test_make_trims_the_text
        ; Alcotest.test_case "make refuses what one line cannot hold" `Quick
            test_make_refuses_what_one_line_cannot_hold
        ] )
    ]
