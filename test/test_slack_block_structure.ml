open Alcotest

module Tree = Slack_block_structure
module Text = Slack_block_text
module Gateway = Slack_gateway_state

let json = Yojson.Safe.from_string
let plain text = `Assoc ["type", `String "plain_text"; "text", `String text]
let section text = `Assoc ["type", `String "section"; "text", plain text]
let slot width block = `Assoc ["width", `String width; "block", block]
let row items = `Assoc ["items", `List items]
let layout ?fallback rows =
  `Assoc (["type", `String "layout"; "label", `String "분기"; "is_label_visible", `Bool true;
           "rows", `List rows]
          @ Option.to_list (Option.map (fun value -> "fallback", value) fallback))
let container children =
  `Assoc ["type", `String "container"; "title", plain "매출"; "child_blocks", `List children]

let chart = json {|{"type":"data_visualization","title":"Sales","chart":{"type":"bar",
   "axis_config":{"categories":["Jan"]},"series":[{"name":"A","data":[{"label":"Jan","value":5}]}]}}|}
let table = json {|{"type":"data_table","caption":"확인","rows":[[{"type":"raw_text","text":"결과"}],
    [{"type":"raw_number","text":"1,000","value":1000}]]}|}

let wire ?(text = "") ?bot_id blocks =
  `Assoc (["channel", `String "C1"; "ts", `String "12.01"; "user", `String "U1";
           "text", `String text; "blocks", `List blocks]
          @ Option.to_list (Option.map (fun id -> "bot_id", `String id) bot_id))

(* An app's own notification and body. *)
let posted ~text blocks = wire ~text ~bot_id:"B1" blocks

let notification item = Yojson.Safe.Util.(item |> member "text" |> to_string)

let incoming event_type payload =
  match Gateway.decode_event ~bot_user_id:(Some "UBOT") ~team_id:None ~event_type ~payload with
  | Ok (Gateway.Message_create m) ->
    check string "wire input preserved" (notification payload) m.text;
    check (list string) "no earned mentions" [] m.mentioned_user_ids;
    check bool "no mention in a supplement" false m.mentions_bot;
    m.figures
  | Ok (Gateway.App_mention m) ->
    check string "mention text preserved" (notification payload) m.text;
    m.figures
  | Ok _ -> fail "lost message"
  | Error reason -> fail reason

let history item =
  let body =
    Yojson.Safe.to_string (`Assoc ["ok", `Bool true; "has_more", `Bool false;
                                 "messages", `List [item]]) in
  match Slack_rest_client.parse_channel_messages_response ~status:200 ~body with
  | Ok { messages = [row]; _ } ->
    check string "history text preserved" (notification item) row.message.text;
    row.message.figures
  | Ok _ -> fail "missing history item"
  | Error error -> failf "history: %a" Slack_rest_client.pp_error error

let test_nested_blocks () =
  let grid =
    layout ~fallback:(`List [section "fallback copy"])
           [ row [slot "narrow" (section "2026"); slot "wide" chart];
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

let test_group_fields () =
  let grid fallback =
    layout ~fallback [row [slot "standard" (section "primary")]] in
  let invalid name block =
    check bool name true (Result.is_error (Tree.message_block_count [block])) in
  let fallback kind = `Assoc ["type", `String kind] in
  let stable = List.map fallback
      ["context"; "divider"; "header"; "image"; "rich_text"; "section"; "table"; "video"] in
  List.iter (fun items ->
    check (result int string) "only the layout and its visible child count"
      (Ok 2) (Tree.message_block_count [grid (`List items)])) [ []; stable ];
  invalid "fallback must be an array" (grid (`String "copy"));
  invalid "fallback items must be blocks" (grid (`List [`String "copy"]));
  invalid "a child layout is not a fallback" (grid (`List [grid (`List [])]));
  invalid "markdown is not a fallback" (grid (`List [fallback "markdown"]));
  let panel fields = `Assoc (["type", `String "container";
                              "child_blocks", `List [section "body"]] @ fields) in
  let mrkdwn = json {|{"type":"mrkdwn","text":"*summary*"}|} in
  invalid "plain title requires type" (panel ["title", `Assoc ["text", `String "title"]]);
  invalid "mrkdwn title" (panel ["title", mrkdwn]);
  invalid "non-text subtitle"
    (panel ["title", plain "title"; "subtitle", json {|{"type":"image","text":"x"}|}]);
  invalid "rich title needs elements" (panel ["rich_text_title", fallback "rich_text"]);
  let rich = json {|{"type":"rich_text","elements":[{"type":"rich_text_section",
    "elements":[{"type":"text","text":"headline"}]}]}|} in
  let blocks = [panel ["title", plain "title"; "rich_text_title", rich; "subtitle", mrkdwn]] in
  check (result int string) "rich title and mrkdwn subtitle" (Ok 2)
    (Tree.message_block_count blocks);
  check (list string) "rich title takes precedence" ["headline"; "*summary*"; "body"]
    (history (wire blocks))

let test_plain_tables () =
  let table rows = `Assoc ["type", `String "table";
                            "rows", `List (List.map (fun cells -> `List cells) rows)] in
  let text value = `Assoc ["type", `String "raw_text"; "text", `String value] in
  let number = json {|{"type":"raw_number","text":"1,234","value":1234}|} in
  let blocks = [table [[text "A|B"; text "C"]]; table [[text "D"]; [text "E"; number]]] in
  let expected = ["A\\|B | C"; "D\nE | 1,234"] in
  check (result int string) "header-only and uneven plain tables fit" (Ok 2)
    (Tree.message_block_count blocks);
  check string "posted rows survive" (String.concat "\n\n" expected) (Text.document blocks);
  check (list string) "incoming rows survive" expected (incoming "message" (wire blocks));
  check (list string) "history rows survive" expected (history (wire blocks));
  let malformed = table [[text "D"]; [text "E"; json {|{"type":"raw_number","text":"missing"}|}]] in
  let nested = container [section "intro"; layout [row [slot "standard" malformed]]] in
  match Tree.message_block_count [section "start"; nested] with
  | Error reason ->
    check string "the invalid number is located at the exact nested cell"
      "blocks[1].child_blocks[1].rows[0].items[0].block.rows[1][1].value"
      (List.hd (String.split_on_char ' ' reason))
  | Ok _ -> fail "accepted a malformed nested number"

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
  let payload = posted ~text:"notification" [rich] in
  List.iter (fun read -> check (list string) "rich body distinct from notification" [expected]
    (read payload)) [incoming "message"; incoming "app_mention"; history];
  let fields = Yojson.Safe.Util.to_assoc (wire ~text:"notification" [rich]) in
  List.iter (fun origin ->
    let attributed = `Assoc (origin :: fields) in
    check (list string) "app attribution preserves a distinct rich body" [expected]
      (history attributed))
    ["app_id", `String "A1"; "bot_profile", `Assoc ["id", `String "B1"]];
  let mirror = json {|{"type":"rich_text","elements":[{"type":"rich_text_section","elements":[
    {"type":"user","user_id":"UBOT"},{"type":"text","text":" A & B "},
    {"type":"text","text":"중요","style":{"bold":true}},
    {"type":"link","url":"https://example.org","text":"자료"}]}]}|} in
  let text = "<@UBOT|bot> A &amp; B *중요*<https://example.org|자료>" in
  let payload = posted ~text [mirror; rich] in
  check (list string) "only the actual mirror is hidden in history" [expected] (history payload);
  match Gateway.decode_event ~bot_user_id:(Some "UBOT") ~team_id:None ~event_type:"message" ~payload with
  | Ok (Gateway.Message_create m) ->
    check string "raw wire formatting survives" text m.text;
    check (list string) "wire mention survives" ["UBOT"] m.mentioned_user_ids;
    check (list string) "only the actual mirror is hidden on receipt" [expected] m.figures
  | Ok _ | Error _ -> fail "lost a message with an authored mention"

(* The list is Slack's own event as zulip/zulip keeps it
   (zerver/webhooks/slack/fixtures/message_with_bullet_points.json). *)
let test_typed_message_is_read_once () =
  let typed text elements =
    wire ~text [`Assoc ["type", `String "rich_text"; "elements", json elements]] in
  let readers =
    [ "message", incoming "message"; "app mention", incoming "app_mention"; "history", history ] in
  let once name payload =
    List.iter (fun (reader, read) -> check (list string) (name ^ ", " ^ reader) [] (read payload))
      readers in
  once "a list"
    (typed "• list three\n• list two"
       {|[{"type":"rich_text_list","style":"bullet","indent":0,"elements":[
           {"type":"rich_text_section","elements":[{"type":"text","text":"list three"}]},
           {"type":"rich_text_section","elements":[{"type":"text","text":"list two"}]}]}]|});
  once "a sentence, a code block and a quote"
    (typed "run this\n```make```\n&gt; it said no"
       {|[{"type":"rich_text_section","elements":[{"type":"text","text":"run this\n"}]},
          {"type":"rich_text_preformatted","elements":[{"type":"text","text":"make"}]},
          {"type":"rich_text_quote","elements":[{"type":"text","text":"it said no"}]}]|});
  let sentence =
    json {|{"type":"rich_text","elements":[{"type":"rich_text_section","elements":[
             {"type":"text","text":"numbers"}]}]}|} in
  check (list string) "a table is in no text field"
    ["확인\n\n| 결과 |\n| --- |\n| 1,000 |"]
    (incoming "message" (wire ~text:"numbers" [sentence; table]))

(* The table is decoded before the message has a Keeper, so its cells reach
   the later mask behind backslashes. *)
let test_a_token_in_a_table_is_masked () =
  let token = "ghp_" ^ String.make 36 'a' in
  let cell text = `Assoc ["type", `String "raw_text"; "text", `String text] in
  let table =
    `Assoc ["type", `String "table"; "rows", `List [ `List [cell "key"]; `List [cell token] ]] in
  let expected = ["| key |\n| --- |\n| \\[REDACTED\\] |"] in
  check (list string) "a message" expected (incoming "message" (wire [table]));
  check (list string) "history" expected (history (wire [table]))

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
      ; test_case "layout fallback and container headings" `Quick test_group_fields
      ; test_case "plain table rows and nested error paths" `Quick test_plain_tables
      ; test_case "shared message budgets" `Quick test_cumulative_limits
      ; test_case "styled text" `Quick test_styled_text
      ; test_case "a typed message is read once" `Quick test_typed_message_is_read_once
      ; test_case "a token in a table" `Quick test_a_token_in_a_table_is_masked
      ; test_case "media and controls" `Quick test_media_and_controls ] ]
