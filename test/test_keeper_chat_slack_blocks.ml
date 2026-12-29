open Alcotest
open Test_keeper_chat_slack_fixture

let test_link_block_renders_section () =
  let json =
    Masc.Keeper_chat_slack_blocks.link_block_json ~url:"https://example.com"
      ~title:"Example" ~description:(Some "A description")
  in
  let s = json_string json in
  check bool "type section" true (contains s "\"type\":\"section\"");
  check bool "mrkdwn text" true (contains s "\"type\":\"mrkdwn\"");
  check bool "link syntax" true (contains s "*<https://example.com|Example>*");
  check bool "description" true (contains s "A description")

let test_escape_mrkdwn_control_chars () =
  check string "control chars escaped"
    "&lt;@U123&gt; &amp; &lt;b&gt;"
    (Masc.Keeper_chat_slack_text.escape_mrkdwn_text "<@U123> & <b>")

let test_link_block_escapes_mrkdwn_fields () =
  let json =
    Masc.Keeper_chat_slack_blocks.link_block_json ~url:"https://example.com/?a=1&b=2"
      ~title:"<@U123> & title" ~description:(Some "a > b")
  in
  let s = json_string json in
  check bool "raw mention removed" false (contains s "<@U123>");
  check bool "title escaped" true (contains s "&lt;@U123&gt; &amp; title");
  check bool "url escaped" true
    (contains s "<https://example.com/?a=1&amp;b=2|");
  check bool "description escaped" true (contains s "a &gt; b")

let test_cut_counts_utf_16_units () =
  let s = String.concat "" (List.init 10 (fun _ -> "가")) in
  check string "the first four characters" "가가가가" (Slack_limits.cut ~limit:4 s);
  check string "an emoji takes two units and is never cut in half" "가🌿"
    (Slack_limits.cut ~limit:4 "가🌿🌿")

let test_limit_blocks_adds_visible_omission_notice () =
  let mk_block n =
    Masc.Keeper_chat_slack_blocks.link_block_json ~url:(Printf.sprintf "https://example.com/%d" n)
      ~title:(Printf.sprintf "item %d" n) ~description:None
  in
  let blocks = List.init 55 mk_block |> Masc.Keeper_chat_slack_blocks.limit_blocks_for_slack in
  check int "max 50 blocks" 50 (List.length blocks);
  let last = List.nth blocks 49 |> json_string in
  check bool "visible omission notice" true
    (contains last "6 Slack block(s) omitted")

(* ── content_blocks_of_text ─────────────────────────────────────── *)

let content_blocks_of_text ?(allow_subteam = true) ?(mentionable = []) text =
  Masc.Keeper_chat_slack_blocks.content_blocks_of_text ~allow_subteam ~mentionable text

let test_content_blocks_use_native_markdown_for_plain_text () =
  let blocks = content_blocks_of_text "> quoted\n\n**just plain text**\n<@U123> <!channel>" in
  check int "one markdown block" 1 (List.length blocks);
  let s = json_string (List.hd blocks) in
  check bool "native markdown block" true (contains s "\"type\":\"markdown\"");
  check bool "standard markdown stays intact" true
    (contains s "**just plain text**");
  check bool "blockquote marker stays intact" true (contains s "> quoted");
  check bool "raw user mention is suppressed" false (contains s "<@U123>");
  check bool "raw broadcast mention is suppressed" false (contains s "<!channel>");
  check bool "user mention is escaped" true (contains s "&lt;@U123>");
  check bool "broadcast mention is escaped" true (contains s "&lt;!channel>")

let test_content_blocks_keep_only_mentions_of_mentionable_people () =
  let block =
    content_blocks_of_text ~mentionable:[ "U1" ]
      "<@U1> <@U12> <@U1|one> `<@U1>` <!here> <@U1"
    |> List.hd
  in
  check string "only the bare mention of U1 stays"
    "<@U1> &lt;@U12> &lt;@U1|one> `<@U1>` &lt;!here> &lt;@U1"
    Yojson.Safe.Util.(block |> member "text" |> to_string)

let test_table_cells_use_the_same_mention_rules_as_prose () =
  let open Yojson.Safe.Util in
  let table = "| 담당 | 검토 |\n| --- | --- |\n| <@U1> | <@U2> |" in
  match content_blocks_of_text ~mentionable:[ "U1" ] table with
  | [ block ] ->
    check string "mentions need Markdown" "markdown" (block |> member "type" |> to_string);
    check string "only U1 can be mentioned" "| 담당 | 검토 |\n| --- | --- |\n| <@U1> | &lt;@U2> |"
      (block |> member "text" |> to_string)
  | _ -> fail "expected the original table in one Markdown block"

let test_content_blocks_keep_strict_subteam_mentions () =
  let block =
    content_blocks_of_text ~mentionable:[ "U1" ]
      "<!subteam^S01EXR354RF> <!subteam^S01EXR354RF|@fe> <!subteam^bad> <!subteam^S1|a b> <!subteam^S1|a&b> <!subteam^S1|a|b> <!here> <!channel> <!everyone>"
    |> List.hd
  in
  check string "only strict subteam tokens stay unescaped"
    "<!subteam^S01EXR354RF> <!subteam^S01EXR354RF|@fe> &lt;!subteam^bad> &lt;!subteam^S1|a b> &lt;!subteam^S1|a&b> &lt;!subteam^S1|a|b> &lt;!here> &lt;!channel> &lt;!everyone>"
    Yojson.Safe.Util.(block |> member "text" |> to_string);
  let suppressed =
    content_blocks_of_text ~allow_subteam:false ~mentionable:[]
      "<!subteam^S01EXR354RF>"
    |> List.hd
  in
  check string "allow_subteam=false escapes subteam tokens"
    "&lt;!subteam^S01EXR354RF>"
    Yojson.Safe.Util.(suppressed |> member "text" |> to_string);
  check string "markdown_of_text defaults to escaping subteam tokens"
    "&lt;!subteam^S01EXR354RF>"
    (Masc.Keeper_chat_slack_text.markdown_of_text ~mentionable:[]
       "<!subteam^S01EXR354RF>")

let test_content_blocks_detects_markdown_image () =
  let blocks =
    content_blocks_of_text "Hello ![alt text](https://example.com/img.png) world"
  in
  check int "markdown plus image block" 2 (List.length blocks);
  let s = json_string (List.nth blocks 1) in
  check bool "type image" true (contains s "\"type\":\"image\"");
  check bool "image_url" true
    (contains s "\"image_url\":\"https://example.com/img.png\"");
  check bool "alt_text" true (contains s "\"alt_text\":\"alt text\"")

let test_content_blocks_detects_bare_image_url () =
  let blocks = content_blocks_of_text "https://example.com/photo.jpg" in
  check int "markdown plus image block" 2 (List.length blocks);
  let s = json_string (List.nth blocks 1) in
  check bool "type image" true (contains s "\"type\":\"image\"");
  check bool "image_url" true
    (contains s "\"image_url\":\"https://example.com/photo.jpg\"")

let test_content_blocks_detects_link () =
  let blocks = content_blocks_of_text "https://example.com/page" in
  check int "one block" 1 (List.length blocks);
  let s = json_string (List.hd blocks) in
  check bool "type markdown" true (contains s "\"type\":\"markdown\"");
  check bool "link retained for Slack translation" true
    (contains s "https://example.com/page")

let test_content_blocks_detects_code () =
  let blocks = content_blocks_of_text "```ocaml\nlet x = 1 + 2\n```" in
  check int "one code block" 1 (List.length blocks);
  let s = json_string (List.hd blocks) in
  check bool "code block text" true (contains s "```ocaml")

let test_content_blocks_detects_mermaid () =
  let blocks = content_blocks_of_text "```mermaid\nflowchart TD\nA-->B\n```" in
  check int "one mermaid block" 1 (List.length blocks);
  let s = json_string (List.hd blocks) in
  check bool "mermaid block text" true (contains s "```mermaid")

let test_content_blocks_draw_a_chart_after_the_text () =
  let blocks = content_blocks_of_text ("Sales went up.\n\n" ^ sales_chart_fence) in
  check (list string) "the text, then the chart"
    [ "markdown"; "data_visualization" ]
    (List.map
       (fun block ->
          match block with
          | `Assoc fields ->
            (match List.assoc_opt "type" fields with
             | Some (`String kind) -> kind
             | Some _ | None -> "?")
          | _ -> "?")
       blocks);
  check bool "no JSON in the text" false (contains (json_string (List.hd blocks)) "```chart")

let test_chart_descriptions_do_not_mention_people () =
  let open Yojson.Safe.Util in
  let mentionable = ["U123"] in
  let chart = {|```chart
{"type":"bar","title":"Revenue","labels":["<@U123>"],"series":[{"label":"<!subteam^S456>","values":[9]}]}
```|} in
  let source = "For <@U123>\n\n" ^ chart in
  let blocks = content_blocks_of_text ~mentionable source in
  let content = Masc.Keeper_chat_slack_chart.fallback_text source in
  let wire = Masc.Keeper_chat_slack_post.build_message_body ~allow_subteam:true ~mentionable
      ~channel:"C1" ~content ~blocks () |> Yojson.Safe.from_string in
  let text = wire |> member "text" |> to_string in
  check string "the description is readable and addresses nobody"
    "For &lt;@U123&gt;\n\nRevenue\n&lt;@U123&gt;\n&lt;!subteam^S456&gt; = 9" text;
  check bool "the intended reader remains in the prose block" true
    (contains (wire |> member "blocks" |> index 0 |> member "text" |> to_string) "<@U123>");
  let posted = Masc.Keeper_chat_slack_post.build_message_body ~allow_subteam:true
      ~mention_user_ids:mentionable ~channel:"C1" ~content ~blocks () |> Yojson.Safe.from_string in
  check bool "a post still names its reader above the escaped description" true
    (String.starts_with ~prefix:"<@U123>\nFor &lt;@U123&gt;" (posted |> member "text" |> to_string))

let test_content_blocks_mixed_content () =
  let blocks =
    content_blocks_of_text
      "Check this out\nhttps://example.com/page\n![diagram](https://example.com/diagram.png)\nignore me"
  in
  check int "two blocks" 2 (List.length blocks)

let test_content_blocks_redacts_text_derived_image_secrets () =
  let secret = "sk-proj-abcdefghijklmnopqrstuvwxyz" in
  let blocks =
    content_blocks_of_text
      (Printf.sprintf "![%s](https://example.com/diagram.png?token=%s)"
         secret secret)
  in
  check int "markdown plus image block" 2 (List.length blocks);
  let s = json_string (List.nth blocks 1) in
  check bool "raw secret removed" false (contains s secret);
  check bool "redaction marker present" true (contains s "[REDACTED]")

let test_content_blocks_keeps_standard_markdown_contract_for_credential_url () =
  let blocks =
    content_blocks_of_text "https://user:pass@example.com/diagram.png"
  in
  check int "no image block for credential URL" 1 (List.length blocks);
  check bool "remaining block is markdown" true
    (contains (json_string (List.hd blocks)) "\"type\":\"markdown\"")

let test_final_message_blocks_merges_text_and_event_blocks () =
  let event_block =
    Masc.Keeper_chat_slack_blocks.link_block_json ~url:"https://event.example.com"
      ~title:"event" ~description:None
  in
  let blocks =
    Masc.Keeper_chat_slack_blocks.final_message_blocks ~base_url:None
      ~expand_images:true ~allow_subteam:true ~mentionable:[]
      ~content:"https://example.com/photo.jpg"
      ~event_blocks:[ event_block ]
  in
  check int "markdown, image, and event block" 3 (List.length blocks);
  let first = json_string (List.hd blocks) in
  check bool "native markdown first" true
    (contains first "\"type\":\"markdown\"");
  let second = json_string (List.nth blocks 2) in
  check bool "event block preserved" true
    (contains second "https://event.example.com")

let test_message_blocks_render_visible_stable_mentions () =
  let blocks =
    Masc.Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids:[ "U060QL6SV1V"; "S01EXR354RF" ]
      "**PR report** <@U060QL6SV1V> <!subteam^S01EXR354RF> raw <@U_UNTRUSTED> <!here>"
  in
  check int "neither inline recipient needs a prefix" 1 (List.length blocks);
  let markdown = json_string (List.hd blocks) in
  check bool "report uses native markdown" true
    (contains markdown "**PR report**");
  check bool "validated inline user mention stays intact" true
    (contains markdown "<@U060QL6SV1V>");
  check bool "inline subteam mention stays intact" true
    (contains markdown "<!subteam^S01EXR354RF>");
  check bool "raw untrusted mention syntax is escaped" false
    (contains markdown "<@U_UNTRUSTED>");
  check bool "broadcast mention is escaped" false
    (contains markdown "<!here>");
  let comment =
    Masc.Keeper_chat_slack_blocks.file_comment_text
      ~mention_user_ids:[ "U060QL6SV1V"; "S01EXR354RF" ]
      "hi <@U060QL6SV1V> <!subteam^S01EXR354RF> <@U_UNTRUSTED> <!channel>"
  in
  check string "file comment keeps validated user and subteam mentions"
    "hi <@U060QL6SV1V> <!subteam^S01EXR354RF> &lt;@U_UNTRUSTED&gt; &lt;!channel&gt;"
    comment;
  let content = "<!subteam^S1|@dev> and <!subteam^S2>" in
  let mention_user_ids = ["S1"; "U2"] in
  let expected = "<@U2>\n<!subteam^S1|@dev> and &lt;!subteam^S2&gt;" in
  check string "file comments use the approved roster, including labelled groups" expected
    (Masc.Keeper_chat_slack_blocks.file_comment_text ~mention_user_ids content);
  let wire = Masc.Keeper_chat_slack_post.build_message_body ~allow_subteam:true
      ~mention_user_ids ~channel:"C1" ~content ~blocks:[] () |> Yojson.Safe.from_string in
  check string "the message fallback uses the same roster" expected
    Yojson.Safe.Util.(wire |> member "text" |> to_string);
  let wire = Masc.Keeper_chat_slack_post.build_message_body ~allow_subteam:true
      ~mention_user_ids:[] ~channel:"C1" ~content ~blocks:[] () |> Yojson.Safe.from_string in
  check string "an empty approved roster is explicit"
    "&lt;!subteam^S1|@dev&gt; and &lt;!subteam^S2&gt;"
    Yojson.Safe.Util.(wire |> member "text" |> to_string)

(* The person is mentioned where the text calls them: in the block people read
   and in the text Slack notifies with, and on no line of their own. *)
let test_a_person_the_text_calls_is_mentioned_once () =
  let open Yojson.Safe.Util in
  let mention_user_ids = [ "U0MASON" ] in
  let content = "<@U0MASON> 님, 확인해 주세요. <@U0OTHER>" in
  let blocks = Masc.Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids content in
  let wire =
    Masc.Keeper_chat_slack_post.build_message_body ~mention_user_ids ~channel:"C1" ~content
      ~blocks ()
    |> Yojson.Safe.from_string
  in
  check string "the notification" "<@U0MASON> 님, 확인해 주세요. &lt;@U0OTHER&gt;"
    (wire |> member "text" |> to_string);
  match wire |> member "blocks" |> to_list with
  | [ block ] ->
    check string "one markdown block" "markdown" (block |> member "type" |> to_string);
    let shown = block |> member "text" |> to_string in
    check bool "the person is called in it" true (contains shown "<@U0MASON> 님, 확인해 주세요.");
    check bool "an id nobody checked is text" false (contains shown "<@U0OTHER>")
  | other -> failf "expected one block, got %d" (List.length other)

let disposition_testable =
  testable
    (fun fmt disposition ->
      Format.pp_print_string fmt
        (Tool_result.failure_effect_disposition_to_string disposition))
    ( = )

(* Slack answers logical refusals with HTTP 200 and [{ok:false,error}]
   (Slack_rest_client), so a refused post never happened.
   Keeper_tools_agent_core_handler skips mark_terminal_effect_failed on
   Proven_pre_effect, so this mapping is what keeps an invalid_blocks refusal
   correctable inside the provider turn instead of ending it. *)
let test_slack_api_refusal_is_proven_pre_effect () =
  check disposition_testable "invalid_blocks"
    Tool_result.Proven_pre_effect
    (Masc.Keeper_chat_slack_post.effect_disposition
       (Slack_rest_client.refusal_of_code "invalid_blocks"))

let test_unproven_slack_failures_stay_unknown () =
  let unknown = Tool_result.Effect_outcome_unknown in
  check disposition_testable "network"
    unknown
    (Masc.Keeper_chat_slack_post.effect_disposition
       (Masc.Keeper_chat_slack_post.Network
          (Masc_http_client.Request_failed
             (Masc_http_client.Pool.Exchange_failed "connection reset"))));
  check disposition_testable "http status"
    unknown
    (Masc.Keeper_chat_slack_post.effect_disposition
       (Masc.Keeper_chat_slack_post.Http_status { code = 503; body = "" }));
  check disposition_testable "other"
    unknown
    (Masc.Keeper_chat_slack_post.effect_disposition
       (Masc.Keeper_chat_slack_post.Other "ok=true but missing 'ts'"));
  (* Slack says only these two codes may leave a call partly applied. *)
  List.iter
    (fun error ->
      check disposition_testable error unknown
        (Masc.Keeper_chat_slack_post.effect_disposition
           (Slack_rest_client.refusal_of_code error)))
    [ "fatal_error"; "internal_error" ]

(* RFC a-keeper-answers-slack-with-rich-blocks-and-files §3.1: the Keeper
   reads which block Slack refused and why. The body is Slack's answer to an
   [alert] block in a chat.postMessage, measured 2026-12-14. *)
let test_slack_refusal_carries_slack_reason () =
  let sentence =
    "[ERROR] Block type is not supported in this container [json-pointer:/blocks/0]"
  in
  let refusal body =
    match Gate_rest_json.parse ~context:"test" body with
    | Ok json -> Slack_rest_client.refusal_of_answer json
    | Error message -> Alcotest.fail message
  in
  let measured =
    refusal
      (Printf.sprintf
         {|{"ok":false,"error":"invalid_blocks","response_metadata":{"messages":[%S]}}|}
         sentence)
  in
  (match measured with
   | Masc.Keeper_chat_slack_post.Slack_api { error; messages; outcome = _ } ->
     check string "code" "invalid_blocks" error;
     check (list string) "Slack's sentences" [ sentence ] messages
   | Masc.Keeper_chat_slack_post.Delivery_withdrawn | Network _ | Http_status _ | Other _ ->
     fail "a Slack refusal is Slack_api");
  check bool "the Keeper reads Slack's sentence" true
    (List.mem sentence
       (String.split_on_char '\n' (Masc.Keeper_chat_slack_post.keeper_reason measured)));
  check bool "the log line stays one line" false
    (String.contains (Format.asprintf "%a" Masc.Keeper_chat_slack_post.pp_error measured) '\n');
  match refusal {|{"ok":false,"error":"invalid_blocks"}|} with
  | Masc.Keeper_chat_slack_post.Slack_api { messages; _ } ->
    check (list string) "no sentences" [] messages
  | Masc.Keeper_chat_slack_post.Delivery_withdrawn | Network _ | Http_status _ | Other _ ->
    fail "a Slack refusal is Slack_api"

let suites =
  [ ( "effect-disposition"
    , [ test_case "Slack refusal proves no post" `Quick
            test_slack_api_refusal_is_proven_pre_effect
      ; test_case "unproven failures stay unknown" `Quick
            test_unproven_slack_failures_stay_unknown
      ; test_case "Slack refusal carries Slack's reason" `Quick
            test_slack_refusal_carries_slack_reason
      ] )
  ; ( "block-rendering"
    , [ test_case "link block renders section" `Quick test_link_block_renders_section
      ; test_case "escapes mrkdwn control chars" `Quick
            test_escape_mrkdwn_control_chars
      ; test_case "link block escapes mrkdwn fields" `Quick
            test_link_block_escapes_mrkdwn_fields
      ; test_case "a cut counts UTF-16 units" `Quick test_cut_counts_utf_16_units
      ; test_case "block limit adds visible omission notice" `Quick
            test_limit_blocks_adds_visible_omission_notice
      ] )
  ; ( "content-blocks"
    , [ test_case "plain text uses native markdown" `Quick
            test_content_blocks_use_native_markdown_for_plain_text
      ; test_case "keeps only mentions of mentionable people" `Quick
            test_content_blocks_keep_only_mentions_of_mentionable_people
      ; test_case "table cells use the same mention rules as prose" `Quick
            test_table_cells_use_the_same_mention_rules_as_prose
      ; test_case "keeps strict subteam mentions" `Quick
            test_content_blocks_keep_strict_subteam_mentions
      ; test_case "detects markdown image" `Quick
            test_content_blocks_detects_markdown_image
      ; test_case "detects code fences" `Quick
            test_content_blocks_detects_code
      ; test_case "detects mermaid blocks" `Quick
            test_content_blocks_detects_mermaid
      ; test_case "detects bare image URL" `Quick
            test_content_blocks_detects_bare_image_url
      ; test_case "detects link" `Quick test_content_blocks_detects_link
      ; test_case "draw a chart after the text" `Quick
            test_content_blocks_draw_a_chart_after_the_text
      ; test_case "chart labels cannot mention a reader" `Quick
            test_chart_descriptions_do_not_mention_people
      ; test_case "mixed content" `Quick test_content_blocks_mixed_content
      ; test_case "redacts text-derived image secrets" `Quick
            test_content_blocks_redacts_text_derived_image_secrets
      ; test_case "credential URL gets no image block" `Quick
            test_content_blocks_keeps_standard_markdown_contract_for_credential_url
      ; test_case "final delivery merges text and event blocks" `Quick
            test_final_message_blocks_merges_text_and_event_blocks
      ; test_case "stable mentions are visible" `Quick
            test_message_blocks_render_visible_stable_mentions
      ; test_case "a person the text calls is mentioned once" `Quick
            test_a_person_the_text_calls_is_mentioned_once
      ] )
  ]
