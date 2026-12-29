(* Keeper_chat_slack_chart turns a Keeper's ```chart fence into Slack's
   data_visualization block (RFC a-keeper-uses-slack-to-the-full §3.6 R2).
   These cases pin the block Slack gets, the limits that keep a chart as
   code, and that a streamed prefix stays a prefix of the answer. *)

open Alcotest

module Chart = Masc.Keeper_chat_slack_chart

let fence json = "```chart\n" ^ json ^ "\n```"

let bar =
  {|{"type":"bar","title":"Sales","labels":["Q1","Q2"],"series":[{"label":"A","values":[1,2]},{"label":"B","values":[3,4]}],"xLabel":"quarter"}|}

let bar_description = "Sales\nquarter · Q1, Q2\nA = 1, 2\nB = 3, 4"

let split_keep text = Chart.split ~open_fence:Keep text
let json_list blocks = List.map (fun block -> Yojson.Safe.to_string block) blocks

let contains haystack needle =
  let rec scan i =
    i + String.length needle <= String.length haystack
    && (String.sub haystack i (String.length needle) = needle || scan (i + 1))
  in
  scan 0

let test_slack_chart_keeps_observations () =
  let module Blocks = Masc.Keeper_chat_blocks in
  let read source =
    let block = Yojson.Safe.from_string source in
    let checked = Slack_block_structure.message_block_count [block] in
    (match checked with Ok _ -> () | Error detail -> fail detail);
    match Blocks.parse_text_to_blocks (Slack_block_text.document [block]) with
    | [ Blocks.Chart chart ] -> chart
    | _ -> fail "an incoming Slack visualization did not reach the chart reader"
  in
  let area = read {|{"type":"data_visualization","title":"Sales","chart":{"type":"area",
    "axis_config":{"categories":["Mon","Tue"]},"series":[{"name":"orders","data":[
      {"label":"Tue","value":7},{"label":"Mon","value":-1}]}]}}|} in
  (match area.series with
   | [series] ->
     check (list (pair string (float 0.))) "values follow category names"
       ["Mon", -1.; "Tue", 7.] (List.combine (Blocks.chart_categories area) series.values)
   | _ -> fail "one series expected");
  let pie = read {|{"type":"data_visualization","title":"By region","chart":{"type":"pie",
    "segments":[{"label":"Seoul","value":14}]}}|} in
  check (list (pair string (float 0.))) "one slice retains its own label"
    ["Seoul", 14.] (Blocks.pie_slices pie)
;;

let test_a_bar_chart_becomes_a_slack_chart () =
  let split = split_keep ("Sales went up.\n\n" ^ fence bar ^ "\n\nThat is all.") in
  check string "the fence leaves the text" "Sales went up.\n\nThat is all." split.text;
  check (list string) "the chart Slack draws"
    [ {|{"type":"data_visualization","title":"Sales","chart":{"type":"bar","series":[{"name":"A","data":[{"label":"Q1","value":1.0},{"label":"Q2","value":2.0}]},{"name":"B","data":[{"label":"Q1","value":3.0},{"label":"Q2","value":4.0}]}],"axis_config":{"categories":["Q1","Q2"],"x_label":"quarter"}}}|}
    ]
    (json_list split.visuals)

(* No type is a line, and a missing point label is #n, as the dashboard
   draws a stored chart. *)
let test_no_type_is_a_line_with_numbered_points () =
  let split = split_keep (fence {|{"title":"T","series":[{"label":"a","values":[1,2]}]}|}) in
  check string "missing labels in the description follow the chart" "T\n#1, #2\na = 1, 2"
    split.visual_fallback;
  check (list string) "a line over #1 and #2"
    [ {|{"type":"data_visualization","title":"T","chart":{"type":"line","series":[{"name":"a","data":[{"label":"#1","value":1.0},{"label":"#2","value":2.0}]}],"axis_config":{"categories":["#1","#2"]}}}|}
    ]
    (json_list split.visuals)

let test_a_pie_reads_both_dashboard_shapes () =
  let one_series =
    split_keep
      (fence {|{"type":"pie","title":"Share","labels":["x","y","z"],"series":[{"label":"s","values":[5,0,3]}]}|})
  in
  check string "only the positive slices" "Share\nx = 5\nz = 3" one_series.visual_fallback;
  check (list string) "one series: a slice per value above zero"
    [ {|{"type":"data_visualization","title":"Share","chart":{"type":"pie","segments":[{"label":"x","value":5.0},{"label":"z","value":3.0}]}}|}
    ]
    (json_list one_series.visuals);
  let per_series =
    split_keep
      (fence {|{"type":"pie","title":"Share","series":[{"label":"a","values":[1,2]},{"label":"b","values":[-1]}]}|})
  in
  check string "the same summed slices as the chart" "Share\na = 3" per_series.visual_fallback;
  check (list string) "several series: a slice per series, summed"
    [ {|{"type":"data_visualization","title":"Share","chart":{"type":"pie","segments":[{"label":"a","value":3.0}]}}|}
    ]
    (json_list per_series.visuals)

let test_a_chart_past_a_slack_limit_stays_code_with_a_note () =
  let long_title = String.make 51 't' in
  let text = fence (Printf.sprintf {|{"title":"%s","series":[{"label":"a","values":[1]}]}|} long_title) in
  let split = split_keep text in
  check int "no chart" 0 (List.length split.visuals);
  check string "the code and the reason"
    (text ^ "\n\n_Slack did not draw this chart: the title is 51 characters; Slack takes 50._")
    split.text;
  let short_values =
    split_keep
      (fence {|{"title":"T","labels":["a","b"],"series":[{"label":"s","values":[1]}]}|})
  in
  check bool "a series without a value per label stays code" true
    (short_values.visuals = [] && contains short_values.text "one value per label")

let test_a_third_chart_stays_code () =
  let split = split_keep (String.concat "\n\n" [ fence bar; fence bar; fence bar ]) in
  check int "two charts" 2 (List.length split.visuals);
  check bool "the third says why" true
    (contains split.text "a Slack message takes 2 charts")

(* JSON that is no chart is code on the dashboard too, so it gets no note. *)
let test_a_fence_that_is_no_chart_stays_code () =
  let text = fence {|{"title":"no series"}|} in
  let split = split_keep text in
  check string "unchanged" text split.text;
  check int "no chart" 0 (List.length split.visuals)

let test_an_open_fence_is_held_or_kept () =
  let text = "Intro\n\n```chart\n{\"title\":" in
  check string "held out of a stream" "Intro\n\n" (Chart.split ~open_fence:Hold text).text;
  check string "kept as code at the end" text (split_keep text).text

(* What the stream sends, each prefix cut where a word ends, is a prefix of
   what the turn sends at the end. Otherwise the stream would be deleted and
   sent again. *)
(* Slack refusing one block fails the whole message, so a chart that
   breaks a documented rule is never sent. *)
let test_a_chart_slack_would_refuse_stays_code () =
  let reason_of json =
    let split = split_keep (fence json) in
    check (list string) "no block" [] (json_list split.visuals);
    split.text
  in
  check bool "a blank series name" true
    (contains
       (reason_of {|{"type":"bar","title":"T","labels":["a"],"series":[{"label":" ","values":[1]}]}|})
       "_Slack did not draw this chart: a series name is empty._");
  check bool "a blank title" true
    (contains
       (reason_of {|{"title":"","series":[{"label":"a","values":[1]}]}|})
       "the title is empty");
  check bool "a blank point label" true
    (contains
       (reason_of {|{"title":"T","labels":[""],"series":[{"label":"a","values":[1]}]}|})
       "a point label is empty");
  (* Eleven emoji are eleven code points and 22 UTF-16 units. *)
  check bool "emoji count twice" true
    (contains
       (reason_of
          (Printf.sprintf {|{"title":"T","series":[{"label":"%s","values":[1]}]}|}
             (String.concat "" (List.init 11 (fun _ -> "\u{1F600}")))))
       "a series name is 22 characters; Slack takes 20");
  check bool "a pie total past the largest number" true
    (contains
       (reason_of
          {|{"type":"pie","title":"T","series":[{"label":"a","values":[1e308,1e308]},{"label":"b","values":[1]}]}|})
       "a slice adds up past the largest number")

let test_a_blank_axis_title_is_left_out () =
  let split =
    split_keep (fence {|{"title":"T","x_label":" ","series":[{"label":"a","values":[1]}]}|})
  in
  check (list string) "no x_label"
    [ {|{"type":"data_visualization","title":"T","chart":{"type":"line","series":[{"name":"a","data":[{"label":"#1","value":1.0}]}],"axis_config":{"categories":["#1"]}}}|}
    ]
    (json_list split.visuals)

let test_tables_follow_slack_limits_and_keep_notification_data () =
  let table = "| 이름 | 코드 |\n| --- | --- |\n| 한글 | 001 |" in
  let answer = "📊\n\n" ^ fence bar ^ "\n\n" ^ table ^ "\n\n" ^ fence bar in
  let split = split_keep answer in
  let field name value = Yojson.Safe.Util.member name value in
  check (list string) "chart count is independent of tables"
    [ "data_visualization"; "data_table"; "data_visualization" ]
    (List.map (fun v -> field "type" v |> Yojson.Safe.Util.to_string) split.visuals);
  let data = List.nth split.visuals 1 in
  check int "show the body without counting the header" 1
    (field "page_size" data |> Yojson.Safe.Util.to_int);
  check string "caption names the columns" "이름 · 코드"
    (field "caption" data |> Yojson.Safe.Util.to_string);
  check string "no inferred number"
    {|{"type":"raw_text","text":"001"}|}
    (field "rows" data |> Yojson.Safe.Util.index 1 |> Yojson.Safe.Util.index 1 |> Yojson.Safe.to_string);
  check string "the prose exactly once" "📊\n\n" split.text;
  check string "visuals posted alone keep the table and both chart descriptions"
    (String.concat "\n\n" [ bar_description; table; bar_description ]) split.visual_fallback;
  check string "all values exposed to notification readers" table (Chart.fallback_text table);
  check string "a full message keeps the table" table
    (Chart.split ~block_budget:0 ~open_fence:Keep table).text;
  let body value = "| A |\n| - |\n| " ^ value ^ " |" in
  let a = body (String.make 9999 'x') in
  let b = body (String.make 10000 'y') in
  check int "all tables use one budget" 2
    (List.length (split_keep (a ^ "\n\n" ^ a)).visuals);
  let past_budget = split_keep (a ^ "\n\n" ^ b) in
  check string "the first of two tables past the budget stays above the drawn one" (a ^ "\n\n")
    past_budget.text;
  check string "and the last one is drawn" b past_budget.visual_fallback;
  let blank = "| A | B |\n| - | - |\n| A | |" in
  check string "Slack rejects empty raw_text" blank (split_keep blank).text;
  check string "hold the table until it is complete" "before\n\n"
    (Chart.split ~open_fence:Hold ("before\n\n" ^ table)).text
;;

let kinds (split : Chart.split) =
  List.map (fun v -> Yojson.Safe.Util.(member "type" v |> to_string)) split.visuals

let test_a_table_keeps_its_place_while_text_follows () =
  let month n = Printf.sprintf "| 항목 | 값 |\n| --- | --- |\n| 합계 | %d |" n in
  let same label answer =
    let split = split_keep answer in
    check string label answer split.text;
    check (list string) label [] (kinds split)
  in
  let two = "## 1월\n\n" ^ month 1 ^ "\n\n## 2월\n\n" in
  same "each table under its own heading" (two ^ month 2 ^ "\n\n결론");
  let last = split_keep (two ^ month 2) in
  check string "the first table stays under its heading" two last.text;
  check string "only the last one can sort" (month 2) last.visual_fallback;
  check (list string) "as a data table" [ "data_table" ] (kinds last);
  let refused = fence {|{"title":"","series":[{"label":"a","values":[1]}]}|} in
  check string "a chart Slack does not draw is text after a table"
    (month 1 ^ "\n\n" ^ refused ^ "\n\n_Slack did not draw this chart: the title is empty._")
    (split_keep (month 1 ^ "\n\n" ^ refused)).text;
  let long =
    "| 코드 |\n| --- |\n" ^ String.concat "\n" (List.init 130 (fun _ -> "| " ^ String.make 100 'x' ^ " |"))
  in
  same "an oversized middle table stays in place for pagination" ("설명\n\n" ^ long ^ "\n\n다음");
  let full = List.hd (split_keep long).visuals in
  check int "a long table shows a full page" 100 Yojson.Safe.Util.(member "page_size" full |> to_int);
  let first = "📈\n\n" ^ month 1 ^ "\n\n" and second = "\n\n" ^ month 2 in
  let room = Slack_limits.markdown_text_chars - Slack_limits.utf_16_units (first ^ second) in
  let source n = first ^ String.make n 'a' ^ second ^ "\n\n끝" in
  same "both tables are in place up to the Markdown limit" (source room);
  same "both tables keep their positions when the prose grows" (source (room + 1));
  same "a header that calls a group shows the name" "| <!subteam^S1> |\n| --- |\n| first |";
  same "a channel reference keeps its name" "| 채널 |\n| --- |\n| <#C123> |";
  same "a cell that calls a person shows the name" "| 담당 |\n| --- |\n| <@U123> |"

(* The notification text never carries a chart's JSON. *)
let test_the_fallback_text_has_no_chart_json () =
  check string "a chart alone has all labels and values" bar_description
    (Chart.fallback_text (fence bar));
  let area =
    fence {|{"type":"area","title":"변화","yLabel":"원","labels":["봄","여름","가을"],"series":[{"label":"차이","values":[-1.25,0,1.0000000000000002]}]}|}
  in
  let pair = fence bar ^ "\n\n" ^ area in
  check string "units, signs and precision survive a second chart"
    (bar_description ^ "\n\n변화 (원)\n봄, 여름, 가을\n차이 = -1.25, 0, 1.0000000000000002")
    (Chart.fallback_text pair);
  check string "the preview counts the complete fallback"
    (Chart.fallback_text pair) (Chart.split ~open_fence:Hold (pair ^ "\n")).visual_fallback;
  check string "the chart remains between the paragraphs that refer to it"
    ("Up.\n\n" ^ bar_description ^ "\n\nDone.")
    (Chart.fallback_text ("Up.\n\n" ^ fence bar ^ "\n\nDone."))

let test_chart_descriptions_fit_after_slack_escaping () =
  let name i = `String (String.make 18 '&' ^ Printf.sprintf "%02d" i) in
  let values = `List (List.init 20 (fun _ -> `Float (-. Float.max_float))) in
  let series i = `Assoc [ "label", name i; "values", values ] in
  let text = `String (String.make 50 '&') in
  let chart =
    `Assoc [ "title", text; "xLabel", text; "yLabel", text
           ; "labels", `List (List.init 20 name); "series", `List (List.init 12 series) ]
    |> Yojson.Safe.to_string |> fence
  in
  let split = split_keep (chart ^ "\n\n" ^ chart) in
  check int "both maximum-size charts drawn" 2 (List.length split.visuals);
  check bool "last series retained" true (contains split.visual_fallback "11 = -1.7976931348623157e+308");
  check bool "escaped descriptions fit one chat.postMessage" true
    (String.length (Slack_wire_text.escape split.visual_fallback) <= 40_000);
  let mention =
    fence {|{"title":"T","labels":["<@U123>"],"series":[{"label":"<!subteam^S1>","values":[1]}]}|}
    |> Chart.fallback_text
  in
  check string "labels stay literal until the message writer escapes them"
    "T\n<@U123>\n<!subteam^S1> = 1" mention

(* A stream holds "```" at its very end: the next characters may be " x",
   which does not close the fence. *)
let test_a_closing_line_without_a_line_break_is_held () =
  let text = "Up.\n\n" ^ fence bar in
  check string "held while the line may go on" "Up.\n\n"
    (Chart.split ~open_fence:Hold text).text;
  check int "drawn once a line break follows" 1
    (List.length (Chart.split ~open_fence:Hold (text ^ "\n")).visuals);
  check int "drawn at the end of the turn" 1 (List.length (split_keep text).visuals)

let test_every_streamed_prefix_is_a_prefix_of_the_answer () =
  let table = "| 이름 | 코드 |\n| --- | --- |\n| 한글 | 001 |\n| 다음 | 002 |" in
  let after = "설명\n\n" ^ table ^ "\n\n다음 문단" in
  let preview source = Chart.split ~open_fence:Hold source in
  check string "a partial header is not prose" "설명\n\n"
    (preview "설명\n\n| 이름").text;
  check string "an unfinished row can change the width" "설명\n\n"
    (preview ("설명\n\n" ^ table ^ "\n| 하나 | 둘 | 셋")).text;
  check string "a complete table waits for what follows it" "설명\n\n"
    (preview ("설명\n\n" ^ table ^ "\n\n")).text;
  check string "a following paragraph brings the table along" after (preview after).text;
  check string "a pipe in code stays code" "```text\n| 이름"
    (preview "```text\n| 이름").text;
  check string "a row cannot interrupt a paragraph" "설명\n| 이름"
    (preview "설명\n| 이름").text;
  let word_end_prefixes text =
    List.init (String.length text) (fun n -> String.sub text 0 n)
    |> List.filter_map (fun prefix ->
      match String.rindex_opt prefix ' ', String.rindex_opt prefix '\n' with
      | None, None -> None
      | space, newline ->
        let cut = Int.max (Option.value space ~default:(-1)) (Option.value newline ~default:(-1)) in
        Some (String.trim (String.sub prefix 0 cut)))
    |> List.sort_uniq String.compare
  in
  let long_row = "\n| " ^ String.make 4_000 'x' ^ " | y |" in
  List.iter
    (fun answer ->
       let final = (split_keep answer).text in
       List.iter
         (fun prefix ->
            let streamed = (Chart.split ~open_fence:Hold prefix).text in
            if not (String.starts_with ~prefix:streamed final)
            then failf "%S is not a prefix of %S" streamed final)
         (word_end_prefixes answer))
    [ after ^ " 계속."
    ; table ^ "\n\n" ^ fence bar ^ "\n\n" ^ table ^ "\n\n다음 문단 계속."
    ; "설명\n\n  " ^ table ^ "\n\n다음 문단 계속."
    ; "첫째\n\n" ^ table ^ "\n\n둘째\n\n" ^ table ^ "\n\n" ^ table
    ; "설명\n\n" ^ table ^ long_row ^ long_row ^ long_row ^ "\n\n다음 문단\n\n" ^ table ^ "\n\n끝 말."
    ; "설명\n\n| 담당 |\n| --- |\n| <@U123> |\n\n" ^ table ^ "\n\n다음 문단 계속."
    ; table ^ "\n\n" ^ fence {|{"title":"","series":[{"label":"a","values":[1]}]}|} ^ "\n\n다음 문단 계속."
    ; "설명\n\n" ^ table ^ "\n| 세 번째 | 셋 | 여분 |\n\n다음 문단 계속."
    ; "Here is the chart:\n\n" ^ fence bar ^ "\n\nAnd the text after it."
    ; String.concat "\n\n" [ fence bar; fence bar; fence bar; "end" ]
    ; "a\n\n" ^ fence (Printf.sprintf {|{"title":"%s","series":[{"label":"a","values":[1]}]}|} (String.make 60 't')) ^ "\n\nb c"
      (* "``` x" does not close the fence, so a chart Slack cannot draw is
         only code at the end, and its note must not stream before then. *)
    ; Printf.sprintf "a\n\n```chart\n{\"title\":\"%s\",\"series\":[{\"label\":\"a\",\"values\":[1]}]}\n``` x\nmore\n```\n\nb"
        (String.make 60 't')
    ]

(* Slack takes 3,000 characters of a picture's address and 2,000 of its
   description. One more, and the message is refused with its text. *)
let test_a_picture_slack_would_refuse_stays_a_link () =
  let open Yojson.Safe.Util in
  let start = "https://example.com/" in
  let address length = start ^ String.make (length - String.length start) 'x' in
  let blocks ?(alt = "chart") address =
    Masc.Keeper_chat_slack_blocks.content_blocks_of_text ~mentionable:[]
      (Printf.sprintf "![%s](%s)" alt address)
  in
  let types = List.map (fun block -> block |> member "type" |> to_string) in
  let longest = address Slack_limits.image_url_chars in
  check (list string) "the longest address is drawn" [ "markdown"; "image" ] (types (blocks longest));
  let too_long = address (Slack_limits.image_url_chars + 1) in
  let kept = blocks too_long in
  check (list string) "a longer one is a link in the text" [ "markdown" ] (types kept);
  check bool "with the whole address" true
    (contains (List.hd kept |> member "text" |> to_string) too_long);
  let alt = String.make (Slack_limits.alt_text_chars + 1) 'a' in
  check int "a longer description is cut" Slack_limits.alt_text_chars
    (List.nth (blocks ~alt longest) 1 |> member "alt_text" |> to_string |> String.length)

let () =
  run "Keeper_chat_slack_chart"
    [ ( "data_visualization"
      , [ test_case "Slack observations survive the chart reader" `Quick test_slack_chart_keeps_observations
        ; test_case "a bar chart becomes a Slack chart" `Quick test_a_bar_chart_becomes_a_slack_chart
        ; test_case "no type is a line with numbered points" `Quick
            test_no_type_is_a_line_with_numbered_points
        ; test_case "a pie reads both dashboard shapes" `Quick test_a_pie_reads_both_dashboard_shapes
        ; test_case "a chart past a Slack limit stays code with a note" `Quick
            test_a_chart_past_a_slack_limit_stays_code_with_a_note
        ; test_case "table budgets, source order and notification data" `Quick
            test_tables_follow_slack_limits_and_keep_notification_data
        ; test_case "a table keeps its place while text follows" `Quick
            test_a_table_keeps_its_place_while_text_follows
        ; test_case "a third chart stays code" `Quick test_a_third_chart_stays_code
        ; test_case "a fence that is no chart stays code" `Quick
            test_a_fence_that_is_no_chart_stays_code
        ; test_case "a chart Slack would refuse stays code" `Quick
            test_a_chart_slack_would_refuse_stays_code
        ; test_case "a blank axis title is left out" `Quick test_a_blank_axis_title_is_left_out
        ; test_case "a picture Slack would refuse stays a link" `Quick
            test_a_picture_slack_would_refuse_stays_a_link
        ; test_case "the fallback text has no chart JSON" `Quick
            test_the_fallback_text_has_no_chart_json
        ; test_case "chart descriptions fit after Slack escaping" `Quick
            test_chart_descriptions_fit_after_slack_escaping
        ] )
    ; ( "stream"
      , [ test_case "an open fence is held or kept" `Quick test_an_open_fence_is_held_or_kept
        ; test_case "a closing line without a line break is held" `Quick
            test_a_closing_line_without_a_line_break_is_held
        ; test_case "every streamed prefix is a prefix of the answer" `Quick
            test_every_streamed_prefix_is_a_prefix_of_the_answer
        ] )
    ]
