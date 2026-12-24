(** A channel fork's decision, the room that it reads and what a failed
    send proves. No model or network. *)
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

(* A binding takes only a Discord ID. *)
let discord_guild = "100000000000000001"
let discord_channel = "100000000000000009"

let discord_room () =
  D.address ~workspace:discord_guild ~channel:discord_channel ~message:"100000000000000090"
    ~speaker:"100000000000000002" ~receiver:"100000000000000003"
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
  Chat.append_assistant_message_result ~base_dir:base_path ~keeper_name:keeper ~content:"At eight."
    ~surface:(slack ()) () |> Result.get_ok |> ignore;
  said (slack ~thread:(Some "2.0") ()) "another thread";
  said (slack ~thread:None ()) "the channel itself";
  said (slack ~channel:"C2" ()) "another channel";
  said (slack ~team:(Some "T2") ()) "another workspace";
  said (slack ~team:None ()) "no workspace";
  said (Surface_ref.Discord {guild_id=Some discord_guild; channel_id=discord_channel; channel_name=None;
                             parent_channel_id=None; thread_id=None}) "on Discord";
  let trace_id = Keeper_id.Trace_id.of_string "trace-host" |> Result.get_ok in
  let earlier address =
    match Keeper_fork_conversation.earlier ~base_path ~keeper ~trace_id address with
    | Ok rows -> rows
    | Error why -> Alcotest.fail why in
  check "one Slack thread, oldest first, with who spoke"
    (earlier (slack_room ()) =
     [ `Assoc ["from",`String "person";"name",`String "Ann";"text",`String "When is the show?"]
     ; `Assoc ["from",`String "you";"text",`String "At eight."] ]);
  check "one Discord channel"
    (earlier (discord_room ()) = [`Assoc ["from",`String "person";"text",`String "on Discord"]]);
  check "a new thread starts empty" (earlier (slack_room ~root:"3.0" ()) = []);
  let ok = function
    | Ok value -> value
    | Error why -> Alcotest.fail why in
  let record = Keeper_session_record.place ~base_path ~keeper_name:keeper in
  let chat_end =
    match ok (Chat.open_transcript ~base_dir:base_path ~keeper_name:keeper) with
    | Some transcript -> transcript.rows_end
    | None -> Alcotest.fail "the chat was not written" in
  Masc_test_deps.start_session_record record;
  let next_turn =
    Ids.Turn_ref.make ~trace_id:(Keeper_id.Trace_id.to_string trace_id) ~absolute_turn:2 in
  Masc_test_deps.clear_session_record record ~next_turn ~chat_end;
  check "nothing said before a clear" (earlier (slack_room ()) = []);
  said ~speaker:ann (slack ()) "And tomorrow?";
  check "what was said since"
    (earlier (slack_room ())
     = [`Assoc ["from",`String "person";"name",`String "Ann";"text",`String "And tomorrow?"]]);
  Out_channel.with_open_gen [ Open_wronly; Open_append ] 0o600 (Keeper_session_record.path record)
    (fun output -> output_string output "{}\n");
  check "nothing while the record does not read" (earlier (slack_room ()) = [])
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

let slack_retry () =
  let module F = Masc_test_rbac_fixture in
  let module Rest = Slack_rest_client in
  F.with_fixture_eio ~operator_keepers:[ keeper ] @@ fun fixture ->
  let team = "T1" and user = "U1" in
  let link = F.register_slack_owner ~app_id:"A1" fixture ~keeper ~owner:fixture.admin_user_id ~team ~user in
  let route = Keeper_continuation_channel.slack ~team_id:(Some team) ~sender_team_id:(Some team)
      ~user_id:user ~channel_id:"C1" ~thread_ts:(Some "1.0") |> Result.get_ok in
  let registration = Authz_record.Hash.to_hex (F.slack_owner_link fixture ~keeper) in
  let route = Keeper_continuation_channel.with_slack_registration route registration |> Result.get_ok in
  let previous = Env_config_slack.connector_state () in
  Fun.protect ~finally:(fun () ->
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Env_config_slack.configure_connector previous) @@ fun () ->
  Env_config_slack.configure_connector Enabled;
  let install token =
    let bot : Slack_app.bot_identity =
      { bot_user_id = "B1"; team_id = team; bot_app_id = "A1"; bot_name = None; team_name = None } in
    Slack_apps.set_keeper_apps ~folder_problems:[] [ keeper, Starting { bot_token = token } ];
    Slack_apps.claim_keeper_hello ~keeper_name:keeper ~bot ~app_id:(Some bot.bot_app_id)
    |> Result.get_ok
  in
  let retry ~during_wait =
    let token = "first-token" in
    install token;
    let attempts = ref 0 in
    let post ~timeout_sec:_ =
      incr attempts;
      if !attempts = 1 then Ok { Masc_http_client.status = 429; headers = [ "Retry-After", "1" ]; body = "" }
      else Ok { Masc_http_client.status = 200; headers = []; body = "{}" }
    in
    let pause : Rest.pause = { now = (fun () -> 0.); sleep = (fun _ -> during_wait ()) } in
    let result = Rest.resend_after_rate_limit ~authorize:(Channel.authorize_slack ~keeper ~token route)
        ~wait:Wait_once ~pause:(Some pause) ~timeout_sec:10. post in
    !attempts, result
  in
  let withdrawn label during_wait =
    let attempts, result = retry ~during_wait in
    Alcotest.(check int) label 1 attempts;
    check label (result = Error Rest.Delivery_withdrawn);
    check label (match Channel.slack_failure Rest.Delivery_withdrawn with
      | Runner.Not_applied _ -> true
      | Confirmed _ | Unconfirmed _ -> false)
  in
  let attempts, result = retry ~during_wait:Fun.id in
  Alcotest.(check int) "an unchanged owner can retry" 2 attempts;
  check "the second attempt succeeds" (Result.is_ok result);
  withdrawn "the replacement app cannot authorize the old token" (fun () -> install "next-token");
  withdrawn "the sender unlinked while waiting" (fun () ->
    Authz_slack_link.unlink fixture.zone ~person:fixture.admin_user_id link |> Result.get_ok)
;;

let discord_workspace base_path =
  let module State = Channel_gate_discord_state in
  let module Rest = Discord_rest_client in
  let room = discord_room () in
  let channel_id = room.channel and actor_name = "test" in
  let install () =
    State.bind ~channel_id ~keeper_name:keeper ~actor_name |> Result.get_ok |> ignore
  in
  let attempt journal =
    let check ~binding = Result.bind (binding ()) journal in
    let check = Channel.authorize_discord ~base_path ~keeper ~parent:None room ~check in
    Channel.send_discord ~check (fun ~authorize ->
      Rest.with_rate_limit_wait ~authorize (fun () -> Ok "posted")
      |> Result.map_error (fun error -> State.Rest_error error))
  in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  install ();
  check "the reservation and channel still agree" (attempt (fun () -> Ok ()) = Ok "posted");
  check "a stopped reservation retains its reason"
    (attempt (fun () -> Error (Rest.Withdrawn, "stopped")) = Error (Runner.Not_applied "stopped"));
  check "a journal read failure is distinct from a changed route"
    (attempt (fun () -> Error (Rest.Unverifiable, "journal unreadable"))
       = Error (Runner.Not_applied "journal unreadable"));
  let withdrawn = Error (Runner.Not_applied "the Discord channel no longer belongs to this Keeper") in
  let other = Filename.concat base_path "other" in
  Fs_compat.mkdir_p other;
  Masc_test_deps.with_workspace other (fun () ->
    install ();
    check "another workspace with the same Keeper and channel cannot send for this fork"
      (attempt (fun () -> Ok ()) = withdrawn));
  let withdraw () =
    State.unbind ~channel_id ~actor_name |> Result.get_ok |> ignore;
    Ok ()
  in
  check "the channel was withdrawn during the journal read"
    (attempt withdraw = withdrawn)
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
    Discord_rest_client.[ Delivery_withdrawn; Delivery_unverified; Discord_api {request_id="r"; http_status=403; code=50013}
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
               ; Alcotest.test_case "Slack retry checks the same app and owner" `Quick slack_retry
               ; Alcotest.test_case "Discord checks the fork workspace and route" `Quick
                   (with_base discord_workspace)
               ; Alcotest.test_case "what a failed send proves" `Quick failures ] ]
;;
