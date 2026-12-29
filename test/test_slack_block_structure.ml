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

let wire ?(text = "") blocks =
  `Assoc ["channel", `String "C1"; "ts", `String "12.01"; "user", `String "U1";
          "text", `String text; "blocks", `List blocks]

let notification item = Yojson.Safe.Util.(item |> member "text" |> to_string)

(* The bot is the one user known by name. *)
let render =
  Slack_wire_text.render
    ~user:(fun ~user_id ~label -> if String.equal user_id "UBOT" then Some "봇" else label)
    ~channel:(fun ~channel_id:_ -> None)
    ~usergroup:(fun ~usergroup_id:_ -> None)

let incoming event_type payload =
  match Gateway.decode_event ~bot_user_id:(Some "UBOT") ~team_id:None ~event_type ~payload with
  | Ok (Gateway.Message_create m) ->
    check string "wire input preserved" (notification payload) m.text;
    check (list string) "no earned mentions" [] m.mentioned_user_ids;
    check bool "no mention in a supplement" false m.mentions_bot;
    Text.shown ~render ~text:m.text m.blocks
  | Ok (Gateway.App_mention m) ->
    check string "mention text preserved" (notification payload) m.text;
    Text.shown ~render ~text:m.text m.blocks
  | Ok _ -> fail "lost message"
  | Error reason -> fail reason

let history item =
  let body =
    Yojson.Safe.to_string (`Assoc ["ok", `Bool true; "has_more", `Bool false;
                                 "messages", `List [item]]) in
  match Slack_rest_client.parse_channel_messages_response ~status:200 ~body with
  | Ok { messages = [row]; _ } ->
    check string "history text preserved" (notification item) row.message.text;
    Text.shown ~render ~text:row.message.text row.message.blocks
  | Ok _ -> fail "missing history item"
  | Error error -> failf "history: %a" Slack_rest_client.pp_error error

(* Every reader gives the same message. *)
let reads name expected payload =
  List.iter
    (fun (reader, read) ->
       check (list string) (name ^ ", " ^ reader) expected (read payload))
    [ "message", incoming "message"; "app mention", incoming "app_mention"; "history", history ]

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
  reads "nested" expected (wire blocks);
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
  let blocks = [section "앞"; layout []; section "뒤"] in
  check string "an unreadable group does not discard siblings"
    "앞\n\n[unread Slack content: layout]\n\n뒤" (Text.document blocks);
  reads "and keeps its place in what is read"
    ["대신 읽는 글"; "앞"; "[unread Slack content: layout]"; "뒤"]
    (wire ~text:"대신 읽는 글" blocks)

let test_group_fields () =
  let grid fallback =
    layout ~fallback [row [slot "standard" (section "primary")]] in
  let invalid name block =
    check bool name true (Result.is_error (Tree.message_block_count [block])) in
  let fallback kind = `Assoc ["type", `String kind] in
  let stable =
    [ `Assoc ["type", `String "context"; "elements", `List [plain "note"]]
    ; fallback "divider"; `Assoc ["type", `String "header"; "text", plain "summary"]
    ; json {|{"type":"image","alt_text":"example","slack_file":{"id":"F1"}}|}
    ; json {|{"type":"rich_text","elements":[{"type":"rich_text_section",
               "elements":[{"type":"text","text":"one"}]}]}|}
    ; section "details"
    ; json {|{"type":"table","rows":[[{"type":"raw_text","text":"summary"}]]}|}
    ; json {|{"type":"video","alt_text":"tour","title":{"type":"plain_text","text":"Tour"},
              "video_url":"https://example.org/embed","thumbnail_url":"https://example.org/t.png"}|} ] in
  check (result int string) "the default view counts the layout and its child"
    (Ok 2) (Tree.message_block_count [grid (`List [])]);
  check (result int string) "fallback replaces the layout and its child"
    (Ok 8) (Tree.message_block_count [grid (`List stable)]);
  invalid "fallback must be an array" (grid (`String "copy"));
  reads "invalid fallback does not erase the displayed rows" ["분기"; "primary"]
    (wire [grid (`String "copy")]);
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

let test_fallback_table_limits () =
  let cell text = `Assoc ["type", `String "raw_text"; "text", `String text] in
  let table rows = `Assoc ["type", `String "table"; "rows", `List rows] in
  let grid primary fallback = layout ~fallback:(`List [fallback]) [row [slot "standard" primary]] in
  let short = `List [cell "x"] in
  let wide = `List (List.init 21 (fun _ -> cell "x")) in
  let large = table [`List [cell (String.make 6000 'x')]] in
  let refused name blocks = check bool name true (Result.is_error (Tree.message_block_count blocks)) in
  refused "fallback table row limit" [grid (section "x") (table (List.init 101 (fun _ -> short)))];
  refused "fallback table column limit" [grid (section "x") (table [wide])];
  refused "fallback shares the table budget with surrounding blocks"
    [large; container [grid (section "x") large]];
  check (result int string) "the two layouts spend separate table budgets"
    (Ok 2) (Tree.message_block_count [grid large large])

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
  let alternate n fallback =
    `Assoc ["type", `String "action_cell";
            "element", `Assoc ["type", `String "button"; "text", plain (String.make n 'a')];
            "fallback", fallback] in
  let pair = cells "data_table" [[text 1; text 1]; [alternate 75 (text 1); alternate 1 (text 75)]] in
  valid "budget counts one coherent client view" [data 19_921; pair];
  refused "fallback must fit across the message"
    [data 19_996; cells "data_table" [[text 1]; [alternate 1 (text 3)]]];
  refused "button text must fit even if the replacement is short"
    [cells "data_table" [[text 1]; [alternate 76 (text 1)]]];
  refused "action cells cannot be nested in fallbacks"
    [cells "data_table" [[text 1]; [alternate 1 action]]];
  refused "column count changes" [cells "data_table" [[text 1]; [text 1; text 1]]];
  refused "a data table needs a body" [cells "data_table" [[text 1]]];
  refused "a formatted header is not sortable"
    [cells "data_table" [[json {|{"type":"rich_text","elements":[]}|}]; [text 1]]];
  refused "number cell needs a sorting value"
    [cells "data_table" [[text 1]; [json {|{"type":"raw_number","text":"5건"}|}]]]

let test_authored_charts_and_embeds () =
  let refused name block =
    check bool name true (Result.is_error (Tree.message_block_count [block])) in
  let point label value = `Assoc ["label", `String label; "value", `Int value] in
  let series name points = `Assoc ["name", `String name; "data", `List points] in
  let plotted body = `Assoc ["type", `String "data_visualization"; "title", `String "Sales"; "chart", body] in
  let axes rows = plotted (`Assoc ["type", `String "area"; "series", `List rows;
    "axis_config", `Assoc ["categories", `List [`String "Mon"; `String "Tue"]]]) in
  let reversed = [point "Tue" 7; point "Mon" (-1)] in
  let good = axes [series "orders" reversed] in
  check bool "area charts allow negative data" true (Result.is_ok (Tree.message_block_count [good]));
  refused "missing category" (axes [series "orders" [point "Mon" 3]]);
  refused "duplicate observation" (axes [series "orders" [point "Tue" 3; point "Tue" 4]]);
  refused "duplicate series name" (axes [series "orders" reversed; series "orders" reversed]);
  refused "measures the same emoji units as the chart fence"
    (axes [series (String.concat "" (List.init 11 (fun _ -> "📈"))) reversed]);
  refused "nonpositive pie slice" (plotted (`Assoc ["type", `String "pie";
      "segments", `List [point "X" 0]]));
  let video url title =
    `Assoc ["type", `String "video"; "alt_text", `String "Demo"; "title", title;
            "author_name", `String "Min"; "provider_name", `String "Studio";
            "thumbnail_url", `String "https://example.org/poster";
            "video_url", `String url] in
  let embed = "https://example.org/embed" in
  let demo = video embed (plain "Demo") in
  check bool "published video" true (Result.is_ok (Tree.message_block_count [demo]));
  reads "a video shows people and provider, not its iframe URL" ["Demo"; "Min · Studio"] (wire [demo]);
  refused "a video needs an HTTPS player" (video "http://example.org/embed" (plain "Demo"));
  refused "video title is a plain text object" (video embed (`String "Demo"));
  refused "video title takes fewer than 200 characters" (video embed (plain (String.make 200 'v')));
  refused "card actions must be buttons" (json {|{"type":"card","actions":[{"type":"image"}]}|});
  refused "a disabled tooltip needs a disabled button" (json {|{"type":"actions","elements":[
    {"type":"button","text":{"type":"plain_text","text":"go"},
     "disabled_reason":{"type":"plain_text","text":"try tomorrow"}}]}|})
;;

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
  let expected = "**강조** ``a`b``\n5. 하나\n  - @봇\n> one\n> two\n```\na\nb\n```" in
  reads "a message of blocks alone" [expected] (wire [rich]);
  reads "blocks beside a notification" [expected] (wire ~text:"notification" [rich]);
  let sentence elements =
    `Assoc ["type", `String "rich_text"; "elements", `List [
      `Assoc ["type", `String "rich_text_section"; "elements", json elements]]] in
  reads "a marker stays off the spaces" ["**제목**\n본문"]
    (wire [sentence {|[{"type":"text","text":"제목\n","style":{"bold":true}},
                       {"type":"text","text":"본문"}]|}]);
  reads "a link with its label, and one without"
    ["[자료](https://example.org/a|b) https://example.org mailto:a@example.org"]
    (wire [sentence {|[{"type":"link","url":"https://example.org/a|b","text":"자료"},
                       {"type":"text","text":" "},
                       {"type":"link","url":"https://example.org"},
                       {"type":"text","text":" "},
                       {"type":"link","url":"mailto:a@example.org"}]|}]);
  (* Slack's own link and characters as wee-slack/wee-slack and rusq/slackdump
     keep them (tests/test_render_blocks.py, internal/fixtures). *)
  reads "an address Slack escaped, beside characters it did not"
    ["[test](https://example.com/?a=1&b=2) <MARQUEE> &amp;"]
    (wire [sentence {|[{"type":"link","url":"https://example.com/?a=1&amp;b=2","text":"test"},
                       {"type":"text","text":" <MARQUEE> &amp;"}]|}])

(* The list is Slack's own event as zulip/zulip keeps it
   (zerver/webhooks/slack/fixtures/message_with_bullet_points.json). *)
let test_typed_message_is_read_once () =
  let typed text elements =
    wire ~text [`Assoc ["type", `String "rich_text"; "elements", json elements]] in
  reads "an empty paragraph separates readable sections" ["first\n\nlast"]
    (typed "first\n\nlast"
       {|[{"type":"rich_text_section","elements":[{"type":"text","text":"first"}]},
          {"type":"rich_text_section","elements":[]},
          {"type":"rich_text_section","elements":[{"type":"text","text":"last"}]}]|});
  reads "a list" ["- list three\n- list two"]
    (typed "• list three\n• list two"
       {|[{"type":"rich_text_list","style":"bullet","indent":0,"elements":[
           {"type":"rich_text_section","elements":[{"type":"text","text":"list three"}]},
           {"type":"rich_text_section","elements":[{"type":"text","text":"list two"}]}]}]|});
  reads "a sentence, a code block and a quote" ["run this\n\n```\nmake\n```\n> it said no"]
    (typed "run this\n```make```\n&gt; it said no"
       {|[{"type":"rich_text_section","elements":[{"type":"text","text":"run this\n"}]},
          {"type":"rich_text_preformatted","elements":[{"type":"text","text":"make"}]},
          {"type":"rich_text_quote","elements":[{"type":"text","text":"it said no"}]}]|});
  let sentence =
    json {|{"type":"rich_text","elements":[{"type":"rich_text_section","elements":[
             {"type":"text","text":"numbers"}]}]}|} in
  reads "a table is in no text field"
    ["numbers"; "확인\n\n| 결과 |\n| --- |\n| 1,000 |"]
    (wire ~text:"numbers" [sentence; table])

(* Slack's own event as zulip/zulip keeps it
   (zerver/webhooks/slack/fixtures/message_with_channel_mentions.json). A name
   Slack wrote beside an id is in the [text] alone. *)
let test_a_mention_keeps_the_name_slack_wrote () =
  let elements = json {|[{"type":"rich_text_section","elements":[
    {"type":"channel","channel_id":"C06NRA6JLER"},{"type":"text","text":" "},
    {"type":"channel","channel_id":"C06P6T3QGD7"},
    {"type":"text","text":" message with channel mentions"}]}]|} in
  reads "a channel" ["#zulip-mirror #general message with channel mentions"]
    (wire
       ~text:"<#C06NRA6JLER|zulip-mirror> <#C06P6T3QGD7|general> message with channel mentions"
       [`Assoc ["type", `String "rich_text"; "elements", elements]])

(* An app that posts for a person sends the person's words as one block, a
   line naming the app as another, and both in one [text]. *)
let test_a_post_an_app_made_is_read_once () =
  let words = json {|{"type":"rich_text","elements":[{"type":"rich_text_section","elements":[
    {"type":"user","user_id":"UBOT"},{"type":"text","text":" A & B "},
    {"type":"text","text":"중요","style":{"bold":true}},{"type":"text","text":" "},
    {"type":"link","url":"https://example.org","text":"자료"}]}]}|} in
  let signature = json {|{"type":"context","elements":[
    {"type":"mrkdwn","text":"*Sent using* <@U2|앱>"}]}|} in
  let text = "<@UBOT> A &amp; B *중요* <https://example.org|자료>\n*Sent using* <@U2|앱>" in
  let expected = ["@봇 A & B **중요** [자료](https://example.org)"; "*Sent using* @앱"] in
  List.iter (fun origin ->
    let payload = `Assoc (origin @ Yojson.Safe.Util.to_assoc (wire ~text [words; signature])) in
    check (list string) "in history" expected (history payload);
    match Gateway.decode_event ~bot_user_id:(Some "UBOT") ~team_id:None ~event_type:"message" ~payload with
    | Ok (Gateway.Message_create m) ->
      check string "raw wire formatting survives" text m.text;
      check (list string) "the text says who is mentioned" ["UBOT"; "U2"] m.mentioned_user_ids;
      check (list string) "on receipt" expected (Text.shown ~render ~text:m.text m.blocks)
    | Ok _ | Error _ -> fail "lost a message an app made")
    [ []; ["app_id", `String "A1"]; ["bot_id", `String "B1"]
    ; ["bot_profile", `Assoc ["id", `String "B1"]] ]

(* Slack adds kinds. What one says may be in [text] alone, and what stands
   around it is read. *)
let test_an_unknown_kind_is_named () =
  let unknown = json {|{"type":"future_block","value":"private"}|} in
  check bool "an unknown block cannot leave as an approved post" true
    (Result.is_error (Tree.message_block_count [unknown]));
  reads "a block" ["주간 요약"; "앞"; "[unread Slack content: future_block]"; "뒤"]
    (wire ~text:"주간 요약" [section "앞"; unknown; section "뒤"]);
  let sentence = json {|{"type":"rich_text","elements":[{"type":"rich_text_section","elements":[
    {"type":"text","text":"본문 "},{"type":"future_element","value":"private"}]}]}|} in
  reads "an element" ["본문 전체"; "본문 [unread Slack content: future_element]"]
    (wire ~text:"본문 전체" [sentence]);
  let unnamed = json {|{"type":"rich_text","elements":[{"type":"rich_text_section","elements":[
    {"type":"text","text":"참고 "},{"type":"canvas","canvas_id":"private"}]}]}|} in
  reads "an element without its label"
    ["참고 [계획](https://example.org/plan)"; "참고 [unread Slack content: canvas]"]
    (wire ~text:"참고 <https://example.org/plan|계획>" [unnamed]);
  let cells = json {|{"type":"table","rows":[
    [{"type":"raw_text","text":"항목"},{"type":"raw_text","text":"값"}],
    [{"type":"raw_text","text":"합계"},{"type":"future_cell","value":"private"}]]}|} in
  reads "a cell"
    ["알림"; "| 항목 | 값 |\n| --- | --- |\n| 합계 | \\[unread Slack content: future\\_cell\\] |"]
    (wire ~text:"알림" [cells]);
  let buttons = json {|{"type":"actions","elements":[{"type":"button","action_id":"a","value":"private",
    "text":{"type":"plain_text","text":"실행"}}]}|} in
  reads "blocks with nothing to read" ["승인 요청"]
    (wire ~text:"승인 요청" [json {|{"type":"divider"}|}; buttons]);
  let link = json {|{"type":"button","action_id":"private","url":"https://example.org/1",
    "text":{"type":"plain_text","text":"로그"}}|} in
  reads "a button that opens an address" ["배포 실패"; "로그 (https://example.org/1)"]
    (wire ~text:"배포 실패" [`Assoc ["type", `String "section"; "accessory", link;
      "text", json {|{"type":"mrkdwn","text":"배포 실패"}|}]]);
  reads "nothing but such a button" ["배포 실패"; "로그 (https://example.org/1)"]
    (wire ~text:"배포 실패" [`Assoc ["type", `String "actions"; "elements", `List [link]]]);
  reads "such a button in a cell" ["| 결과 |\n| --- |\n| 로그 (https://example.org/1) |"]
    (wire ~text:"알림" [`Assoc ["type", `String "table"; "rows", `List
      [ `List [json {|{"type":"raw_text","text":"결과"}|}]
      ; `List [`Assoc ["type", `String "action_cell"; "element", link]] ]]]);
  reads "what a field asks for" ["마감일"; "평일만"]
    (wire ~text:"알림" [json {|{"type":"input","label":{"type":"plain_text","text":"마감일"},
      "hint":{"type":"plain_text","text":"평일만"},
      "element":{"type":"datepicker","action_id":"private"}}|}])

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
    ["![폭포](<https://example.org/f.png>)"; "사진"; "@봇";
     "보기 (https://example.org/watch)"; "산책"; "진행"; "읽기 · complete"; "확인"] in
  let payload = wire [content; video; plan] in
  check (list string) "only viewer-facing content" expected (incoming "message" payload);
  check (list string) "matching history" expected (history payload);
  (* The uri library raises on this host, and the raise lost the message. *)
  let unreadable = json {|{"type":"image","alt_text":"지도",
    "image_url":"https://99999999999999999999.example.org/m.png"}|} in
  check (list string) "a picture whose address cannot be read keeps its words" ["지도"]
    (incoming "message" (wire [unreadable]));
  let nested = `Assoc ["blocks", `List [content]; "callback_id", `String "secret-id"] in
  check (list string) "attachments with native blocks" (List.take 3 expected)
    (Text.shown ~render ~text:"" (Text.of_message (`Assoc ["attachments", `List [nested]])))

let test_rich_content_and_notifications () =
  let rich = json {|{"type":"rich_text","elements":[
    {"type":"rich_text_section","elements":[
      {"type":"text","text":"승인","style":{"underline":true,"highlight":true}},
      {"type":"text","text":" "},{"type":"user","user_id":"UBOT"},
      {"type":"text","text":" "},{"type":"date","timestamp":1700000000,"format":"{date_short}",
       "fallback":"Nov 14","url":"https://example.org/calendar"},
      {"type":"text","text":" "},{"type":"file","file_id":"F1","url":"private"},
      {"type":"link","text":"표시","url":"https://example.org/internal","style":{"unlink":true}}]},
    {"type":"rich_text_list","style":"ordered","indent":2,"offset":2,"border":0,
      "elements":[{"type":"rich_text_section","elements":[{"type":"text","text":"next"}]}]},
    {"type":"rich_text_preformatted","language":"ocaml","border":1,
      "elements":[{"type":"text","text":"let x = \"<@U2>\""}]},
    {"type":"rich_text_quote","elements":[{"type":"text","text":"next line"}]}]}|} in
  let blocks = [rich] in
  check bool "the form can be sent" true (Result.is_ok (Tree.message_block_count blocks));
  let expected =
    "<mark><u>승인</u></mark> @봇 [Nov 14](https://example.org/calendar) [file F1]표시\n"
    ^ "    3. next\n```ocaml\nlet x = \"<@U2>\"\n```\n> next line" in
  reads "formatted message" [expected] (wire ~text:"fallback" blocks);
  check (result (list string) string) "only a genuine user element calls someone" (Ok ["UBOT"])
    (Text.notification_targets blocks);
  let _, files = Text.with_files (wire blocks) in
  check bool "a file link alone does not authorize a download" true (files = []);
  let grid = layout ~fallback:(`List [json {|{"type":"section",
      "text":{"type":"mrkdwn","text":"<@WFALLBACK>"}}|}])
      [row [slot "standard" (section "<@UEXAMPLE>")]] in
  check (result (list string) string) "fallback calls someone even when the primary is plain"
    (Ok ["WFALLBACK"]) (Text.notification_targets [grid]);
  let broadcast = json {|{"type":"rich_text","elements":[{"type":"rich_text_section",
      "elements":[{"type":"broadcast","range":"everyone"}]}]}|} in
  check bool "the post does not notify a whole workspace" true
    (Result.is_error (Text.notification_targets [broadcast]))
;;

let test_invalid_rich_text_and_message_fields () =
  let invalid name block =
    check bool name true (Result.is_error (Tree.message_block_count [block])) in
  let bad style = `Assoc ["type", `String "rich_text"; "elements", `List [
    `Assoc ["type", `String "rich_text_list"; "style", `String style;
      "elements", json {|[{"type":"rich_text_section","elements":[{"type":"text","text":"1"}]}]|}]]] in
  invalid "list style" (bad "numbered");
  reads "unknown list is not silently rendered as bullets"
    ["one"; "[unread Slack content: rich_text_list]"] (wire ~text:"one" [bad "numbered"]);
  let partial = json {|{"type":"rich_text","elements":[
    {"type":"rich_text_list","style":"bullet","elements":[
      {"type":"rich_text_section","elements":[{"type":"text","text":"before"}]},
      {"type":"unknown"},
      {"type":"rich_text_section","elements":42},
      {"type":"rich_text_section","elements":[{"type":"date","fallback":"Nov 14"}]}]}]}|} in
  reads "valid list entries survive unreadable siblings"
    ["- before\n- [unread Slack content: unknown]\n- [unread Slack content: rich_text_section]\n- Nov 14"]
    (wire [partial]);
  invalid "a malformed list remains invalid for posting" partial;
  invalid "nesting a list directly" (json {|{"type":"rich_text","elements":[
    {"type":"rich_text_list","style":"bullet","elements":[{"type":"rich_text_list"}]}]}|});
  let pre = json {|{"type":"rich_text","elements":[{"type":"rich_text_preformatted",
     "elements":[{"type":"user","user_id":"UBOT"}]}]}|} in
  invalid "no mentions inside preformatted content" pre;
  invalid "same grammar for a nested table cell"
    (`Assoc ["type", `String "table"; "rows", `List [`List [pre]]]);
  invalid "same grammar for a container title"
    (`Assoc ["type", `String "container"; "rich_text_title", pre; "child_blocks", `List [section "x"]]);
  invalid "styles are booleans" (json {|{"type":"rich_text","elements":[{"type":"rich_text_section",
    "elements":[{"type":"text","text":"A","style":{"bold":1}}]}]}|});
  invalid "a date needs a format" (json {|{"type":"rich_text","elements":[{"type":"rich_text_section",
    "elements":[{"type":"date","timestamp":10}]}]}|});
  invalid "a section needs text or fields" (json {|{"type":"section"}|});
  invalid "field length" (`Assoc ["type", `String "section";
      "fields", `List [plain (String.make 2001 'x')]]);
  invalid "header length" (`Assoc ["type", `String "header"; "text", plain (String.make 151 'x')]);
  invalid "context maximum" (`Assoc ["type", `String "context";
      "elements", `List (List.init 11 (fun _ -> plain "a"))]);
  invalid "two hosted image sources" (json {|{"type":"image","alt_text":"caption",
      "slack_file":{"id":"F1","url":"private"}}|});
  invalid "hosted and public image at once" (json {|{"type":"section",
      "text":{"type":"plain_text","text":"meeting"},"accessory":{"type":"image","alt_text":"agenda",
        "slack_file":{"id":"F1"},"image_url":"https://example.org/p.png"}}|});
  invalid "read-only remote file blocks" (json {|{"type":"file","external_id":"1","source":"remote"}|});
  invalid "invalid accessible row heading" (json {|{"type":"data_table","caption":"numbers",
      "row_header_column_index":1,"rows":[[{"type":"raw_text","text":"a"}],
      [{"type":"raw_text","text":"b"}]]}|});
  invalid "a repeated task identifier" (json {|{"type":"plan","title":"Review","tasks":[
    {"task_id":"run","title":"One","status":"complete"},{"task_id":"run","title":"Two","status":"error"}]}|});
  invalid "a plan task rejects a different block type"
    (json {|{"type":"plan","title":"Review","tasks":[
      {"type":"section","task_id":"run","title":"Prepare","status":"pending"}]}|});
  invalid "a plan task rejects a non-string type"
    (json {|{"type":"plan","title":"Review","tasks":[
      {"type":42,"task_id":"run","title":"Prepare","status":"pending"}]}|});
  let pending = json {|{"type":"plan","title":"Review","tasks":[
    {"task_id":"run","title":"Prepare","status":"pending"},
    {"type":"task_card","task_id":"next","title":"Check","status":"pending"}]}|} in
  check (result int string) "plan accepts pending tasks with and without an explicit task card type"
    (Ok 1) (Tree.message_block_count [pending]);
  check string "pending status survives reading" "Review\n\nPrepare · pending\n\nCheck · pending"
    (Text.document [pending]);
  invalid "a plan task with explicit null has a malformed discriminator"
    (json {|{"type":"plan","title":"Review","tasks":[
      {"type":null,"task_id":"run","title":"Prepare","status":"pending"}]}|});
  invalid "a plan task type cannot be declared twice"
    (json {|{"type":"plan","title":"Review","tasks":[
      {"type":"task_card","type":"task_card","task_id":"run","title":"Prepare","status":"pending"}]}|});
  invalid "a standalone task card still requires a supported status"
    (json {|{"type":"task_card","task_id":"run","title":"Prepare","status":"pending"}|});
  let task = json {|{"type":"task_card","title":"검토","task_id":"check","status":"complete",
     "sources":[{"type":"url","url":"https://example.org/proof","text":"근거"}]}|} in
  check bool "task includes an attributed source" true (Result.is_ok (Tree.message_block_count [task]));
  reads "sources are visible" ["검토 · complete"; "근거 (https://example.org/proof)"] (wire [task])
;;

let test_secondary_fields () =
  let attached = json {|[
    {"pretext":"start","author_name":"Reporter","title":"Summary","title_link":"https://example.org",
     "text":"literal <@UBOT>","mrkdwn_in":["fields"],"private_metadata":"hidden",
     "fields":[{"title":"owner","value":"<@UBOT>"}],"footer":"end","fallback":"hidden",
     "actions":[{"text":"hidden","value":"hidden"}],
     "blocks":[{"type":"context","elements":[{"type":"plain_text","text":"inside"}]}]},
    {"fallback":"plain fallback","callback_id":"hidden"}
  ]|} in
  let payload = `Assoc (("attachments",attached) :: Yojson.Safe.Util.to_assoc (wire ~text:"body" [])) in
  reads "legacy attachments keep visible text in order"
    ["body"; "start"; "Reporter"; "[Summary](https://example.org)"; "literal <@UBOT>";
     "owner — @봇"; "inside"; "end"; "plain fallback"] payload;
  check bool "authorship requires a separate standing" true
    (Text.has_secondary_content (Text.of_message payload))
;;

let () =
  run "Slack message blocks"
    [ "structure",
      [ test_case "nested message" `Quick test_nested_blocks
      ; test_case "invalid layout" `Quick test_invalid_tree
      ; test_case "layout fallback and container headings" `Quick test_group_fields
      ; test_case "plain table rows and nested error paths" `Quick test_plain_tables
      ; test_case "fallback table budgets" `Quick test_fallback_table_limits
      ; test_case "authored chart data, video and buttons" `Quick test_authored_charts_and_embeds
      ; test_case "shared message budgets" `Quick test_cumulative_limits
      ; test_case "rich content and notifications" `Quick test_rich_content_and_notifications
      ; test_case "authored message fields" `Quick test_invalid_rich_text_and_message_fields
      ; test_case "secondary attachments" `Quick test_secondary_fields
      ; test_case "styled text" `Quick test_styled_text
      ; test_case "a typed message is read once" `Quick test_typed_message_is_read_once
      ; test_case "a mention keeps the name Slack wrote" `Quick
          test_a_mention_keeps_the_name_slack_wrote
      ; test_case "a post an app made is read once" `Quick test_a_post_an_app_made_is_read_once
      ; test_case "an unknown kind is named" `Quick test_an_unknown_kind_is_named
      ; test_case "a token in a table" `Quick test_a_token_in_a_table_is_masked
      ; test_case "media and controls" `Quick test_media_and_controls ] ]
