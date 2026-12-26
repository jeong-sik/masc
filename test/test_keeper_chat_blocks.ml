module B = Masc.Keeper_chat_blocks

let yojson_testable =
  Alcotest.testable
    (fun fmt json -> Format.fprintf fmt "%s" (Yojson.Safe.to_string json))
    ( = )

let dropped_reason_testable =
  Alcotest.testable
    (fun fmt reason -> Format.pp_print_string fmt (B.dropped_http_url_reason_to_string reason))
    ( = )

let blocks_to_json_list blocks =
  match B.blocks_to_yojson blocks with
  | `List items -> items
  | _ -> []

let test_plain_text_becomes_escaped_text_block () =
  let blocks = B.parse_text_to_blocks "hello <world>" in
  Alcotest.(check int) "one block" 1 (List.length blocks);
  Alcotest.(check (list yojson_testable))
    "escaped html"
    [ `Assoc [ ("t", `String "p"); ("html", `String "hello &lt;world&gt;") ] ]
    (blocks_to_json_list blocks)

(* The timeline draws text as text. What a Keeper writes as a list reaches
   it as a list. *)
let test_a_document_names_its_lists_and_callouts () =
  let block kind field value = `Assoc [ ("t", `String kind); (field, value) ] in
  let line text = block "p" "html" (`String text) in
  let read text = blocks_to_json_list ((B.parse_document (String.concat "\n" text)).outlined ()) in
  let check label expected text =
    Alcotest.(check (list yojson_testable)) label expected (read text)
  in
  check "headings, bullets, a callout and what stays a line"
    [ block "h4" "html" (`String "결과")
    ; line "세 가지예요."
    ; block "ul" "items"
        (`List [ `String "첫째 &lt;b&gt;\n이어서"; `String "둘째\n- 안쪽\n  - 더 안쪽"; `String "[ ] 할 일" ])
    ; line "1. 번호"
    ; `Assoc
        [ ("t", `String "callout"); ("html", `String "배포 전이에요.\n- 확인 필요")
        ; ("severity", `String "warn") ]
    ; line "&gt; 그냥 인용"
    ]
    [ "## 결과 ##"; "세 가지예요."; "- 첫째 <b>"; "  이어서"; "- 둘째"; "  - 안쪽"; "    - 더 안쪽"
    ; "- [ ] 할 일"; ""; "1. 번호"; ""; "> [!WARNING]"; "> 배포 전이에요."; "> - 확인 필요"; ""
    ; "> 그냥 인용" ];
  let kept = "- ![그림](https://example.com/a.png)\n\n-\n\n#\n\n> [!NOTE]" in
  Alcotest.(check (list yojson_testable)) "an image stays an image, and nothing empty is drawn"
    (blocks_to_json_list (B.parse_text_to_blocks kept))
    (blocks_to_json_list ((B.parse_document kept).outlined ()));
  Alcotest.(check (list yojson_testable)) "a chat keeps the Markdown lines it renders"
    [ line "- 첫째"; line "- 둘째" ]
    (blocks_to_json_list (B.parse_text_to_blocks "- 첫째\n- 둘째"));
  let rows = ["# 결과"; ""; "- 첫째"; "  이어서"; "- 둘째"; "";
              "> [!NOTE]"; "> 확인"; ""; "| 지표 |"; "| --- |"; "| 34 |"] in
  let expected = read rows in
  List.iter (fun delimiter ->
    let source = String.concat delimiter rows in
    let parsed = B.parse_document source in
    Alcotest.(check (list yojson_testable)) "the stored projection retains the chat lines"
      (blocks_to_json_list (B.parse_text_to_blocks source)) (blocks_to_json_list parsed.written);
    Alcotest.(check (list yojson_testable)) "a heading cannot swallow the table that follows"
      expected (blocks_to_json_list (parsed.outlined ())))
    ["\r"; "\r\n"]

let test_markdown_image_and_surrounding_text () =
  let blocks = B.parse_text_to_blocks "before ![alt text](https://example.com/a.png) after" in
  Alcotest.(check (list yojson_testable))
    "image with surrounding text"
    [
      `Assoc [ ("t", `String "p"); ("html", `String "before ") ];
      `Assoc
        [
          ("t", `String "image");
          ("src", `String "https://example.com/a.png");
          ("cap", `String "alt text");
        ];
      `Assoc [ ("t", `String "p"); ("html", `String " after") ];
    ]
    (blocks_to_json_list blocks)

let test_bare_image_url_on_own_line () =
  let blocks = B.parse_text_to_blocks "https://example.com/screen.webp" in
  Alcotest.(check (list yojson_testable))
    "image block"
    [ `Assoc [ ("t", `String "image"); ("src", `String "https://example.com/screen.webp") ] ]
    (blocks_to_json_list blocks)

let test_standalone_non_image_url_becomes_link () =
  let blocks = B.parse_text_to_blocks "https://example.com/post" in
  Alcotest.(check (list yojson_testable))
    "link block"
    [
      `Assoc
        [
          ("t", `String "link");
          ("url", `String "https://example.com/post");
          ("title", `String "example.com");
          ("meta", `String "example.com");
        ];
    ]
    (blocks_to_json_list blocks)

let test_inline_url_stays_in_text () =
  let blocks = B.parse_text_to_blocks "See https://example.com for more." in
  Alcotest.(check (list yojson_testable))
    "text block keeps inline url"
    [ `Assoc [ ("t", `String "p"); ("html", `String "See https://example.com for more.") ] ]
    (blocks_to_json_list blocks)

let test_code_fence_becomes_code_block () =
  let blocks = B.parse_text_to_blocks "before\n```OCaml\nlet x = 1 < 2\n```\nafter" in
  Alcotest.(check (list yojson_testable))
    "code block with surrounding text"
    [
      `Assoc [ ("t", `String "p"); ("html", `String "before") ];
      `Assoc
        [
          ("t", `String "code");
          ("html", `String "let x = 1 &lt; 2");
          ("cap", `String "ocaml");
          ("source", `String "let x = 1 < 2");
        ];
      `Assoc [ ("t", `String "p"); ("html", `String "after") ];
    ]
    (blocks_to_json_list blocks)

let test_code_fence_preserves_markdown_image_literal () =
  let blocks =
    B.parse_text_to_blocks "```md\n![alt](https://example.com/a.png)\n```"
  in
  Alcotest.(check (list yojson_testable))
    "image syntax inside code stays code"
    [
      `Assoc
        [
          ("t", `String "code");
          ("html", `String "![alt](https://example.com/a.png)");
          ("cap", `String "md");
          ("source", `String "![alt](https://example.com/a.png)");
        ];
    ]
    (blocks_to_json_list blocks)

let test_reference_images_use_document_definitions_across_code () =
  let blocks =
    B.parse_text_to_blocks
      {|
![앞 이미지][after]

[before]: https://example.com/before.png

```md
![literal][after]
[after]: https://example.com/inside-code.png
```

![뒤 이미지][before]

[after]: https://example.com/after.png
[before]: https://example.com/duplicate.png
|}
  in
  let images_and_code =
    List.filter_map
      (function
        | B.Image { src; cap; _ } -> Some (`Image (src, cap))
        | B.Code { source = Some source; _ } -> Some (`Code source)
        | _ -> None)
      blocks
  in
  match images_and_code with
  | [ `Image (before_code, cap_before); `Code code; `Image (after_code, cap_after) ] ->
      Alcotest.(check (pair string (option string))) "reference to the later definition"
        ("https://example.com/after.png", Some "앞 이미지") (before_code, cap_before);
      Alcotest.(check string) "reference syntax and definition inside the fence stay code"
        "![literal][after]\n[after]: https://example.com/inside-code.png" code;
      Alcotest.(check (pair string (option string))) "first definition across the fence wins"
        ("https://example.com/before.png", Some "뒤 이미지") (after_code, cap_after)
  | _ -> Alcotest.fail "expected image, code, image in source order"

let test_mermaid_fence_becomes_mermaid_block () =
  let blocks = B.parse_text_to_blocks "```mermaid\ngraph TD\nA-->B\n```" in
  Alcotest.(check (list yojson_testable))
    "mermaid block"
    [
      `Assoc
        [
          ("t", `String "mermaid");
          ("source", `String "graph TD\nA-->B");
        ];
    ]
    (blocks_to_json_list blocks)

let test_commonmark_fences_and_diagram_tags () =
  (* Tilde fences, 4-backtick fences, info options, and pele diagram tags *)
  let blocks =
    B.parse_text_to_blocks
      "~~~alphatex rhythm\n:4 C4 D4\n~~~\n\n````md\n```inner```\n````\n\n```math\n![a](https://example.com/a.png)\n```\n\n```pele\ngraph LR\nA-->B\n```"
  in
  Alcotest.(check (list yojson_testable))
    "commonmark fences + pele"
    [
      `Assoc
        [
          ("t", `String "code");
          ("html", `String ":4 C4 D4");
          ("cap", `String "alphatex");
          ("source", `String ":4 C4 D4");
        ];
      `Assoc
        [
          ("t", `String "code");
          ("html", `String "```inner```");
          ("cap", `String "md");
          ("source", `String "```inner```");
        ];
      `Assoc
        [
          ("t", `String "code");
          ("html", `String "![a](https://example.com/a.png)");
          ("cap", `String "math");
          ("source", `String "![a](https://example.com/a.png)");
        ];
      `Assoc
        [
          ("t", `String "mermaid");
          ("source", `String "graph LR\nA-->B");
        ];
    ]
    (blocks_to_json_list blocks)

let test_multiple_images_and_text_lines () =
  let blocks = B.parse_text_to_blocks "intro\n![a](https://x.com/1.jpg)\nhttps://x.com/2.gif\noutro" in
  Alcotest.(check (list yojson_testable))
    "mixed blocks in order"
    [
      `Assoc [ ("t", `String "p"); ("html", `String "intro") ];
      `Assoc [ ("t", `String "image"); ("src", `String "https://x.com/1.jpg"); ("cap", `String "a") ];
      `Assoc [ ("t", `String "image"); ("src", `String "https://x.com/2.gif") ];
      `Assoc [ ("t", `String "p"); ("html", `String "outro") ];
    ]
    (blocks_to_json_list blocks)

let test_empty_lines_ignored () =
  let blocks = B.parse_text_to_blocks "line1\n\nline2" in
  Alcotest.(check int) "two blocks" 2 (List.length blocks);
  Alcotest.(check (list string)) "text order"
    [ "line1"; "line2" ]
    (List.map
       (fun block ->
          match B.block_to_yojson block with
          | `Assoc fields -> (
              match List.assoc_opt "html" fields with
              | Some (`String s) -> s
              | _ -> "")
          | _ -> "")
       blocks)

let test_link_without_www () =
  let blocks = B.parse_text_to_blocks "https://www.example.com/post" in
  Alcotest.(check (list yojson_testable))
    "www stripped"
    [
      `Assoc
        [
          ("t", `String "link");
          ("url", `String "https://www.example.com/post");
          ("title", `String "example.com");
          ("meta", `String "example.com");
        ];
    ]
    (blocks_to_json_list blocks)

(* The uri library ends both hosts early, and a browser does not. *)
let test_link_title_never_names_another_server () =
  List.iter
    (fun url ->
       Alcotest.(check (list yojson_testable))
         "the title is the whole address"
         [ `Assoc
             [ ("t", `String "link")
             ; ("url", `String url)
             ; ("title", `String url)
             ; ("meta", `String url)
             ]
         ]
         (blocks_to_json_list (B.parse_text_to_blocks url)))
    [ "https://192.0.2.7.example.org/plan"; "https://example.com\u{3002}example.org/plan" ]

let test_blocks_of_yojson_roundtrip () =
  let original = B.parse_text_to_blocks "text\n![a](https://x.com/a.png)\nhttps://x.com/post" in
  let json = B.blocks_to_yojson original in
  match B.blocks_of_yojson json with
  | Some parsed ->
    Alcotest.(check int) "roundtrip length" (List.length original) (List.length parsed);
    Alcotest.(check (list yojson_testable))
      "roundtrip json"
      (blocks_to_json_list original)
      (blocks_to_json_list parsed)
  | None -> Alcotest.fail "blocks_of_yojson rejected valid blocks"

let test_code_block_roundtrip () =
  let original =
    [ B.Code { cap = Some "sh"; html = "echo &lt;ok&gt;"; source = Some "echo <ok>" } ]
  in
  match B.blocks_of_yojson (B.blocks_to_yojson original) with
  | Some parsed ->
    Alcotest.(check (list yojson_testable))
      "code roundtrip json"
      (blocks_to_json_list original)
    (blocks_to_json_list parsed)
  | None -> Alcotest.fail "blocks_of_yojson rejected valid code block"

let test_dashboard_rich_blocks_roundtrip () =
  let original =
    [
      B.Heading { html = "Plan" };
      B.Unordered_list { items = [ "one"; "two" ] };
      B.Callout { severity = Some B.Severity_warn; html = "check this" };
      B.Table
        {
          head =
            [
              B.Cell_text "name";
              B.Cell_value { v = "count"; num = Some true; muted = None };
            ];
          rows = [ [ B.Cell_text "alpha"; B.Cell_text "2" ] ];
        };
      B.Mermaid { source = "graph TD\nA-->B"; caption = Some "flow" };
      B.Svg { svg = "<svg></svg>"; cap = Some "mark" };
      B.Voice
        {
          secs = Some 3.5;
          wave = Some [ 0.1; 0.8 ];
          via = Some "tts";
          size = Some "24 KB";
          transcript = Some "hello";
          src = Some "https://example.com/a.mp3";
        };
      B.Attach
        {
          name = "clip.mp4";
          dims = Some "1920x1080";
          src = Some "https://example.com/clip.mp4";
          svg = None;
          ph = None;
          via = Some "gate";
          size = Some "8 MB";
          data = None;
          mime_type = Some "video/mp4";
          size_bytes = Some 42;
          kind = Some "video";
        };
      B.Trace
        {
          omitted = 0;
          trace =
            [
              B.Trace_think
                {
                  text = "checking";
                  content_withheld = false;
                  ts = Some "2026-07-01T00:00:00Z";
                  agent_core_block_index = Some 0;
                };
              B.Trace_tool
                {
                  name = "keeper_tasks_list";
                  tool_call_id = Some "provider-1";
                  execution_id =
                    Some (Ids.Execution_id.of_string "exec-1");
                  status = Some B.Trace_tool_ok;
                  dur = Some "2ms";
                  args = Some (`Assoc [ ("limit", `Int 5) ]);
                  result = Some (`Assoc [ ("ok", `Bool true) ]);
                  ts = Some "2026-07-01T00:00:01Z";
                  agent_core_block_index = Some 1;
                };
              B.Trace_reason
                {
                  text = "done";
                  detail = Some "visible";
                  ts = Some "2026-07-01T00:00:02Z";
                };
            ];
        };
    ]
  in
  match B.blocks_of_yojson (B.blocks_to_yojson original) with
  | Some parsed ->
    Alcotest.(check (list yojson_testable))
      "dashboard rich block json"
      (blocks_to_json_list original)
      (blocks_to_json_list parsed)
  | None -> Alcotest.fail "blocks_of_yojson rejected valid dashboard rich blocks"

let test_trace_decoder_accepts_dashboard_fallbacks () =
  let json =
    `List
      [ `Assoc
          [ ("t", `String "trace")
          ; ( "trace"
            , `List
                [ `Assoc
                    [ ("kind", `String "think")
                    ; ("text", `String "thinking")
                    ; ("agent_coreBlockIndex", `Int 7)
                    ]
                ; `Assoc
                    [ ("kind", `String "tool")
                    ; ("name", `String "keeper_tasks_list")
                    ; ("status", `String "paused")
                    ; ("agent_coreBlockIndex", `Int 8)
                    ]
                ] )
          ]
      ]
  in
  match B.blocks_of_yojson json with
  | Some
      [ B.Trace
          { omitted = 0
          ; trace =
              [ B.Trace_think { agent_core_block_index = Some 7; _ }
              ; B.Trace_tool { status = None; agent_core_block_index = Some 8; _ }
              ]
          }
      ] -> ()
  | Some _ -> Alcotest.fail "unexpected trace block shape"
  | None -> Alcotest.fail "trace decoder rejected dashboard-compatible fields"

let test_non_http_markdown_image_becomes_text () =
  let blocks = B.parse_text_to_blocks "before ![alt](ftp://example.com/a.png) after" in
  Alcotest.(check (list yojson_testable))
    "non-http markdown image falls back to escaped text fragments"
    [
      `Assoc [ ("t", `String "p"); ("html", `String "before ") ];
      `Assoc [ ("t", `String "p"); ("html", `String "![alt](ftp://example.com/a.png)") ];
      `Assoc [ ("t", `String "p"); ("html", `String " after") ];
    ]
    (blocks_to_json_list blocks)

let test_cmarkit_image_balanced_parens_and_inline_code () =
  let wiki_blocks =
    B.parse_text_to_blocks
      "before ![wiki](https://en.wikipedia.org/wiki/Foo_(bar).png) after"
  in
  Alcotest.(check (list yojson_testable))
    "balanced parens in markdown image URL preserved"
    [
      `Assoc [ ("t", `String "p"); ("html", `String "before ") ];
      `Assoc
        [
          ("t", `String "image");
          ("src", `String "https://en.wikipedia.org/wiki/Foo_(bar).png");
          ("cap", `String "wiki");
        ];
      `Assoc [ ("t", `String "p"); ("html", `String " after") ];
    ]
    (blocks_to_json_list wiki_blocks);
  let inline_code_blocks =
    B.parse_text_to_blocks "See `![alt](https://example.com/a.png)` literal"
  in
  Alcotest.(check (list yojson_testable))
    "image syntax inside inline code span stays literal text"
    [
      `Assoc
        [
          ("t", `String "p");
          ("html", `String "See `![alt](https://example.com/a.png)` literal");
        ];
    ]
    (blocks_to_json_list inline_code_blocks)

let test_non_http_bare_url_becomes_text () =
  let blocks = B.parse_text_to_blocks "ftp://example.com/a.png" in
  Alcotest.(check (list yojson_testable))
    "non-http bare url falls back to escaped text"
    [ `Assoc [ ("t", `String "p"); ("html", `String "ftp://example.com/a.png") ] ]
    (blocks_to_json_list blocks)

let test_case_insensitive_standalone_url () =
  let blocks = B.parse_text_to_blocks "HTTPS://EXAMPLE.COM/IMG.PNG" in
  Alcotest.(check (list yojson_testable))
    "uppercase scheme and extension are accepted"
    [ `Assoc [ ("t", `String "image"); ("src", `String "HTTPS://EXAMPLE.COM/IMG.PNG") ] ]
    (blocks_to_json_list blocks)

let test_query_string_stripped_for_extension_check () =
  let blocks = B.parse_text_to_blocks "https://example.com/a.png?w=100" in
  Alcotest.(check (list yojson_testable))
    "query string does not prevent image detection"
    [ `Assoc [ ("t", `String "image"); ("src", `String "https://example.com/a.png?w=100") ] ]
    (blocks_to_json_list blocks)

let test_redacted_http_url_opt_reports_drop_reason () =
  let drops = ref [] in
  let on_drop reason = drops := reason :: !drops in
  Alcotest.(check (option string))
    "http accepted"
    (Some "https://example.com/a.png")
    (B.redacted_http_url_opt ~on_drop "https://example.com/a.png");
  Alcotest.(check (list dropped_reason_testable)) "no drop" [] !drops;
  Alcotest.(check (option string))
    "ftp dropped"
    None
    (B.redacted_http_url_opt ~on_drop "ftp://example.com/a.png");
  Alcotest.(check (list dropped_reason_testable))
    "unsupported scheme recorded"
    [ B.Unsupported_scheme "ftp" ]
    !drops;
  drops := [];
  Alcotest.(check (option string))
    "missing scheme dropped"
    None
    (B.redacted_http_url_opt ~on_drop "example.com/a.png");
  Alcotest.(check (list dropped_reason_testable))
    "missing scheme recorded"
    [ B.Missing_scheme ]
    !drops

(* The uri library raises on a host that starts with more digits than an int
   holds. A reply is split into blocks while it is stored, so that raise lost
   the whole reply. *)
let test_unreadable_link_stays_text () =
  let unreadable = "https://99999999999999999999.example.com/a.png" in
  let text html = `Assoc [ ("t", `String "p"); ("html", `String html) ] in
  Alcotest.(check (list yojson_testable))
    "a line holding only the link, and a picture at the link"
    [ text "done"; text unreadable; text ("![a](" ^ unreadable ^ ")") ]
    (blocks_to_json_list
       (B.parse_text_to_blocks ("done\n\n" ^ unreadable ^ "\n\n![a](" ^ unreadable ^ ")")));
  let drops = ref [] in
  Alcotest.(check (option string))
    "the link is dropped, not raised" None
    (B.redacted_http_url_opt ~on_drop:(fun reason -> drops := reason :: !drops) unreadable);
  Alcotest.(check (list dropped_reason_testable))
    "its host is the reason" [ B.Invalid_authority ] !drops

(* Garbage flows through the option-based checks as an ordinary value: nothing
   is silently classified as valid. *)
let test_url_helpers_are_total_on_garbage () =
  let garbage = "\x00 not a uri \xff%%%" in
  let drops = ref [] in
  let on_drop reason = drops := reason :: !drops in
  Alcotest.(check (option string))
    "garbage url is dropped, not raised"
    None
    (B.redacted_http_url_opt ~on_drop garbage);
  Alcotest.(check (list dropped_reason_testable))
    "garbage drops as missing scheme"
    [ B.Missing_scheme ]
    !drops

let test_blocks_of_yojson_rejects_malformed () =
  Alcotest.(check bool) "not a list" true (B.blocks_of_yojson (`String "x") = None);
  Alcotest.(check bool) "empty list" true (B.blocks_of_yojson (`List []) = None);
  Alcotest.(check bool) "unknown tag"
    true
    (B.blocks_of_yojson (`List [ `Assoc [ ("t", `String "unknown") ] ]) = None)

let test_status_block_roundtrip () =
  let original = [ B.Status { kind = B.Awaiting_gate_approval } ] in
  match B.blocks_of_yojson (B.blocks_to_yojson original) with
  | Some [ B.Status { kind = B.Awaiting_gate_approval } ] -> ()
  | Some _ -> Alcotest.fail "status block changed shape across round-trip"
  | None -> Alcotest.fail "blocks_of_yojson rejected valid status block"

let test_continuation_status_block_roundtrip () =
  let original = [ B.Status { kind = B.Continuation_checkpoint } ] in
  match B.blocks_of_yojson (B.blocks_to_yojson original) with
  | Some [ B.Status { kind = B.Continuation_checkpoint } ] -> ()
  | Some _ ->
    Alcotest.fail "continuation status block changed shape across round-trip"
  | None ->
    Alcotest.fail "blocks_of_yojson rejected valid continuation status block"

let test_continuation_status_connector_text () =
  Alcotest.(check string)
    "continuation status connector text"
    "작업이 체크포인트에 저장되었습니다. 다음 주기에 이어서 처리합니다."
    (B.status_kind_connector_text B.Continuation_checkpoint)

(* The thinking block wire shape is the contract the dashboard
   schema mirrors (t=thinking, content required, redacted omitted when
   false). Pin it so a drift breaks here. *)
let test_thinking_block_roundtrip () =
  let original = [ B.Thinking { content = "considering options"; redacted = false } ] in
  Alcotest.(check (list yojson_testable))
    "thinking block json shape (redacted false omitted)"
    [ `Assoc [ ("t", `String "thinking"); ("content", `String "considering options") ] ]
    (blocks_to_json_list original);
  match B.blocks_of_yojson (B.blocks_to_yojson original) with
  | Some parsed ->
    Alcotest.(check (list yojson_testable))
      "thinking roundtrip json"
      (blocks_to_json_list original)
      (blocks_to_json_list parsed)
  | None -> Alcotest.fail "blocks_of_yojson rejected valid thinking block"

let test_redacted_thinking_block_roundtrip () =
  (* Signature-only RedactedThinking: content is an empty string and redacted is emitted
     so the dashboard renders a placeholder rather than an empty card. *)
  let original = [ B.Thinking { content = ""; redacted = true } ] in
  Alcotest.(check (list yojson_testable))
    "redacted thinking block json shape"
    [ `Assoc
        [ ("t", `String "thinking"); ("content", `String ""); ("redacted", `Bool true) ]
    ]
    (blocks_to_json_list original);
  (match B.blocks_of_yojson (B.blocks_to_yojson original) with
   | Some [ B.Thinking { content = ""; redacted = true } ] -> ()
   | _ -> Alcotest.fail "redacted thinking block should roundtrip with redacted=true")

let test_redacted_thinking_block_encoder_scrubs_smuggled_content () =
  (* A caller-side bug could build [Thinking { content = <real text>; redacted
     = true }]. The encoder must never emit that content on the wire just
     because the in-memory record carries it - [redacted] is a promise that
     no reasoning text crosses this boundary. *)
  let original = [ B.Thinking { content = "leaked reasoning"; redacted = true } ] in
  Alcotest.(check (list yojson_testable))
    "redacted thinking with smuggled content is scrubbed to empty on encode"
    [ `Assoc
        [ ("t", `String "thinking"); ("content", `String ""); ("redacted", `Bool true) ]
    ]
    (blocks_to_json_list original)

let test_redacted_thinking_block_decoder_scrubs_smuggled_content () =
  (* A legacy writer, hand-crafted payload, or replayed record could carry
     [redacted=true] alongside non-empty content. The decoded in-memory value
     must never expose that text just because the JSON did. *)
  match
    B.blocks_of_yojson
      (`List
         [ `Assoc
             [ ("t", `String "thinking")
             ; ("content", `String "leaked reasoning")
             ; ("redacted", `Bool true)
             ]
         ])
  with
  | Some [ B.Thinking { content = ""; redacted = true } ] -> ()
  | _ ->
    Alcotest.fail "decoder must scrub non-empty content when redacted=true, not preserve it"

let test_thinking_block_requires_content () =
  Alcotest.(check bool) "missing content rejected"
    true
    (B.blocks_of_yojson
       (`List [ `Assoc [ ("t", `String "thinking"); ("redacted", `Bool true) ] ])
     = None)

let withheld_think_trace steps = [ B.Trace { trace = steps; omitted = 0 } ]

let test_withheld_think_step_roundtrip () =
  (* The public autonomous projection admits the step and its timestamp with no
     reasoning text. The flag is what states that, so it has to
     survive the wire in both directions. *)
  let original =
    withheld_think_trace
      [ B.Trace_think
          { text = ""
          ; content_withheld = true
          ; ts = Some "2026-08-04T00:00:00Z"
          ; agent_core_block_index = None
          }
      ]
  in
  Alcotest.(check (list yojson_testable))
    "withheld think step json shape"
    [ `Assoc
        [ ("t", `String "trace")
        ; ( "trace"
          , `List
              [ `Assoc
                  [ ("kind", `String "think")
                  ; ("text", `String "")
                  ; ("content_withheld", `Bool true)
                  ; ("ts", `String "2026-08-04T00:00:00Z")
                  ]
              ] )
        ]
    ]
    (blocks_to_json_list original);
  match B.blocks_of_yojson (`List (blocks_to_json_list original)) with
  | Some [ B.Trace { trace = [ B.Trace_think { text = ""; content_withheld = true; _ } ] } ]
    -> ()
  | _ -> Alcotest.fail "withheld think step should roundtrip with content_withheld=true"

let test_withheld_think_step_encoder_scrubs_smuggled_text () =
  (* Mirrors the [Thinking { redacted }] guarantee: a caller that builds the
     flag alongside real reasoning must not be able to ship it. *)
  let original =
    withheld_think_trace
      [ B.Trace_think
          { text = "leaked reasoning"
          ; content_withheld = true
          ; ts = None
          ; agent_core_block_index = None
          }
      ]
  in
  Alcotest.(check (list yojson_testable))
    "withheld think step with smuggled text is scrubbed on encode"
    [ `Assoc
        [ ("t", `String "trace")
        ; ( "trace"
          , `List
              [ `Assoc
                  [ ("kind", `String "think")
                  ; ("text", `String "")
                  ; ("content_withheld", `Bool true)
                  ]
              ] )
        ]
    ]
    (blocks_to_json_list original)

let test_withheld_think_step_decoder_scrubs_smuggled_text () =
  match
    B.blocks_of_yojson
      (`List
         [ `Assoc
             [ ("t", `String "trace")
             ; ( "trace"
               , `List
                   [ `Assoc
                       [ ("kind", `String "think")
                       ; ("text", `String "leaked reasoning")
                       ; ("content_withheld", `Bool true)
                       ]
                   ] )
             ]
         ])
  with
  | Some [ B.Trace { trace = [ B.Trace_think { text = ""; content_withheld = true; _ } ] } ]
    -> ()
  | _ ->
    Alcotest.fail
      "decoder must scrub think text when content_withheld=true, not preserve it"

let test_withheld_think_step_still_requires_text_field () =
  (* Omitting "text" stays a decode failure. Otherwise a truncated or malformed
     payload would be read as a legitimate withheld step. *)
  Alcotest.(check bool) "think step without text rejected even when withheld"
    true
    (B.blocks_of_yojson
       (`List
          [ `Assoc
              [ ("t", `String "trace")
              ; ( "trace"
                , `List
                    [ `Assoc
                        [ ("kind", `String "think")
                        ; ("content_withheld", `Bool true)
                        ]
                    ] )
              ]
          ])
     = None)

(* A trace block that was abridged has to say so. A shorter [trace] with no
   count reads as a shorter turn, which is a different fact from a turn whose
   trace did not fit this surface. Zero stays off the wire so an ordinary
   turn's shape is unchanged. *)
let test_omitted_step_count_survives_the_wire () =
  let step =
    B.Trace_think
      { text = "checking"
      ; content_withheld = false
      ; ts = Some "2026-07-01T00:00:00Z"
      ; agent_core_block_index = None
      }
  in
  let json_of omitted =
    B.blocks_to_yojson [ B.Trace { trace = [ step ]; omitted } ]
  in
  let has_omitted json =
    match json with
    | `List [ `Assoc fields ] -> List.assoc_opt "omitted" fields
    | _ -> None
  in
  Alcotest.(check bool)
    "a whole trace does not carry the field"
    true
    (Option.is_none (has_omitted (json_of 0)));
  Alcotest.(check (option int))
    "an abridged trace reports how many steps it dropped"
    (Some 16682)
    (match has_omitted (json_of 16682) with
     | Some (`Int n) -> Some n
     | _ -> None);
  match B.blocks_of_yojson (json_of 16682) with
  | Some [ B.Trace { omitted; _ } ] ->
    Alcotest.(check int) "round trip keeps the count" 16682 omitted
  | _ -> Alcotest.fail "abridged trace block did not round trip"
;;

(* A reply is the model's text. One that happens to be JSON with a "schema"
   key -- a format the operator asked for -- reads as that text, not as a
   placeholder. *)
let test_a_json_reply_with_a_schema_key_reads_as_text () =
  let raw = {|{"schema":"report.v1","status":"ok"}|} in
  match B.parse_text_to_blocks raw with
  | [ B.Text t ] ->
    Alcotest.(check string) "the reply reads as its own text"
      "{&quot;schema&quot;:&quot;report.v1&quot;,&quot;status&quot;:&quot;ok&quot;}" t.html
  | _ -> Alcotest.fail "expected the reply as one text block"

let test_reasoning_visibility_requires_unique_boolean () =
  let malformed =
    [ [`String "true"]; [`Null]; [`Int 1]; [`Float 1.]; [`List []]; [`Assoc []]
    ; [`Bool false; `Bool true]; [`Bool true; `Bool false]; [`Bool false; `Bool false]
    ]
  in
  List.iter (fun values ->
    let trace = `Assoc ["t", `String "trace"; "trace", `List [
      `Assoc (("kind", `String "think") :: ("text", `String "private") ::
        List.map (fun value -> "content_withheld", value) values)]] in
    let thinking = `Assoc (("t", `String "thinking") :: ("content", `String "private") ::
      List.map (fun value -> "redacted", value) values) in
    List.iter (fun block ->
      Alcotest.(check bool) "invalid visibility does not authorize reasoning exposure" true
        (B.blocks_of_yojson (`List [block]) = None)) [trace; thinking]) malformed

(* The malformed-flag rejection is all-or-nothing per block ([list_all_map]):
   one bad [think] flag drops the whole trace block, including its unrelated
   tool steps, rather than keeping the block minus the bad step. This is the
   documented fail-closed scope in keeper_chat_blocks.mli. *)
let test_malformed_think_flag_rejects_whole_trace_block () =
  let ok_tool = `Assoc ["kind", `String "tool"; "name", `String "read_file"] in
  let withheld_think flag =
    `Assoc
      [ ("kind", `String "think")
      ; ("text", `String "private")
      ; ("content_withheld", flag) ]
  in
  let trace_block steps = `Assoc ["t", `String "trace"; "trace", `List steps] in
  let good_block = `Assoc ["t", `String "p"; "html", `String "hello"] in
  let witness =
    match
      B.blocks_of_yojson (`List [trace_block [ok_tool]; good_block])
    with
    | Some [ B.Trace _; B.Text _ ] -> ()
    | _ -> Alcotest.fail "baseline trace with a tool step must decode"
  in
  let stripped =
    B.blocks_of_yojson
      (`List
        [ trace_block [withheld_think (`String "true"); ok_tool]
        ; good_block ])
  in
  (match stripped with
   | Some [ B.Trace _; _ ] | Some [ _; B.Trace _ ] ->
     Alcotest.fail "malformed flag must not leave a surviving trace block"
   | Some blocks -> Alcotest.(check int) "only the trace block is dropped" 1
       (List.length blocks)
   | None -> Alcotest.fail "unrelated blocks must survive");
  witness

let test_markdown_tables_roundtrip_without_flattening_links () =
  let table = "| 지표 | 코드 |\n| :-- | --: |\n| 한글 | `a|b` |\n| A | 001 |" in
  let blocks = B.parse_text_to_blocks ("설명\n\n" ^ table ^ "\n\n끝") in
  (match blocks with
   | [ B.Text _; B.Table { head; rows }; B.Text _ ] ->
     let texts = List.map B.table_cell_text in
     Alcotest.(check (list string)) "head" [ "지표"; "코드" ] (texts head);
     Alcotest.(check (list (list string))) "body"
       [ [ "한글"; "a|b" ]; [ "A"; "001" ] ] (List.map texts rows)
   | _ -> Alcotest.fail "expected prose, a table and prose");
  Alcotest.(check bool) "persistence" true
    (B.blocks_of_yojson (B.blocks_to_yojson blocks) = Some blocks);
  List.iter (fun source ->
    let has_table = List.exists (function B.Table _ -> true | _ -> false) in
    Alcotest.(check bool) "non-table source stays intact" false
      (has_table (B.parse_text_to_blocks source)))
    [ "```text\n" ^ table ^ "\n```"
    ; "| A | B |\n| - | - |\n| [source](https://example.org) | B |"
    ; "| A | B |\n| - | - |\n| A |"
    ; "| A | B |\n| - | - |\n| C | D |\n| - | - |\n| 1 | 2 |" ]
;;

let test_slack_native_figures_use_the_chat_codec () =
  let chart = Yojson.Safe.from_string
    {|{"type":"data_visualization","title":"Sales","chart":{"type":"line",
       "axis_config":{"categories":["Jan","Feb"],"y_label":"orders"},
       "series":[{"name":"A","data":[{"label":"Feb","value":7},{"label":"Jan","value":5}]}]}}|} in
  let table = Yojson.Safe.from_string
    {|{"type":"table","rows":[[{"type":"raw_text","text":"출처"}],
         [{"type":"rich_text","elements":[{"type":"rich_text_section",
            "elements":[{"type":"text","text":"A|B"}]}]}]]}|} in
  let captioned = Yojson.Safe.from_string
    {|{"type":"data_table","caption":"합계","rows":[[{"type":"raw_text","text":"수량"}],
         [{"type":"raw_number","text":"3,000","value":3000}]]}|} in
  let hidden = Yojson.Safe.from_string
    {|{"type":"actions","elements":[{"type":"button","action_id":"do-it","value":"secret",
       "text":{"type":"plain_text","text":"보기"}}]}|} in
  let raw text = `Assoc ["type", `String "raw_text"; "text", `String text] in
  let sensitive =
    `Assoc ["type", `String "table";
            "rows", `List [`List [raw "key"]; `List [raw ("ghp_" ^ String.make 36 'a')]]] in
  Alcotest.(check string) "redact before escaping table punctuation"
    "| key |\n| --- |\n| \\[REDACTED\\] |" (Slack_block_text.document [sensitive]);
  let source = Slack_block_text.document [chart;table;captioned;hidden] in
  match B.parse_text_to_blocks source with
  | [ B.Chart { labels = Some ["Jan"; "Feb"]; series = [{values=[first; second];_}];
                y_label = Some "orders";_};
      Table { rows = [[cell]];_ }; Text {html = caption};
      Table { head = [heading]; rows = [[number]] }; Text {html} ] ->
    Alcotest.(check (pair (float 0.) (float 0.))) "order follows axis" (5.,7.) (first,second);
    Alcotest.(check string) "escaped column separator" "A|B" (B.table_cell_text cell);
    Alcotest.(check string) "caption is separate prose" "합계" caption;
    Alcotest.(check string) "captioned table header" "수량" (B.table_cell_text heading);
    Alcotest.(check string) "formatted number" "3,000" (B.table_cell_text number);
    Alcotest.(check string) "only the public label survives" "보기" html
  | _ -> Alcotest.failf "unusable block content %s" source
;;

(* The other names of the format are written both ways ([xLabel], [x_label]), so
   the type is too, and a number is a label. *)
let test_chart_type_and_number_labels_as_keepers_write_them () =
  let read ~kind ~labels =
    B.parse_text_to_blocks
      (Printf.sprintf
         "```chart\n{%s\"title\":\"Orders\",\"labels\":%s,\"series\":[{\"label\":\"all\",\"values\":[3,5]}]}\n```"
         kind labels)
  in
  List.iter
    (fun kind ->
      match read ~kind ~labels:"[2025,0.5]" with
      | [ B.Chart { chart_type = Some B.Chart_bar; labels = Some [ "2025"; "0.5" ]; _ } ] -> ()
      | _ -> Alcotest.failf "not the bar chart with its two labels: %s" kind)
    [ {|"type":"bar",|}; {|"chart_type":"bar",|}; {|"chartType":"bar",|} ];
  match read ~kind:"" ~labels:"[2025,null]" with
  | [ B.Code _ ] -> ()
  | _ -> Alcotest.fail "a missing label must leave the source"
;;

let test_chart_fence_parse_and_roundtrip () =
  let md =
    String.concat "\n"
      [ "```chart"
      ; {|{"type":"bar","title":"Latency (ms)","labels":["p50","p95","p99"],"xLabel":"Percentile","yLabel":"ms","yMax":500,"series":[{"label":"API","color":"#4f8ef7","values":[42,180,340.5]},{"label":"DB","values":[12,55,110]}]}|}
      ; "```"
      ]
  in
  let blocks = B.parse_text_to_blocks md in
  (match blocks with
   | [ B.Chart
         { chart_type = Some B.Chart_bar
         ; title = "Latency (ms)"
         ; labels = Some [ "p50"; "p95"; "p99" ]
         ; x_label = Some "Percentile"
         ; y_label = Some "ms"
         ; y_max = Some 500.
         ; series =
             [ { label = "API"; color = Some "#4f8ef7"; values = [ 42.; 180.; 340.5 ] }
             ; { label = "DB"; color = None; values = [ 12.; 55.; 110. ] }
             ]
         }
     ] -> ()
   | _ -> Alcotest.fail "expected valid chart fence to parse as Chart block");
  let wire = B.blocks_to_yojson blocks in
  (match wire with
   | `List [ `Assoc fields ] ->
     Alcotest.(check (option yojson_testable))
       "wire t" (Some (`String "chart")) (List.assoc_opt "t" fields);
     Alcotest.(check (option yojson_testable))
       "wire type" (Some (`String "bar")) (List.assoc_opt "type" fields);
     Alcotest.(check (option yojson_testable))
       "wire chart_type omitted (single canonical type key)"
       None
       (List.assoc_opt "chart_type" fields);
     Alcotest.(check (option yojson_testable))
       "wire xLabel" (Some (`String "Percentile")) (List.assoc_opt "xLabel" fields)
   | _ -> Alcotest.fail "unexpected chart wire JSON");
  match B.blocks_of_yojson wire with
  | Some roundtripped ->
    Alcotest.(check (list yojson_testable))
      "chart roundtrip"
      (blocks_to_json_list blocks)
      (blocks_to_json_list roundtripped)
  | None -> Alcotest.fail "blocks_of_yojson rejected encoded Chart block"

let test_chart_fence_invalid_falls_back_to_code () =
  let cases =
    [ "```chart\n{not valid json\n```"
    ; "```chart\n{\"title\":\"Empty\",\"series\":[]}\n```"
    ; "```chart\n{\"type\":\"waterfall\",\"title\":\"Bad\",\"series\":[{\"label\":\"a\",\"values\":[1]}]}\n```"
    ; "```chart\n{\"title\":\"NaN\",\"series\":[{\"label\":\"a\",\"values\":[\"oops\"]}]}\n```"
    ]
  in
  List.iter
    (fun md ->
       match B.parse_text_to_blocks md with
       | [ B.Code { cap = Some "chart"; _ } ] -> ()
       | _ -> Alcotest.fail ("expected fallback Code block for invalid chart fence: " ^ md))
    cases

let test_pele_diagram_fences_and_alphatex_code () =
  let diagram_tags =
    [ "xychart-beta"; "pie"; "radar-beta"; "sankey-beta"; "treemap-beta"
    ; "quadrantChart"; "gantt"; "timeline"; "venn-beta"; "pele"
      (* The dashboard drew these before the server did; one list now. *)
    ; "flowchart"; "sankey"; "venn"; "radar"; "treemap"; "quadrant"
    ]
  in
  List.iter
    (fun tag ->
       let md = Printf.sprintf "```%s\ntitle Demo\n```" tag in
       match B.parse_text_to_blocks md with
       | [ B.Mermaid { source = "title Demo"; _ } ] -> ()
       | _ -> Alcotest.fail ("expected Mermaid block for Pele diagram fence: " ^ tag))
    diagram_tags;
  List.iter
    (fun tag ->
       let md = Printf.sprintf "```%s\n\\title \"Etude\"\n. 0.6 2.6\n```" tag in
       match B.parse_text_to_blocks md with
       | [ B.Code { cap = Some c; _ } ] when String.lowercase_ascii c = tag -> ()
       | _ -> Alcotest.fail ("expected Code block with intact cap for music fence: " ^ tag))
    [ "alphatex"; "atex" ];
  (* Generic non-diagram words must remain Code blocks, not Mermaid *)
  List.iter
    (fun tag ->
       let md = Printf.sprintf "```%s\nfoo = bar\n```" tag in
       match B.parse_text_to_blocks md with
       | [ B.Code { cap = Some c; _ } ] when String.lowercase_ascii c = tag -> ()
       | _ -> Alcotest.fail ("expected Code block for generic fence tag: " ^ tag))
    [ "class"; "state"; "block"; "er"; "sequence"; "journey"; "packet"; "requirement"; "info" ]

let test_attach_preserves_video_and_audio_kinds () =
  let original =
    [ B.Attach
        { name = "demo.webm"
        ; dims = None
        ; src = Some "/api/v1/attachments/att_vid"
        ; svg = None
        ; ph = None
        ; via = Some "upload"
        ; size = Some "1.2 MB"
        ; data = None
        ; mime_type = Some "video/webm"
        ; size_bytes = Some 1200000
        ; kind = Some "video"
        }
    ; B.Attach
        { name = "song.mid"
        ; dims = None
        ; src = Some "/api/v1/attachments/att_mid"
        ; svg = None
        ; ph = None
        ; via = Some "upload"
        ; size = Some "4 KB"
        ; data = None
        ; mime_type = Some "audio/midi"
        ; size_bytes = Some 4096
        ; kind = Some "audio"
        }
    ]
  in
  match B.blocks_of_yojson (B.blocks_to_yojson original) with
  | Some
      [ B.Attach { kind = Some "video"; mime_type = Some "video/webm"; _ }
      ; B.Attach { kind = Some "audio"; mime_type = Some "audio/midi"; _ }
      ] -> ()
  | _ -> Alcotest.fail "Attach video/audio kind and mime_type did not round-trip"

let () =
  Alcotest.run "keeper_chat_blocks"
    [
      ( "parse",
        [
          Alcotest.test_case "plain text becomes escaped text block" `Quick
            test_plain_text_becomes_escaped_text_block;
          Alcotest.test_case "a JSON reply with a schema key reads as text" `Quick
            test_a_json_reply_with_a_schema_key_reads_as_text;
          Alcotest.test_case "markdown image and surrounding text" `Quick
            test_markdown_image_and_surrounding_text;
          Alcotest.test_case "a document names its lists and callouts" `Quick
            test_a_document_names_its_lists_and_callouts;
          Alcotest.test_case "bare image url on own line" `Quick
            test_bare_image_url_on_own_line;
          Alcotest.test_case "standalone non-image url becomes link" `Quick
            test_standalone_non_image_url_becomes_link;
          Alcotest.test_case "inline url stays in text" `Quick
            test_inline_url_stays_in_text;
          Alcotest.test_case "code fence becomes code block" `Quick
            test_code_fence_becomes_code_block;
          Alcotest.test_case "code fence preserves markdown image literal" `Quick
            test_code_fence_preserves_markdown_image_literal;
          Alcotest.test_case "reference images use document definitions across code" `Quick
            test_reference_images_use_document_definitions_across_code;
          Alcotest.test_case "mermaid fence becomes mermaid block" `Quick
            test_mermaid_fence_becomes_mermaid_block;
          Alcotest.test_case "commonmark tilde, 4-backtick, info options, and pele tags" `Quick
            test_commonmark_fences_and_diagram_tags;
          Alcotest.test_case "pipe tables retain their data and preserve unsupported source" `Quick
            test_markdown_tables_roundtrip_without_flattening_links;
          Alcotest.test_case "native Slack figures have one chat representation" `Quick
            test_slack_native_figures_use_the_chat_codec;
          Alcotest.test_case "chart fence parses and roundtrips" `Quick
            test_chart_fence_parse_and_roundtrip;
          Alcotest.test_case "chart type and number labels as Keepers write them" `Quick
            test_chart_type_and_number_labels_as_keepers_write_them;
          Alcotest.test_case "invalid chart fence falls back to code block" `Quick
            test_chart_fence_invalid_falls_back_to_code;
          Alcotest.test_case "pele diagram fences become mermaid while alphatex stays code" `Quick
            test_pele_diagram_fences_and_alphatex_code;
          Alcotest.test_case "attach preserves video and audio kinds with mime_type" `Quick
            test_attach_preserves_video_and_audio_kinds;
          Alcotest.test_case "multiple images and text lines" `Quick
            test_multiple_images_and_text_lines;
          Alcotest.test_case "empty lines ignored" `Quick
            test_empty_lines_ignored;
          Alcotest.test_case "www stripped from hostname" `Quick
            test_link_without_www;
          Alcotest.test_case "a link title never names another server" `Quick
            test_link_title_never_names_another_server;
          Alcotest.test_case "non-http markdown image becomes text" `Quick
            test_non_http_markdown_image_becomes_text;
          Alcotest.test_case "cmarkit image balanced parens and inline code" `Quick
            test_cmarkit_image_balanced_parens_and_inline_code;
          Alcotest.test_case "non-http bare url becomes text" `Quick
            test_non_http_bare_url_becomes_text;
          Alcotest.test_case "case-insensitive standalone url" `Quick
            test_case_insensitive_standalone_url;
          Alcotest.test_case "query string stripped for extension check" `Quick
            test_query_string_stripped_for_extension_check;
          Alcotest.test_case "redacted_http_url_opt reports drop reason" `Quick
            test_redacted_http_url_opt_reports_drop_reason;
          Alcotest.test_case "a link that cannot be read stays text" `Quick
            test_unreadable_link_stays_text;
          Alcotest.test_case "url helpers are total on garbage input" `Quick
            test_url_helpers_are_total_on_garbage;
        ] );
      ( "serialization",
        [
          Alcotest.test_case "blocks roundtrip through yojson" `Quick
            test_blocks_of_yojson_roundtrip;
          Alcotest.test_case "code block roundtrip" `Quick
            test_code_block_roundtrip;
           Alcotest.test_case "dashboard rich blocks roundtrip" `Quick
             test_dashboard_rich_blocks_roundtrip;
           Alcotest.test_case "trace decoder accepts dashboard fallbacks" `Quick
             test_trace_decoder_accepts_dashboard_fallbacks;
           Alcotest.test_case "blocks_of_yojson rejects malformed" `Quick
             test_blocks_of_yojson_rejects_malformed;
          Alcotest.test_case "status block roundtrip" `Quick
            test_status_block_roundtrip;
          Alcotest.test_case "continuation status block roundtrip" `Quick
            test_continuation_status_block_roundtrip;
          Alcotest.test_case "continuation status connector text" `Quick
            test_continuation_status_connector_text;
          Alcotest.test_case "thinking block roundtrip" `Quick
            test_thinking_block_roundtrip;
          Alcotest.test_case "reasoning visibility requires unique boolean" `Quick
            test_reasoning_visibility_requires_unique_boolean;
          Alcotest.test_case "malformed think flag rejects whole trace block" `Quick
            test_malformed_think_flag_rejects_whole_trace_block;
          Alcotest.test_case "redacted thinking block roundtrip" `Quick
            test_redacted_thinking_block_roundtrip;
          Alcotest.test_case "redacted thinking encoder scrubs smuggled content" `Quick
            test_redacted_thinking_block_encoder_scrubs_smuggled_content;
          Alcotest.test_case "redacted thinking decoder scrubs smuggled content" `Quick
            test_redacted_thinking_block_decoder_scrubs_smuggled_content;
          Alcotest.test_case "thinking block requires content" `Quick
            test_thinking_block_requires_content;
          Alcotest.test_case "withheld think step roundtrip" `Quick
            test_withheld_think_step_roundtrip;
          Alcotest.test_case "withheld think encoder scrubs smuggled text" `Quick
            test_withheld_think_step_encoder_scrubs_smuggled_text;
          Alcotest.test_case "withheld think decoder scrubs smuggled text" `Quick
            test_withheld_think_step_decoder_scrubs_smuggled_text;
          Alcotest.test_case "abridged trace reports its omitted step count" `Quick
            test_omitted_step_count_survives_the_wire;
          Alcotest.test_case "withheld think step still requires text field" `Quick
            test_withheld_think_step_still_requires_text_field;
        ] );
    ]
