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

let check_memo label expected actual =
  match actual with
  | None -> Alcotest.failf "%s: expected memo, got None" label
  | Some got ->
    Alcotest.(check string) (label ^ " author") expected.author got.author;
    Alcotest.(check bool) (label ^ " kind") true (expected.kind = got.kind);
    Alcotest.(check string) (label ^ " text") expected.text got.text

let test_parse_line_round_trips_every_marker_and_kind () =
  let samples =
    [ { author = "alpha"; kind = Agent_observation.Comment; text = "plain note" }
    ; { author = "alpha.1"; kind = Agent_observation.Decision; text = "keep: colon" }
    ; { author = "ci_bot-2"; kind = Agent_observation.Question; text = "why batch?" }
    ; { author = "reader"; kind = Agent_observation.Bookmark; text = "start here" }
    ]
  in
  List.iter
    (fun markers ->
      List.iter
        (fun memo ->
          let rendered = to_line markers memo in
          check_memo "explicit markers" memo (parse_line ~markers rendered);
          check_memo "indented auto-detect" memo (parse_line ("  \t" ^ rendered ^ "\r")))
        samples)
    known_markers;
  check_memo "explicit comment kind word"
    (plain "alpha" "explicit plain")
    (parse_line "// masc(alpha) comment: explicit plain")

let test_parse_line_rejects_non_memo_and_malformed_lines () =
  let rejected label line =
    match parse_line line with
    | None -> ()
    | Some got -> Alcotest.failf "%s: unexpectedly parsed %s" label (to_body got)
  in
  rejected "code string literal" "let s = \"masc(alpha): not a comment\"";
  rejected "unknown kind word" "// masc(alpha) todo: not in grammar";
  rejected "extra space before kind" "// masc(alpha)  decision: two spaces";
  rejected "empty author" "// masc(): hello";
  rejected "invalid author char" "// masc(al pha): hello";
  rejected "blank text" "// masc(alpha):    ";
  rejected "unclosed block comment" "(* masc(alpha): missing closer";
  rejected "broken block comment with closer in text"
    "(* masc(alpha): first *) let x = 1 (* second *)";
  rejected "multiline string" "// masc(alpha): first\n// masc(beta): second";
  Alcotest.(check bool) "wrong markers requested returns None" true
    (Option.is_none (parse_line ~markers:(Line "#") "// masc(alpha): wrong marker"))

let test_scan_content_is_bounded_and_honest () =
  let doc =
    String.concat "\n"
      [ "let a = 1"
      ; "  (* masc(alpha) decision: keep linear *)"
      ; "let b = \"masc(fake): string literal\""
      ; "# masc(beta) question: why two?"
      ; "// masc(gamma) bookmark: jump point"
      ]
  in
  let full = scan_content doc in
  Alcotest.(check bool) "full scan not truncated" false full.truncated;
  Alcotest.(check int) "three real memos found" 3 (List.length full.entries);
  let first = List.nth full.entries 0 in
  let second = List.nth full.entries 1 in
  let third = List.nth full.entries 2 in
  Alcotest.(check int) "first line" 2 first.line;
  Alcotest.(check string) "first author" "alpha" first.memo.author;
  Alcotest.(check bool) "first kind" true (first.memo.kind = Agent_observation.Decision);
  Alcotest.(check int) "second line" 4 second.line;
  Alcotest.(check string) "second author" "beta" second.memo.author;
  Alcotest.(check int) "third line" 5 third.line;
  Alcotest.(check string) "third author" "gamma" third.memo.author;
  let capped_entries = scan_content ~max_entries:2 doc in
  Alcotest.(check bool) "entry cap marks truncated" true capped_entries.truncated;
  Alcotest.(check int) "entry cap keeps two" 2 (List.length capped_entries.entries);
  let exact_entries = scan_content ~max_entries:3 doc in
  Alcotest.(check bool) "exact entry count not truncated" false exact_entries.truncated;
  let capped_lines = scan_content ~max_lines:3 doc in
  Alcotest.(check bool) "line cap marks truncated" true capped_lines.truncated;
  Alcotest.(check int) "line cap sees only line 2 memo" 1 (List.length capped_lines.entries);
  let cut_mid_line = scan_content ~max_bytes:25 "// masc(alpha): hello world full text" in
  Alcotest.(check bool) "byte cap marks truncated" true cut_mid_line.truncated;
  Alcotest.(check int) "byte cap does not emit half-cut memo" 0 (List.length cut_mid_line.entries)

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
    ; ( "parsing_and_scanning"
      , [ Alcotest.test_case "parse_line round trips every marker and kind" `Quick
            test_parse_line_round_trips_every_marker_and_kind
        ; Alcotest.test_case "parse_line rejects non-memo and malformed lines" `Quick
            test_parse_line_rejects_non_memo_and_malformed_lines
        ; Alcotest.test_case "scan_content is bounded and honest" `Quick
            test_scan_content_is_bounded_and_honest
        ] )
    ]
