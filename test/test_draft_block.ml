module B = Draft_block
module Md = Draft_block_markdown
module D3 = Draft_block_diff3

let ok_str = function
  | Ok v -> v
  | Error msg -> Alcotest.fail msg
;;

let ok_body = function
  | Ok v -> v
  | Error err -> Alcotest.fail (B.body_error_to_string err)
;;

let ok_md = function
  | Ok v -> v
  | Error err -> Alcotest.fail (Md.parse_error_to_string err)
;;

let is_keeper name =
  match Keeper_id.Keeper_name.to_string name with
  | "keeper-a" | "keeper-b" | "v1.2" -> true
  | _ -> false
;;

let txt s = [ B.Text s ]
let sample_att = "att_" ^ String.make 64 'a'

let test_ids_and_constructors () =
  let bid = B.Block_id.fresh () in
  Alcotest.(check bool)
    "fresh block id parses"
    true
    (Result.is_ok (B.Block_id.of_string (B.Block_id.to_string bid)));
  Alcotest.(check bool)
    "uppercase block id rejected"
    true
    (Result.is_error
       (B.Block_id.of_string
          (String.uppercase_ascii (B.Block_id.to_string bid))));
  Alcotest.(check bool)
    "non-uuid request id rejected"
    true
    (Result.is_error (B.Draft_request_id.of_string "req-1"));
  let read_media attachment =
    B.body_of_json (`Assoc [ "kind", `String "media"; "attachment", `String attachment ])
  in
  Alcotest.(check bool) "attachment id read" true (Result.is_ok (read_media sample_att));
  Alcotest.(check bool)
    "bare sha256 rejected"
    true
    (Result.is_error (read_media (String.make 64 'a')));
  Alcotest.(check bool)
    "uppercase attachment id rejected"
    true
    (Result.is_error (read_media ("att_" ^ String.make 64 'A')));
  let yt = B.Youtube_id.of_string "dQw4w9WgXcQ" |> ok_str in
  Alcotest.(check bool)
    "negative start_sec rejected"
    true
    (Result.is_error (B.youtube_embed ~start_sec:(-1) yt));
  Alcotest.(check bool)
    "short youtube id rejected"
    true
    (Result.is_error (B.Youtube_id.of_string "too_short"));
  Alcotest.(check bool)
    "empty bullets rejected"
    true
    (B.bullets [] = Error B.Empty_list);
  Alcotest.(check bool)
    "empty numbered rejected"
    true
    (B.numbered [] = Error B.Empty_list);
  Alcotest.(check bool)
    "empty checklist rejected"
    true
    (B.checklist [] = Error B.Empty_list);
  Alcotest.(check bool)
    "empty table header rejected"
    true
    (B.table ~header:[] ~rows:[] = Error B.No_columns);
  Alcotest.(check bool)
    "ragged table rejected"
    true
    (B.table ~header:[ txt "A"; txt "B" ] ~rows:[ [ txt "1" ] ]
     = Error (B.Column_count_mismatch { row = 0; expected = 2; actual = 1 }))
;;

let test_parse_inline_mentions () =
  let input =
    "Ask @alice and @keeper-b. Skip @@all, @@keeper-a, user@keeper-b, `@keeper-a`, and keep @keeper-b + @v1.2!"
  in
  let parsed = B.parse_inline ~is_keeper input in
  Alcotest.(check string) "lossless inline roundtrip" input (B.inline_to_string parsed);
  let mentions =
    B.mentions_of_inline parsed |> List.map Keeper_id.Keeper_name.to_string
  in
  Alcotest.(check (list string))
    "only valid distinct keepers extracted"
    [ "keeper-b"; "v1.2" ]
    mentions
;;

let test_markdown_roundtrip () =
  let att = Attachment_store.parse_id sample_att |> ok_str in
  let yt_id = B.Youtube_id.of_string "dQw4w9WgXcQ" |> ok_str in
  let yt = B.youtube_embed ~start_sec:42 yt_id |> ok_str in
  let doc : Md.doc_node list =
    [ { Md.body = B.heading ~level:B.H1 ~text:(txt "Title") |> ok_body; children = [] }
    ; { body = B.heading ~level:B.H2 ~text:(txt "Section") |> ok_body; children = [] }
    ; { body = B.heading ~level:B.H3 ~text:(txt "Sub") |> ok_body; children = [] }
    ; { body =
          B.paragraph
            (B.parse_inline ~is_keeper "Hello **world** `code` $$x^2$$ and @keeper-a")
          |> ok_body
      ; children = []
      }
    ; { body = B.bullets [ txt "one"; txt "two" ] |> ok_body; children = [] }
    ; { body = B.numbered [ txt "first"; txt "second" ] |> ok_body; children = [] }
    ; { body =
          B.checklist
            [ { checked = false; text = txt "todo" }
            ; { checked = true; text = txt "done" }
            ]
          |> ok_body
      ; children = []
      }
    ; { body =
          B.table
            ~header:[ txt "Key"; txt "Val" ]
            ~rows:[ [ txt "a"; txt "1" ]; [ txt "b"; txt "2" ] ]
          |> ok_body
      ; children = []
      }
    ; { body = B.code ~language:"ocaml" "let x = 1\nlet y = `a`" |> ok_body; children = [] }
    ; { body = B.quote (txt "Quoted wisdom") |> ok_body; children = [] }
    ; { body = B.callout ~tone:B.Note ~text:(txt "Note body") |> ok_body; children = [] }
    ; { body = B.callout ~tone:B.Warning ~text:(txt "Careful") |> ok_body; children = [] }
    ; { body = B.callout ~tone:B.Decision ~text:(txt "Agreed") |> ok_body; children = [] }
    ; { body = B.toggle ~summary:(txt "Details") |> ok_body
      ; children =
          [ { body = B.paragraph (txt "Inside toggle") |> ok_body; children = [] }
          ; { body = B.code ~language:"text" ":::toggle not a toggle\n:::" |> ok_body
            ; children = []
            }
          ]
      }
    ; { body = B.media ~attachment:att ~caption:(txt "Diagram 1") |> ok_body; children = [] }
    ; { body = B.youtube yt; children = [] }
    ; { body = B.math "\\sum_{i=1}^n i" |> ok_body; children = [] }
    ; { body = B.divider; children = [] }
    ]
  in
  let rendered = Md.render doc in
  let reparsed = Md.parse ~is_keeper rendered |> ok_md in
  Alcotest.(check bool)
    "full 14-kind markdown roundtrip exact"
    true
    (List.equal Md.equal_doc_node doc reparsed);
  (* Strict JSON roundtrip of every block body *)
  List.iter
    (fun (node : Md.doc_node) ->
       let decoded = B.body_of_json (B.body_to_json node.body) |> ok_str in
       Alcotest.(check bool) "json roundtrip" true (B.equal_body node.body decoded))
    doc
;;

let test_unsupported_markdown () =
  let cases =
    [ "html block", "<div>raw</div>", 1, Md.Html_block
    ; "inline html", "hello <span>world</span>", 1, Md.Inline_html
    ; "footnote ref", "Body[^1]\n\n[^1]: footnote", 1, Md.Footnote_definition
    ; "footnote def", "Intro\n\n[^1]: standalone footnote", 3, Md.Footnote_definition
    ; "nested list", "- outer\n  - inner", 1, Md.Nested_list
    ; "heading level 4", "#### Too Deep", 1, Md.Heading_level 4
    ; "mixed checklist", "- [x] done\n- plain", 1, Md.Mixed_list
    ; "unclosed toggle", ":::toggle Open\nhello", 1, Md.Unbalanced_toggle
    ; "stray toggle close", "hello\n:::", 2, Md.Unbalanced_toggle
    ; "nested blockquote", "> > nested", 1, Md.Nested_blockquote
    ]
  in
  List.iter
    (fun (label, md, expected_line, expected_structure) ->
       match Md.parse md with
       | Ok _ -> Alcotest.fail (label ^ " should have been rejected")
       | Error (Md.Unsupported_markdown { line; structure }) ->
         Alcotest.(check int) (label ^ " line") expected_line line;
         Alcotest.(check string)
           (label ^ " structure")
           (Md.unsupported_structure_to_string expected_structure)
           (Md.unsupported_structure_to_string structure)
       | Error err ->
         Alcotest.fail
           (label ^ " unexpected error: " ^ Md.parse_error_to_string err))
    cases
;;

let test_diff3_lines_table () =
  let merge base ours theirs = D3.merge_lines ~equal:String.equal ~base ~ours ~theirs in
  (* 1. Disjoint top and bottom edits *)
  Alcotest.(check bool)
    "disjoint edits merge cleanly"
    true
    (merge [ "a"; "b"; "c" ] [ "A"; "b"; "c" ] [ "a"; "b"; "C" ]
     = D3.Clean [ "A"; "b"; "C" ]);
  (* 2. Identical convergence *)
  Alcotest.(check bool)
    "identical edits converge cleanly"
    true
    (merge [ "a"; "b" ] [ "X"; "b" ] [ "X"; "b" ] = D3.Clean [ "X"; "b" ]);
  (* 3. Delete one line + edit another *)
  Alcotest.(check bool)
    "delete and disjoint edit merge cleanly"
    true
    (merge [ "a"; "b"; "c" ] [ "b"; "c" ] [ "a"; "b"; "C" ] = D3.Clean [ "b"; "C" ]);
  (* 4. Same line edited differently -> Conflict *)
  (match merge [ "a"; "b"; "c" ] [ "a"; "OURS"; "c" ] [ "a"; "THEIRS"; "c" ] with
   | D3.Conflict
       [ D3.G_same [ "a" ]
       ; D3.G_changed { base = [ "b" ]; ours = [ "OURS" ]; theirs = [ "THEIRS" ] }
       ; D3.G_same [ "c" ]
       ] -> ()
   | D3.Clean _ | D3.Conflict _ ->
     Alcotest.fail "expected single middle conflict hunk");
  (* 5. Delete vs modify -> Conflict *)
  (match merge [ "a"; "b" ] [ "b" ] [ "A"; "b" ] with
   | D3.Conflict
       [ D3.G_changed { base = [ "a" ]; ours = []; theirs = [ "A" ] }
       ; D3.G_same [ "b" ]
       ] -> ()
   | D3.Clean _ | D3.Conflict _ -> Alcotest.fail "expected delete/modify conflict");
  (* 6. Both insert different lines at same point -> Conflict *)
  (match merge [ "a"; "b" ] [ "a"; "x"; "b" ] [ "a"; "y"; "b" ] with
   | D3.Conflict
       [ D3.G_same [ "a" ]
       ; D3.G_changed { base = []; ours = [ "x" ]; theirs = [ "y" ] }
       ; D3.G_same [ "b" ]
       ] -> ()
   | D3.Clean _ | D3.Conflict _ -> Alcotest.fail "expected divergent insert conflict");
  (* 7. Both insert same line at same point -> Clean *)
  Alcotest.(check bool)
    "same insertion merges cleanly"
    true
    (merge [ "a"; "b" ] [ "a"; "x"; "b" ] [ "a"; "x"; "b" ] = D3.Clean [ "a"; "x"; "b" ])
;;

let test_diff3_block_rules () =
  (* Bullets disjoint merge *)
  let b0 = B.bullets [ txt "a"; txt "b"; txt "c" ] |> ok_body in
  let b1 = B.bullets [ txt "A"; txt "b"; txt "c" ] |> ok_body in
  let b2 = B.bullets [ txt "a"; txt "b"; txt "C" ] |> ok_body in
  (match D3.merge_body ~base:b0 ~ours:b1 ~theirs:b2 with
   | D3.Merged m ->
     Alcotest.(check bool)
       "bullets merged"
       true
       (B.equal_body m (B.bullets [ txt "A"; txt "b"; txt "C" ] |> ok_body))
   | D3.Overlap _ | D3.Kind_changed -> Alcotest.fail "expected bullets merge");
  (* Bullets invariant break (merged list becomes empty) -> Overlap *)
  let e0 = B.bullets [ txt "a"; txt "b" ] |> ok_body in
  let e1 = B.bullets [ txt "b" ] |> ok_body in
  let e2 = B.bullets [ txt "a" ] |> ok_body in
  (match D3.merge_body ~base:e0 ~ours:e1 ~theirs:e2 with
   | D3.Overlap _ -> ()
   | D3.Merged _ | D3.Kind_changed -> Alcotest.fail "empty merged list must overlap");
  (* Table ragged column count after merge -> Overlap *)
  let t0 = B.table ~header:[ txt "H1"; txt "H2" ] ~rows:[ [ txt "1"; txt "2" ] ] |> ok_body in
  let t_ours =
    B.table
      ~header:[ txt "H1"; txt "H2"; txt "H3" ]
      ~rows:[ [ txt "1"; txt "2"; txt "3" ] ]
    |> ok_body
  in
  let t_theirs =
    B.table
      ~header:[ txt "H1"; txt "H2" ]
      ~rows:[ [ txt "1"; txt "2" ]; [ txt "4"; txt "5" ] ]
    |> ok_body
  in
  (match D3.merge_body ~base:t0 ~ours:t_ours ~theirs:t_theirs with
   | D3.Overlap _ -> ()
   | D3.Merged _ | D3.Kind_changed -> Alcotest.fail "ragged table merge must overlap");
  (* Code block disjoint line edits + one-sided language update *)
  let c0 = B.code ~language:"ocaml" "let a = 1\nlet b = 2\nlet c = 3" |> ok_body in
  let c1 = B.code ~language:"ocaml" "let a = 10\nlet b = 2\nlet c = 3" |> ok_body in
  let c2 = B.code ~language:"ml" "let a = 1\nlet b = 2\nlet c = 30" |> ok_body in
  (match D3.merge_body ~base:c0 ~ours:c1 ~theirs:c2 with
   | D3.Merged m ->
     Alcotest.(check bool)
       "code block merged"
       true
       (B.equal_body
          m
          (B.code ~language:"ml" "let a = 10\nlet b = 2\nlet c = 30" |> ok_body))
   | D3.Overlap _ | D3.Kind_changed -> Alcotest.fail "expected code merge");
  (* Kind divergence -> Kind_changed *)
  let p0 = B.paragraph (txt "x") |> ok_body in
  let q1 = B.quote (txt "x") |> ok_body in
  let h2 = B.heading ~level:B.H2 ~text:(txt "x") |> ok_body in
  (match D3.merge_body ~base:p0 ~ours:q1 ~theirs:h2 with
   | D3.Kind_changed -> ()
   | D3.Merged _ | D3.Overlap _ -> Alcotest.fail "divergent kinds must return Kind_changed");
  (* One-sided kind change when other matches base -> Merged *)
  (match D3.merge_body ~base:p0 ~ours:q1 ~theirs:p0 with
   | D3.Merged m -> Alcotest.(check bool) "one-sided kind change succeeds" true (B.equal_body m q1)
   | D3.Overlap _ | D3.Kind_changed -> Alcotest.fail "expected one-sided kind change merge")
;;

let test_markdown_escapes_tables_and_links () =
  (* Regression cases from review 6132448849: backslash escapes, character
     entities, table code-span pipes, link destinations/titles, and toggle/callout
     markers must preserve exact cmarkit AST semantics across repeated roundtrips. *)
  let roundtrip_cases =
    [ "escaped ordered marker", "1\\. not a list"
    ; "escaped ordered paren marker", "1\\) not a list"
    ; "escaped heading marker", "\\# not a heading"
    ; "escaped bullet marker", "\\- not a bullet"
    ; "escaped plus bullet marker", "\\+ not a bullet"
    ; "escaped setext dash underline", "para\n\\---"
    ; "escaped setext eq underline", "para\n\\==="
    ; "escaped heading trailing hash", "# title \\#"
    ; "entity inline html", "x &lt;div&gt; y"
    ; "escaped inline html", "write \\<br> here"
    ; "escaped html block", "\\<div> block"
    ; "escaped toggle close", "\\:::"
    ; "escaped toggle open", "\\:::toggle not a toggle"
    ; "escaped blockquote list item", "> a\n> \\- b"
    ; "escaped callout marker", "> \\[!NOTE]\n> plain quote"
    ; "escaped bang before link", "see\\![x](http://a.com)"
    ; "escaped strikethrough and fence", "\\~~not strike\\~~ and \\~~~"
    ; "entities and escaped stars", "Tom &amp;copy; &#42;x&#42;"
    ; "escaped emphasis and underscores", "use \\*args and \\_x\\_"
    ; "intraword underscore preserved", "keep snake_case and @keeper-a intact"
    ; "table code span with pipe", "| Col |\n| --- |\n| `x\\|y` |"
    ; "table mixed code math autolink pipes", "| A | B | C |\n| --- | --- | --- |\n| `a|b` | $x|y$ | a \\| b |"
    ; "table escaped pipe in text", "| A | B |\n| --- | --- |\n| a \\| b | keep |"
    ; "link angled destination with space", "[x](<http://a.com/a b>)"
    ; "link title with escaped quotes", "[x](http://a.com \"say \\\"hi\\\"\")"
    ; "link single-quoted title with dquotes", "[x](http://a.com 'say \"hi\"')"
    ; "link destination with unbalanced paren", "[x](<http://a.com/a(b>)"
    ; "link bare escaped unbalanced paren", "[x](http://a.com/a\\(b)"
    ; "link destination with balanced parens", "[x](https://en.wikipedia.org/wiki/OCaml_(language))"
    ; "standalone media with escaped brackets", "![a \\[b\\]](/api/v1/attachments/" ^ sample_att ^ ")"
    ; "standalone media with balanced brackets", "![a [b]](/api/v1/attachments/" ^ sample_att ^ ")"
    ; "titled attachment image stays lossless", "![cap](/api/v1/attachments/" ^ sample_att ^ " \"my title\")"
    ; "all-space code span", "space ` ` here"
    ; "entity leading and trailing spaces", "&#32;lead and trail&#32;"
    ; "P3 normalized ordered list start", "5. five\n6. six"
    ; "P3 normalized loose list to tight", "- one\n\n- two"
    ; "P3 normalized table alignment", "| L | R |\n| :--- | ---: |\n| 1 | 2 |"
    ; "P3 normalized code info extra", "```ocaml title=demo\nlet a = 1\n```"
    ]
  in
  List.iter
    (fun (label, src) ->
       let nodes1 = Md.parse ~is_keeper src |> ok_md in
       let rendered1 = Md.render nodes1 in
       let nodes2 = Md.parse ~is_keeper rendered1 |> ok_md in
       let rendered2 = Md.render nodes2 in
       let nodes3 = Md.parse ~is_keeper rendered2 |> ok_md in
       let rendered3 = Md.render nodes3 in
       Alcotest.(check bool)
         (label ^ " nodes stable pass 1->2")
         true
         (List.equal Md.equal_doc_node nodes1 nodes2);
       Alcotest.(check bool)
         (label ^ " nodes stable pass 2->3")
         true
         (List.equal Md.equal_doc_node nodes2 nodes3);
       Alcotest.(check string)
         (label ^ " rendered idempotent pass 1->2")
         rendered1
         rendered2;
       Alcotest.(check string)
         (label ^ " rendered idempotent pass 2->3")
         rendered2
         rendered3)
    roundtrip_cases;
  (* Regression cases from review 6133583941: bare URLs and plain prose must
     roundtrip byte-for-byte verbatim with zero spurious backslashes so GFM
     autolinks (marked@18.0.3 gfm:true) keep exact href targets. *)
  let verbatim_cases =
    [ "bare url query ampersand", "https://github.com/o/r/pulls?q=is%3Apr&sort=updated"
    ; "bare url leading underscore path", "https://example.com/_next/static/app.js"
    ; "bare url trailing underscore", "https://en.wikipedia.org/wiki/Foo_(bar)_"
    ; "bare url dollar and brackets", "https://x.com/a?b=$ref[0]"
    ; "bare url trailing bang", "done https://x.com/yay!"
    ; "bare www url query ampersand", "www.example.com/?a=1&b=2"
    ; "bullet bare url double underscore", "- https://claude.ai/_x/__init__.py"
    ; "prose brackets", "[대괄호]"
    ; "prose ampersand", "AT&T"
    ; "prose hash", "C#"
    ; "heading hash", "# C#"
    ; "prose dollar", "$5"
    ; "prose less than", "5 < 6"
    ; "explicit link query ampersand", "[PRs](https://github.com/o/r/pulls?q=is%3Apr&sort=updated)"
    ; "explicit link title ampersand", "[x](http://a.com \"AT&T\")"
    ; "table bare url", "| Url |\n| --- |\n| https://github.com/o/r/pulls?q=is%3Apr&sort=updated |"
    ; "callout bare url", "> [!NOTE]\n> https://example.com/_next/static/app.js"
    ]
  in
  List.iter
    (fun (label, src) ->
       let nodes1 = Md.parse ~is_keeper src |> ok_md in
       let rendered1 = Md.render nodes1 in
       Alcotest.(check string) (label ^ " verbatim pass 1") src rendered1;
       let nodes2 = Md.parse ~is_keeper rendered1 |> ok_md in
       let rendered2 = Md.render nodes2 in
       Alcotest.(check string) (label ^ " verbatim pass 2") src rendered2;
       Alcotest.(check bool)
         (label ^ " nodes exact")
         true
         (List.equal Md.equal_doc_node nodes1 nodes2))
    verbatim_cases;
  (* Specifically verify code span pipe inside table never grows backslashes *)
  let tbl1 = Md.parse "| Col |\n| --- |\n| `x\\|y` |" |> ok_md in
  let tbl_md1 = Md.render tbl1 in
  let tbl_md2 = Md.render (Md.parse tbl_md1 |> ok_md) in
  let tbl_md3 = Md.render (Md.parse tbl_md2 |> ok_md) in
  Alcotest.(check string) "table code span pass 1" "| Col |\n| --- |\n| `x\\|y` |" tbl_md1;
  Alcotest.(check string) "table code span pass 2" tbl_md1 tbl_md2;
  Alcotest.(check string) "table code span pass 3" tbl_md1 tbl_md3;
  (* Verify escaped emphasis stays plain Text (not Emphasis) when reparsed by cmarkit *)
  let esc_nodes = Md.parse "use \\*args and \\_x\\_" |> ok_md in
  let esc_md = Md.render esc_nodes in
  let esc_doc = Cmarkit.Doc.of_string ~strict:false esc_md in
  let has_emphasis =
    let rec walk_inline = function
      | Cmarkit.Inline.Emphasis _ | Cmarkit.Inline.Strong_emphasis _ -> true
      | Cmarkit.Inline.Inlines (items, _) -> List.exists walk_inline items
      | _ -> false
    in
    match Cmarkit.Doc.block esc_doc with
    | Cmarkit.Block.Paragraph (p, _) -> walk_inline (Cmarkit.Block.Paragraph.inline p)
    | _ -> true
  in
  Alcotest.(check bool) "escaped underscores must not turn into emphasis" false has_emphasis;
  (* Verify Setext heading containing a hard break is rejected by AST roundtrip guard *)
  match Md.parse "Line1  \nLine2\n===" with
  | Error (Md.Unsupported_markdown { structure = Md.Lossy_roundtrip; _ }) -> ()
  | Ok _ -> Alcotest.fail "Setext heading with hard break must be rejected as Lossy_roundtrip"
  | Error err ->
    Alcotest.fail ("expected Lossy_roundtrip, got: " ^ Md.parse_error_to_string err)
;;

let () =
  Alcotest.run
    "draft_block"
    [ ( "constructors"
      , [ Alcotest.test_case "ids and smart constructors" `Quick test_ids_and_constructors
        ; Alcotest.test_case "inline mention parsing" `Quick test_parse_inline_mentions
        ] )
    ; ( "markdown"
      , [ Alcotest.test_case "14-kind roundtrip and JSON" `Quick test_markdown_roundtrip
        ; Alcotest.test_case "strict unsupported structures" `Quick test_unsupported_markdown
        ; Alcotest.test_case "escapes, entities, table code spans, links & AST guard" `Quick
            test_markdown_escapes_tables_and_links
        ] )
    ; ( "diff3"
      , [ Alcotest.test_case "line diff3 table" `Quick test_diff3_lines_table
        ; Alcotest.test_case "block merge rules" `Quick test_diff3_block_rules
        ] )
    ]
;;
