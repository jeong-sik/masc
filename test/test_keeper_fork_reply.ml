(** A channel fork's decision, the room that it reads and what a failed
    send proves. No model, connector or network. *)
open Masc
module D = Keeper_fork_dialogue
module Reply = Keeper_fork_reply
module Channel = Server_keeper_fork_channel.For_testing
module Runner = Keeper_fork_runner
module Chat = Keeper_chat_store

let check label = Alcotest.(check bool) label true
let keeper = "host"

let with_base f () =
  let base = Filename.temp_dir "keeper-fork-reply-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  f base
;;

let slack_room ?(channel = "C1") ?(root = "1.0") () =
  D.address ~workspace:"T1" ~channel ~message:"1.5" ~speaker:"U1" ~receiver:"B1"
    ~route:(Slack {root; sender_team=Some "T1"})
  |> Result.get_ok
;;

let discord_room () =
  D.address ~workspace:"G1" ~channel:"C9" ~message:"90" ~speaker:"U1" ~receiver:"B1"
    ~route:(Discord {parent=None; binding=Exact})
  |> Result.get_ok
;;

let answer text = Yojson.Safe.to_string (`Assoc ["decision",`String "reply";"text",`String text])
let words n = String.concat " " (List.init n (fun _ -> "word"))

let decision () =
  let read = Reply.of_text in
  check "an answer, in either key order"
    (read {|{"text":" Eight. ","decision":"reply"}|} = Ok (Reply "Eight."));
  check "a hand-over"
    (read {|{"decision":"hand_over","reason":"needs the calendar"}|}
     = Ok (Hand_over "needs the calendar"));
  List.iter (fun raw -> check "anything else is never an answer" (Result.is_error (read raw)))
    [ "Eight."; {|{"decision":"reply"}|}; {|{"decision":"reply","text":"  "}|}
    ; {|{"decision":"reply","text":"a","extra":1}|}; {|{"decision":"maybe","text":"a"}|}
    ; {|["reply","a"]|}; {|{"decision":"reply","text":"a","text":"b"}|}
    ; {|{"decision":"hand_over","reason":""}|} ]
;;

let room base_path =
  let slack ?(team = Some "T1") ?(channel = "C1") ?(thread = Some "1.0") () =
    Surface_ref.Slack {team_id=team; channel_id=channel; channel_name=None; thread_ts=thread} in
  let said ?speaker surface content =
    Chat.append_user_message ~base_dir:base_path ~keeper_name:keeper ~content ~surface ?speaker () in
  let ann : Chat.speaker = {speaker_id=Some "U2"; speaker_name=Some "Ann"; speaker_authority=External} in
  said ~speaker:ann (slack ()) "When is the show?";
  Chat.append_assistant_message ~base_dir:base_path ~keeper_name:keeper ~content:"At eight."
    ~surface:(slack ()) ();
  said (slack ~thread:(Some "2.0") ()) "another thread";
  said (slack ~thread:None ()) "the channel itself";
  said (slack ~channel:"C2" ()) "another channel";
  said (slack ~team:(Some "T2") ()) "another workspace";
  said (slack ~team:None ()) "no workspace";
  said (Surface_ref.Discord {guild_id=Some "G1"; channel_id="C9"; channel_name=None;
                             parent_channel_id=None; thread_id=None}) "on Discord";
  let earlier address =
    match Keeper_fork_conversation.earlier ~base_path ~keeper address with
    | Ok rows -> rows
    | Error why -> Alcotest.fail why in
  check "one Slack thread, oldest first, with who spoke"
    (earlier (slack_room ()) =
     [ `Assoc ["from",`String "person";"name",`String "Ann";"text",`String "When is the show?"]
     ; `Assoc ["from",`String "you";"text",`String "At eight."] ]);
  check "one Discord channel"
    (earlier (discord_room ()) = [`Assoc ["from",`String "person";"text",`String "on Discord"]]);
  check "a new thread starts empty" (earlier (slack_room ~root:"3.0" ()) = [])
;;

let compose base_path =
  let compose address raw = Channel.compose ~base_path ~keeper address raw in
  let slack = slack_room () and discord = discord_room () in
  check "Discord gets the answer as it is"
    (compose discord (answer " At eight. ") = Ok ("At eight.","At eight."));
  check "a hand-over sends nothing"
    (Result.is_error (compose slack {|{"decision":"hand_over","reason":"needs a tool"}|}));
  check "unparsed model text never reaches a channel" (Result.is_error (compose slack "At eight."));
  let over_discord = words 401 and over_slack = words 2401 in
  check "one Discord message or none" (Result.is_error (compose discord (answer over_discord)));
  check "Slack has its own limit" (Result.is_ok (compose slack (answer over_discord)));
  check "one Slack message or none" (Result.is_error (compose slack (answer over_slack)))
;;

let failures () =
  let nothing_posted = function
    | Runner.Not_applied _ -> true
    | Confirmed _ | Unconfirmed _ -> false in
  let slack error = nothing_posted (Channel.slack_failure error) in
  check "Slack answered 429 before it ran"
    (slack (Slack_rest_client.Http_status {code=429; body=""}));
  check "Slack refused the post"
    (slack (Slack_rest_client.Slack_api {error="channel_not_found"; messages=[]; outcome=Applied_nothing}));
  (* 12-21: the connect to Slack timed out, so no byte of the post left. *)
  let origin = { Masc_http_client.Pool.scheme = "https"; host = "slack.com"; port = 443 } in
  check "the connect timed out"
    (slack (Slack_rest_client.Network
              (Masc_http_client.Request_failed
                 (Masc_http_client.Pool.Connect_failed
                    { origin; failure = Establishment_timeout; retry = Retry_unblocked }))));
  List.iter (fun error -> check "Slack may have posted" (not (slack error)))
    Slack_rest_client.[ Network (Masc_http_client.Request_failed
                                   (Masc_http_client.Pool.Timed_out {after_seconds = 30.}))
                      ; Http_status {code=502; body=""}; Other "no ts"
                      ; Slack_api {error="fatal_error"; messages=[]; outcome=May_have_applied} ];
  let discord error = nothing_posted (Channel.discord_failure error) in
  check "no Discord token" (discord Channel_gate_discord_state.Missing_token);
  List.iter (fun error -> check "Discord refused the post" (discord (Rest_error error)))
    Discord_rest_client.[ Discord_api {request_id="r"; http_status=403; code=50013}
                        ; Rate_limited {request_id="r"; retry_after_sec=1.} ];
  List.iter (fun error -> check "Discord may have posted" (not (discord (Rest_error error))))
    Discord_rest_client.[ Network "reset"; Http_status {request_id="r"; code=500; body_bytes=0}
                        ; Http_status {request_id="r"; code=408; body_bytes=0} ]
;;

let () =
  Alcotest.run "keeper fork channel reply"
    [ "reply", [ Alcotest.test_case "the model's decision" `Quick decision
               ; Alcotest.test_case "the room that the fork reads" `Quick (with_base room)
               ; Alcotest.test_case "one message, secrets removed" `Quick (with_base compose)
               ; Alcotest.test_case "what a failed send proves" `Quick failures ] ]
;;
