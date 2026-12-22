(* Slack_wire_text: Slack's message-text escapes and entities, as the
   formatting reference writes them
   (https://docs.slack.dev/messaging/formatting-message-text). *)

open Alcotest
module W = Slack_wire_text

let no_names ~user_id:_ ~label = label
let no_channels ~channel_id:_ = None
let no_groups ~usergroup_id:_ = None
let render = W.render ~user:no_names ~channel:no_channels ~usergroup:no_groups

let test_entities_decode () =
  check string "the three entities" "a < b && c > d" (render "a &lt; b &amp;&amp; c &gt; d");
  check string "another ampersand stays" "AT&T &nbsp; &" (render "AT&T &nbsp; &");
  check string "an encoded entity decodes once" "&lt;" (render "&amp;lt;")

let test_links () =
  check string "bare link" "see https://docs.slack.dev/" (render "see <https://docs.slack.dev/>");
  check string "labelled link" "[docs](https://docs.slack.dev/)"
    (render "<https://docs.slack.dev/|docs>");
  check string "label equal to the url" "https://docs.slack.dev/"
    (render "<https://docs.slack.dev/|https://docs.slack.dev/>");
  check string "mailto" "[Email](mailto:a@example.com)" (render "<mailto:a@example.com|Email>");
  check string "entities inside the url and label decode"
    "[Q&A](https://example.com/?a=1&b=2)"
    (render "<https://example.com/?a=1&amp;b=2|Q&amp;A>")

let test_channels_groups_and_broadcasts () =
  check string "labelled channel" "join #general" (render "join <#C0838UC2D|general>");
  check string "channel without a label keeps its id" "join <#C0838UC2D>"
    (render "join <#C0838UC2D>");
  check string "blank channel label keeps its id" "<#C0838UC2D|>" (render "<#C0838UC2D|>");
  check string "user group with a label" "hey @devs" (render "hey <!subteam^SAZ94GDB8|@devs>");
  check string "user group without a label" "<!subteam^SAZ94GDB8>"
    (render "<!subteam^SAZ94GDB8>");
  check string "user group named by its handle" "hey @devs, <!subteam^S0OTHER>"
    (W.render ~user:no_names ~channel:no_channels
       ~usergroup:(fun ~usergroup_id ->
         if String.equal usergroup_id "SAZ94GDB8" then Some "devs" else None)
       "hey <!subteam^SAZ94GDB8>, <!subteam^S0OTHER>");
  check string "broadcasts" "@here @channel @everyone"
    (render "<!here> <!channel> <!everyone>");
  check string "a labelled broadcast reads by its range" "@here" (render "<!here|here>")

let test_dates_and_unknown_specials () =
  check string "date reads as its fallback" "Posted Feb 18, 2014 PST"
    (render "Posted <!date^1392734382^{date_short}^https://example.com/|Feb 18, 2014 PST>");
  check string "date without a fallback keeps its wire form" "<!date^1392734382^{date}>"
    (render "<!date^1392734382^{date}>");
  check string "unknown special keeps its wire form" "<!somethingnew>"
    (render "<!somethingnew>")

let test_user_mentions () =
  let named ~user_id ~label:_ = if String.equal user_id "U1ALICE" then Some "alice" else None in
  check string "named mention" "@alice hi" (W.render ~user:named ~channel:no_channels ~usergroup:no_groups "<@U1ALICE> hi");
  check string "unnamed mention keeps its wire form" "<@U2BOB> hi"
    (W.render ~user:named ~channel:no_channels ~usergroup:no_groups "<@U2BOB> hi");
  check (list string) "ids in first-mention order, once each" [ "U1ALICE"; "W2BOB" ]
    (W.user_ids "<@U1ALICE> <@W2BOB|bob> <@U1ALICE>");
  check (list string) "a typed escape is text, not a mention" []
    (W.user_ids "&lt;@U1ALICE&gt;");
  check string "a typed escape renders as the text the sender typed" "<@U1ALICE>"
    (W.render ~user:named ~channel:no_channels ~usergroup:no_groups "&lt;@U1ALICE&gt;");
  check string "blank label is not a mention" "<@U1ALICE|> hi" (render "<@U1ALICE|> hi");
  check string "short id is not a mention" "<@U> hi" (render "<@U> hi")

let test_escape_round_trips () =
  List.iter
    (fun s -> check string ("render (escape " ^ s ^ ")") s (render (W.escape s)))
    [ ""; "a <@U1ALICE> &lt; b"; "<!channel> & <https://x|y>"; "#general @here" ];
  check (list string) "escaped text mentions nobody" [] (W.user_ids (W.escape "<@U1ALICE>"))

let test_text_without_mentions_calls_nobody () =
  check string "people, groups and broadcasts open as text"
    "&lt;@U1ALICE|al> &lt;!subteam^S1> &lt;!here> &lt;!channel>"
    (W.without_mentions "<@U1ALICE|al> <!subteam^S1> <!here> <!channel>");
  let untouched = "a < b <https://x.example|x> <#C1|general> &lt;@U1 ends with <" in
  check string "the rest is as written" untouched (W.without_mentions untouched);
  check string "a doubled bracket opens nothing" "<&lt;@U1ALICE>"
    (W.without_mentions "<<@U1ALICE>")

let test_malformed_brackets_are_text () =
  check string "unterminated escape" "tail <@U123" (render "tail <@U123");
  check string "spaced brackets" "plain @text < unrelated >" (render "plain @text < unrelated >");
  check string "a stray < before an escape" "< @here" (render "< <!here>");
  check string "empty brackets" "<>" (render "<>");
  let long = String.make 100_000 '<' ^ ">" in
  check int "a run of open brackets is all text" (String.length long)
    (String.length (render long))

let () =
  run "slack_wire_text"
    [ ( "render",
        [ test_case "entities" `Quick test_entities_decode
        ; test_case "links" `Quick test_links
        ; test_case "channels, groups, broadcasts" `Quick test_channels_groups_and_broadcasts
        ; test_case "dates and unknown specials" `Quick test_dates_and_unknown_specials
        ; test_case "user mentions" `Quick test_user_mentions
        ; test_case "escape round trips" `Quick test_escape_round_trips
        ; test_case "text without mentions" `Quick test_text_without_mentions_calls_nobody
        ; test_case "malformed brackets" `Quick test_malformed_brackets_are_text
        ] )
    ]
