open Alcotest

module Tree = Slack_block_structure
module Text = Slack_block_text
module Gateway = Slack_gateway_state

let json = Yojson.Safe.from_string
let plain text = `Assoc ["type", `String "plain_text"; "text", `String text]
let section text = `Assoc ["type", `String "section"; "text", plain text]
let slot width block = `Assoc ["width", `String width; "block", block]
let row items = `Assoc ["items", `List items]
let layout rows =
  `Assoc ["type", `String "layout"; "label", `String "분기"; "is_label_visible", `Bool true;
          "rows", `List rows; "fallback", `List [section "fallback copy"]]
let container children =
  `Assoc ["type", `String "container"; "title", plain "매출"; "child_blocks", `List children]

let chart = json {|{"type":"data_visualization","title":"Sales","chart":{"type":"bar",
   "axis_config":{"categories":["Jan"]},"series":[{"name":"A","data":[{"label":"Jan","value":5}]}]}}|}
let table = json {|{"type":"data_table","caption":"확인","rows":[[{"type":"raw_text","text":"결과"}],
    [{"type":"raw_number","text":"1,000","value":1000}]]}|}

let wire blocks =
  `Assoc ["channel", `String "C1"; "ts", `String "12.01"; "user", `String "U1";
          "text", `String ""; "blocks", `List blocks]

let incoming event_type payload =
  match Gateway.decode_event ~bot_user_id:(Some "UBOT") ~team_id:None ~event_type ~payload with
  | Ok (Gateway.Message_create m) ->
    check string "wire input stays empty" "" m.text;
    check (list string) "no earned mentions" [] m.mentioned_user_ids;
    check bool "no mention in a supplement" false m.mentions_bot;
    m.figures
  | Ok (Gateway.App_mention m) -> m.figures
  | Ok _ -> fail "lost message"
  | Error reason -> fail reason

let history item =
  let body =
    Yojson.Safe.to_string (`Assoc ["ok", `Bool true; "has_more", `Bool false;
                                 "messages", `List [item]]) in
  match Slack_rest_client.parse_channel_messages_response ~status:200 ~body with
  | Ok { messages = [row]; _ } -> row.message.figures
  | Ok _ -> fail "missing history item"
  | Error error -> failf "history: %a" Slack_rest_client.pp_error error

let test_nested_blocks () =
  let grid =
    layout [ row [slot "narrow" (section "2026"); slot "wide" chart];
             row [slot "standard" table] ] in
  let blocks = [container [grid]] in
  check (result int string) "both group headers and three children" (Ok 5)
    (Tree.message_block_count blocks);
  let expected =
    ["매출"; "분기"; "2026"; Text.document [chart]; "확인\n\n| 결과 |\n| --- |\n| 1,000 |"] in
  check string "one copy in reading order" (String.concat "\n\n" expected) (Text.document blocks);
  let payload = wire blocks in
  List.iter (fun (name, read) -> check (list string) name expected (read payload))
    [ "message", incoming "message"; "app mention", incoming "app_mention"; "history", history ];
  let reverse = layout [row [slot "standard" (container [section "합계"])]] in
  check string "the other nesting order" "분기\n\n매출\n\n합계" (Text.document [reverse])

let test_invalid_tree () =
  let single block = layout [row [slot "standard" block]] in
  let invalid name block =
    match Tree.message_block_count [block] with
    | Error reason ->
      check bool (name ^ " carries its path") true (String.starts_with ~prefix:"blocks[0]" reason)
    | Ok _ -> fail name
  in
  invalid "no two wide blocks" (layout [row [slot "wide" chart; slot "narrow" table]]);
  invalid "exactly half is insufficient"
    (layout [row [slot "standard" chart; slot "standard" (section "caption")]]);
  invalid "empty row" (layout [row []]);
  invalid "four cells" (layout [row (List.init 4 (fun _ -> slot "narrow" (section "hello")))]);
  invalid "six rows" (layout (List.init 6 (fun _ -> row [slot "narrow" (section "hello")])));
  invalid "eleven children" (container (List.init 11 (fun _ -> section "hello")));
  invalid "markdown cannot be inside a layout"
    (single (json {|{"type":"markdown","text":"wrong surface"}|}));
  invalid "alert cannot be sent to a message" (json {|{"type":"alert"}|});
  invalid "a third group" (container [single (container [section "depth"])]);
  invalid "repeating the same group" (single (single (section "depth")));
  check string "an unreadable group does not discard siblings" "앞\n\n뒤"
    (Text.document [section "앞"; layout []; section "뒤"])

let test_cumulative_limits () =
  let valid name blocks =
    match Tree.message_block_count blocks with
    | Ok _ -> ()
    | Error detail -> failf "%s: %s" name detail in
  let refused name blocks = check bool name true (Result.is_error (Tree.message_block_count blocks)) in
  let markdown n = `Assoc ["type", `String "markdown"; "text", `String (String.make n 'a')] in
  let pair = [markdown 6_000; markdown 6_000] in
  valid "combined markdown" pair;
  refused "combined markdown too long" (markdown 1 :: pair);
  let chart_row = layout [row [slot "wide" chart]] in
  valid "together with a nested chart" [chart; chart_row];
  refused "third chart" [chart; chart; container [chart_row]];
  let text n = `Assoc ["type", `String "raw_text"; "text", `String (String.make n 'b')] in
  let cells kind rows =
    `Assoc ["type", `String kind; "caption", `String "results";
            "rows", `List (List.map (fun r -> `List r) rows)] in
  let short n = cells "table" [[text n]] in
  let data n = cells "data_table" [[text 1]; [text n]] in
  valid "the two table budgets are independent"
    [short 5_000; container [short 5_000]; data 9_999; data 9_999];
  refused "combined plain tables" [short 9_999; short 2];
  let action = json {|{"type":"action_cell","element":{"type":"button","value":"not displayed",
       "text":{"type":"plain_text","text":"go"}}}|} in
  let data_button = cells "data_table" [[text 1]; [action]] in
  valid "count only the button text" [data 19_996; data_button];
  refused "button text overflows" [data 19_997; data_button];
  refused "column count changes" [cells "data_table" [[text 1]; [text 1; text 1]]];
  refused "a data table needs a body" [cells "data_table" [[text 1]]];
  refused "a formatted header is not sortable"
    [cells "data_table" [[json {|{"type":"rich_text","elements":[]}|}]; [text 1]]];
  refused "number cell needs a sorting value"
    [cells "data_table" [[text 1]; [json {|{"type":"raw_number","text":"5건"}|}]]]

let test_styled_text () =
  let rich = json {|{"type":"rich_text","elements":[
    {"type":"rich_text_section","elements":[{"type":"text","text":"강조","style":{"bold":true}},
     {"type":"text","text":" "},{"type":"text","text":"a`b","style":{"code":true}}]},
    {"type":"rich_text_list","style":"ordered","offset":4,"elements":[
      {"type":"rich_text_section","elements":[{"type":"text","text":"하나"}]}]},
    {"type":"rich_text_list","style":"bullet","indent":1,"elements":[
      {"type":"rich_text_section","elements":[{"type":"user","user_id":"UBOT"}]}]},
    {"type":"rich_text_quote","elements":[{"type":"text","text":"one\ntwo"}]},
    {"type":"rich_text_preformatted","elements":[{"type":"text","text":"a\nb"}]}
  ]}|} in
  let expected = "**강조** ``a`b``\n5. 하나\n  - @UBOT\n> one\n> two\n    a\n    b" in
  check (list string) "block-only rich message" [expected] (incoming "message" (wire [rich]));
  check (list string) "Slack's generated text mirror is not repeated" []
    (Text.figures (`Assoc ["text", `String "wire body"; "blocks", `List [rich]]))

let test_media_and_controls () =
  let content = json {|{"type":"carousel","elements":[{"type":"card",
    "hero_image":{"type":"image","alt_text":"폭포","image_url":"https://example.org/f.png"},
    "title":{"type":"plain_text","text":"사진"},"body":{"type":"mrkdwn","text":"<@UBOT>"},
    "actions":[{"type":"button","text":{"type":"plain_text","text":"실행"},
      "action_id":"secret-id","value":"secret-value"}]}]}|} in
  let video = json {|{"type":"video","title":{"type":"plain_text","text":"보기"},
      "description":{"type":"plain_text","text":"산책"},"title_url":"https://example.org/watch",
      "video_url":"https://example.org/private-embed"}|} in
  let plan = json {|{"type":"plan","title":"진행","tasks":[{"task_id":"secret-id",
    "title":"읽기","status":"complete","output":{"type":"rich_text","elements":[
     {"type":"rich_text_section","elements":[{"type":"workflow_mention","text":"확인",
       "url":"https://example.org/trigger","workflow_id":"private"}]}]}}]}|} in
  let expected =
    ["![폭포](<https://example.org/f.png>)"; "사진"; "<@UBOT>";
     "보기 (https://example.org/watch)"; "산책"; "진행"; "읽기 · complete"; "확인"] in
  let payload = wire [content; video; plan] in
  check (list string) "only viewer-facing content" expected (incoming "message" payload);
  check (list string) "matching history" expected (history payload);
  let nested = `Assoc ["blocks", `List [content]; "callback_id", `String "secret-id"] in
  check (list string) "attachments with native blocks" (List.take 3 expected)
    (Text.figures (`Assoc ["attachments", `List [nested]]))

let () =
  run "Slack message blocks"
    [ "structure",
      [ test_case "nested message" `Quick test_nested_blocks
      ; test_case "invalid layout" `Quick test_invalid_tree
      ; test_case "shared message budgets" `Quick test_cumulative_limits
      ; test_case "styled text" `Quick test_styled_text
      ; test_case "media and controls" `Quick test_media_and_controls ] ]
