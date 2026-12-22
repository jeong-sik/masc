(** One message of a Slack guest inbox, from its claim to the row that
    closes it: the rows each way writes, what the guest is told and where,
    the exchange the conversation keeps, and the exit row on an exception
    and on a cancellation. *)

open Alcotest
open Masc
open Slack_guest_runner_rig

(* ---------------------------------------------------------------- *)
(* One message                                                      *)
(* ---------------------------------------------------------------- *)

let test_a_threaded_dm_answers_in_the_original_thread () =
  with_base_path (fun env base_path ->
    let key = Lazy.force dm_key in
    let root = get "root" (Line.Ts.of_string (message_ts 1)) in
    receive base_path (message ~dm_thread:(Line.Direct_reply root) key 2);
    let rig = rig () in
    answer_all env base_path (deps rig);
    let text = answer_of "guest 2" in
    check_posted "answer the original DM thread" rig
      [ Reply { keeper = engine_name; channel = dm_channel; thread = message_ts 1; text } ];
    check (list (pair string string)) "one DM history" [ "guest 2", text ] (exchanges base_path key))
;;

let test_two_grants_do_not_share_a_walk_history () =
  with_base_path (fun env base_path ->
    let key = Lazy.force dm_key in
    let grant_id = authz "grant" Authz_types.Slack_guest_grant_id.of_string "grant-2" in
    receive base_path (message key 1);
    receive base_path { (message key 2) with grant_id };
    let rig = rig () in
    let walk ~host ~key ~guest ~walk_id =
      let prior =
        Conversation.recent ~base_path key ~max_exchanges:10 ~max_bytes:4096 |> Result.get_ok
      in
      check int "the previous grant is absent from the walk input" 0 (List.length prior.exchanges);
      answering_walk rig ~host ~key ~guest ~walk_id
    in
    answer_all ~slots:1 env base_path (deps ~walk rig);
    check (list (pair string string)) "first grant retained"
      [ "guest 1", answer_of "guest 1" ] (exchanges base_path key);
    check (list (pair string string)) "second grant retained"
      [ "guest 2", answer_of "guest 2" ] (exchanges ~grant:"grant-2" base_path key))
;;

let test_an_answer_is_sent_and_kept () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    let rig = rig () in
    answer_all env base_path (deps rig);
    check_kinds "rows" base_path 1 [ "received"; "claimed"; "answering"; "answered" ];
    check_walked "walked once" rig [ "guest 1" ];
    check_posted "the answer, once, in the thread" rig [ reply (answer_of "guest 1") ];
    check
      (list (pair string string))
      "one exchange"
      [ "guest 1", answer_of "guest 1" ]
      (exchanges base_path key);
    match List.rev (rows base_path) with
    | Line.Answered { reply_ts; event_id = _ } :: _ ->
      check string "the posted ts" "1800000000" (String.sub (Line.Ts.to_string reply_ts) 0 10)
    | _ -> fail "the last row is not answered")
;;

let test_redacted_answer_is_sent_and_kept () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    let walk ~host:_ ~key:_ ~guest:_ ~walk_id:_ =
      run_of (Ok "A sample xoxb-fake-guest-token in the answer.")
    in
    let posts = ref [] in
    let post body =
      let open Yojson.Safe.Util in
      let sent = Yojson.Safe.from_string body |> member "markdown_text" |> to_string in
      posts := (List.rev (rows base_path), sent) :: !posts;
      Ok (Some (message_ts 2))
    in
    let send ~authorize:_ ~keeper_name:_ ~channel_id ~thread_ts ~text =
      match Keeper_chat_slack.Guest_reply.send ~channel:channel_id ~thread_ts ~post ~text with
      | Ok ts -> Ok ts
      | Error _ -> fail "could not render the guest reply"
    in
    answer_all env base_path { (deps ~walk (rig ())) with send };
    match !posts with
    | [ (Line.Answering { text; event_id = _ } :: _, sent) ] ->
      check string "redacted before posting" "A sample [REDACTED] in the answer." text;
      check string "Slack received the recorded answer" text sent;
      check (list (pair string string)) "the next walk sees the posted answer"
        [ "guest 1", sent ] (exchanges base_path key)
    | _ -> fail "expected one post with an answering row already on disk")
;;

(* The gate's notice reaches only the guest: at the channel for the message
   that starts its thread, in the thread for a reply. *)
let test_a_refusal_on_claim_is_told_only_to_the_guest () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    receive base_path (message key 2);
    let rig = rig () in
    let recheck (_ : Line.received) = Message.Refused { notice = Some refusal; detail = "test" } in
    answer_all env base_path (deps ~recheck rig);
    List.iter
      (fun n ->
         check_kinds "rows" base_path n [ "received"; "claimed"; "failed" ];
         check_failed "refused" base_path n (Line.Executor Line.Executor_failure.Refused_on_recheck))
      [ 1; 2 ];
    check_walked "no walk" rig [];
    check_posted
      "the gate's notice, to the guest only"
      rig
      [ ephemeral refusal; ephemeral ~thread:(message_ts 1) refusal ];
    check_no_exchange "no exchange" base_path key)
;;

let test_a_refusal_before_sending_sends_no_answer () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    let rig = rig () in
    let judged = ref 0 in
    let recheck (_ : Line.received) =
      incr judged;
      if !judged = 1
      then Message.Still_admitted
      else Message.Refused { notice = Some refusal; detail = "test" }
    in
    answer_all env base_path (deps ~recheck rig);
    check int "judged twice" 2 !judged;
    check_walked "walked once" rig [ "guest 1" ];
    check_kinds "rows" base_path 1 [ "received"; "claimed"; "failed" ];
    check_failed "refused" base_path 1 (Line.Executor Line.Executor_failure.Refused_on_recheck);
    check_posted "only the notice, no answer" rig [ ephemeral refusal ];
    check_no_exchange "no exchange" base_path key)
;;

let test_an_undecided_judgment_puts_the_message_back () =
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    receive base_path (message (thread_key (message_ts 2)) 2);
    let rig = rig () in
    (* Message 1 is undecided on claim, message 2 before sending. *)
    let recheck (received : Line.received) =
      if Line.Event_id.equal received.event_id (event 1)
      then Message.Undecided "zone"
      else if !(rig.walked) = []
      then Message.Still_admitted
      else Message.Undecided "zone"
    in
    answer_all ~slots:1 env base_path (deps ~recheck rig);
    check_kinds "undecided on claim" base_path 1 [ "received"; "claimed"; "released" ];
    check_kinds "undecided before sending" base_path 2 [ "received"; "claimed"; "released" ];
    check_released "on claim" base_path 1 Line.Before_answer_cause.Zone_uncertain;
    check_released "before sending" base_path 2 Line.Before_answer_cause.Zone_uncertain;
    check_posted "nothing sent" rig [])
;;

let test_a_busy_account_puts_the_message_back () =
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    let rig = rig () in
    let walk ~host:(_ : Message.host) ~key:(_ : Conversation.key) ~guest:(_ : Conversation.turn)
        ~walk_id:(_ : string) =
      run_of (Error (Walk.Account_busy { account_id = "account-a" }))
    in
    answer_all env base_path (deps ~walk rig);
    check_kinds "rows" base_path 1 [ "received"; "claimed"; "released" ];
    check_released "account busy" base_path 1 Line.Before_answer_cause.Account_busy;
    check_posted "nothing sent" rig [];
    (* The same run does not take it again until a newer message arrives. *)
    check bool "still released" true
      (match Table.find (Inbox.table (inbox base_path)) (event 1) with
       | Some { state = Table.Released _; _ } -> true
       | Some _ | None -> false))
;;

let test_a_size_refusal_asks_for_a_new_thread () =
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    receive base_path (message (Lazy.force dm_key) 2);
    let rig = rig () in
    let walk ~host:(_ : Message.host) ~key:(_ : Conversation.key) ~guest:(_ : Conversation.turn)
        ~walk_id:(_ : string) =
      run_of (Error (Walk.Size_refused (Agent_core.Error.Internal "too large")))
    in
    answer_all ~slots:1 env base_path (deps ~walk rig);
    check_failed "thread" base_path 1 (Line.Executor Line.Executor_failure.Size_refused);
    check_failed "direct message" base_path 2 (Line.Executor Line.Executor_failure.Size_refused);
    check_posted
      "a new thread in a channel, to the guest; no thread advice in a direct message"
      rig
      [ ephemeral Notice.Thread_too_long
      ; Reply
          { keeper = engine_name
          ; channel = dm_channel
          ; thread = message_ts 2
          ; text = Notice.text Notice.Direct_message_too_long
          }
      ])
;;

let test_a_refused_runtime_tells_the_guest_only_that () =
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    receive base_path (message (thread_key (message_ts 2)) 2);
    let rig = rig () in
    let walk ~host:(_ : Message.host) ~key:(_ : Conversation.key) ~guest:(_ : Conversation.turn)
        ~walk_id:(_ : string) =
      run_of
        (Error (Walk.Runtime_refused (Walk.Native_tools_cannot_be_disabled { runtime_id = "codex" })))
    in
    let resolve_host ~engine_name:(_ : string) =
      if !(rig.posted) = [] then Error (Message.No_guest_host "no runtime assigned") else Ok host
    in
    answer_all ~slots:1 env base_path (deps ~walk ~resolve_host rig);
    check_failed "no host" base_path 1 (Line.Executor Line.Executor_failure.Runtime_refused);
    check_failed "codex" base_path 2 (Line.Executor Line.Executor_failure.Runtime_refused);
    check_posted
      "the same notice, no reason"
      rig
      [ ephemeral Notice.Cannot_answer; ephemeral Notice.Cannot_answer ])
;;

let test_revoked_after_durable_answer () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    let rig = rig () in
    let active = ref true in
    let recheck (_ : Line.received) =
      if !active then Message.Still_admitted
      else Message.Refused { notice = Some refusal; detail = "revoked" }
    in
    let checked = ref None in
    let send ~authorize ~keeper_name:_ ~channel_id:_ ~thread_ts:_ ~text:_ =
      let other = authorize ~app_workspace:"T0002" in
      let first = authorize ~app_workspace:team_id in
      active := false;
      let retry = authorize ~app_workspace:team_id in
      checked := Some [ other; first; retry ];
      Error (Server_slack_in_process_gateway.Reply_not_sent Slack_rest_client.Delivery_withdrawn)
    in
    answer_all env base_path (deps ~send ~recheck rig);
    check (option (list bool)) "workspace and current grant" (Some [ false; true; false ]) !checked;
    check_kinds "no recorded delivery" base_path 1 [ "received"; "claimed"; "answering"; "failed" ];
    check_failed "withdrawn on recheck" base_path 1 (Line.Executor Line.Executor_failure.Refused_on_recheck);
    check_posted "only the refusal, once" rig [ ephemeral refusal ];
    check_no_exchange "no exchange" base_path key)
;;

let test_oversized_answer_sends_only_the_notice () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    let rig = rig () in
    let send ~authorize:_ ~keeper_name:_ ~channel_id:_ ~thread_ts:_ ~text:_ =
      Error Server_slack_in_process_gateway.Reply_too_long
    in
    answer_all env base_path (deps ~send rig);
    check_failed "no guest message was posted" base_path 1 (Line.Executor Line.Executor_failure.Send_not_applied);
    check_posted "only the private limit notice" rig [ ephemeral Notice.Answer_too_long ];
    check_no_exchange "no partial exchange" base_path key)
;;

(* The zone could not judge the guest at the moment of the write, or Slack
   refused it. No answer is in the conversation, and the guest hears so. *)
let test_an_answer_that_never_left_is_told () =
  List.iter (fun failure ->
    with_base_path (fun env base_path ->
      let key = thread_key (message_ts 1) in
      receive base_path (message key 1);
      let rig = rig () in
      let send ~authorize:_ ~keeper_name:_ ~channel_id:_ ~thread_ts:_ ~text:_ =
        Error (Server_slack_in_process_gateway.Reply_not_sent failure)
      in
      answer_all env base_path (deps ~send rig);
      check_failed "not posted" base_path 1 (Line.Executor Line.Executor_failure.Send_not_applied);
      check_posted "only the notice" rig [ ephemeral Notice.Cannot_answer ];
      check_no_exchange "no exchange" base_path key))
    Slack_rest_client.
      [ Delivery_withdrawn; refusal_of_code "restricted_action"; refusal_of_code "no_text" ]
;;

let test_an_unavailable_app_cannot_deliver_a_notice () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    let rig = rig () in
    let send ~authorize:_ ~keeper_name:_ ~channel_id:_ ~thread_ts:_ ~text:_ =
      Error (Server_slack_in_process_gateway.Reply_app_unreachable Slack_app.Slack_disabled)
    in
    answer_all env base_path (deps ~send rig);
    check_failed "no app" base_path 1 (Line.Executor Line.Executor_failure.Send_not_applied);
    check_posted "no private notice without an app" rig [];
    check_no_exchange "no exchange" base_path key)
;;

let test_a_failed_send_is_failed_and_not_kept () =
  let run failure = with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    let rig = rig () in
    let send ~authorize:_ ~keeper_name ~channel_id ~thread_ts ~text =
      record rig (Reply { keeper = keeper_name; channel = channel_id; thread = thread_ts; text });
      Error (Server_slack_in_process_gateway.Reply_not_sent failure)
    in
    answer_all env base_path (deps ~send rig);
    check_kinds "rows" base_path 1 [ "received"; "claimed"; "answering"; "failed" ];
    check_failed "send failed" base_path 1 (Line.Executor Line.Executor_failure.Send_failed);
    check_posted "one try, no notice after it" rig [ reply (answer_of "guest 1") ];
    check_no_exchange "no exchange" base_path key)
  in
  let module Rest = Slack_rest_client in
  List.iter run
    [ Result.get_error (Rest.require_message_ts None)
    ; Rest.refusal_of_code "internal_error"
    ; Rest.Http_status { code = 503; body = "service unavailable" }
    ]
;;

(* The posted ts is read before the exchange is kept: an answer the inbox
   cannot record as answered is not in the conversation either. *)
let test_an_unreadable_reply_ts_keeps_no_exchange () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    let rig = rig () in
    let send ~authorize:_ ~keeper_name ~channel_id ~thread_ts ~text =
      record rig (Reply { keeper = keeper_name; channel = channel_id; thread = thread_ts; text });
      Ok "not a ts"
    in
    answer_all env base_path (deps ~send rig);
    check_kinds "rows" base_path 1 [ "received"; "claimed"; "answering"; "failed" ];
    check_failed "closed after answering" base_path 1
      (Line.Executor Line.Executor_failure.Exit_after_answering);
    check_no_exchange "no exchange" base_path key)
;;

(* A message the Keeper's own app received is answered, and its guest told,
   through that app. *)
let test_a_keeper_app_s_message_goes_out_through_that_app () =
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    receive base_path (message (thread_key (message_ts 2)) 2);
    receive base_path (message (Lazy.force dm_key) 3);
    let rig = rig () in
    let walk ~host ~key ~(guest : Conversation.turn) ~walk_id =
      if String.equal guest.text "guest 1"
      then answering_walk rig ~host ~key ~guest ~walk_id
      else run_of (Error Walk.Blank_answer)
    in
    answer_all ~slots:1 env base_path (deps ~walk rig);
    check_posted
      "the answer, the notice in a thread and the notice in a direct message"
      rig
      [ reply (answer_of "guest 1")
      ; ephemeral Notice.Cannot_answer
      ; Reply
          { keeper = engine_name
          ; channel = dm_channel
          ; thread = message_ts 3
          ; text = Notice.text Notice.Cannot_answer
          }
      ])
;;

(* An [answering] append reported a failure, yet its row landed: here the
   walk writes that row behind the table, so the inbox's own append finds
   the file moved, reads it again, and is refused. The message is closed
   after answering, as the row says, and the guest, who got no answer, is
   told. *)
let test_an_answering_row_that_landed_closes_the_message () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    let rig = rig () in
    let walk ~host ~key ~guest ~walk_id =
      let run = answering_walk rig ~host ~key ~guest ~walk_id in
      Out_channel.with_open_gen
        [ Open_wronly; Open_append; Open_binary ]
        0o600
        (Inbox.path ~base_path ~engine_name)
        (fun channel ->
           output_string
             channel
             (Wire.to_row (Line.Answering { event_id = event 1; text = answer_of guest.text })));
      run
    in
    answer_all env base_path (deps ~walk rig);
    check_kinds "rows" base_path 1 [ "received"; "claimed"; "answering"; "failed" ];
    check_failed "closed after answering" base_path 1
      (Line.Executor Line.Executor_failure.Exit_after_answering);
    check_posted "no answer, the notice" rig [ ephemeral Notice.Cannot_answer ];
    check_no_exchange "no exchange" base_path key)
;;

(* ---------------------------------------------------------------- *)
(* Exit rows                                                        *)
(* ---------------------------------------------------------------- *)

(* Before answering, a message that raises is closed and its guest told, so
   it does not raise again ahead of each newer message; after answering it
   is closed without a word, as the answer may have gone out. *)
let test_an_exception_closes_the_message () =
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    receive base_path (message (thread_key (message_ts 2)) 2);
    let rig = rig () in
    let walk ~host ~key ~(guest : Conversation.turn) ~walk_id =
      if String.equal guest.text "guest 1"
      then failwith "walk broke"
      else answering_walk rig ~host ~key ~guest ~walk_id
    in
    let send ~authorize ~keeper_name ~channel_id ~thread_ts ~text =
      if String.equal thread_ts (message_ts 2)
      then failwith "send broke"
      else recording_send rig ~authorize ~keeper_name ~channel_id ~thread_ts ~text
    in
    answer_all ~slots:1 env base_path (deps ~walk ~send rig);
    check_kinds "before answering" base_path 1 [ "received"; "claimed"; "failed" ];
    check_failed "raised" base_path 1 (Line.Executor Line.Executor_failure.Executor_raised);
    check_kinds "after answering" base_path 2 [ "received"; "claimed"; "answering"; "failed" ];
    check_failed "after answering" base_path 2
      (Line.Executor Line.Executor_failure.Exit_after_answering);
    check_posted "only the one that raised before answering is told" rig
      [ ephemeral Notice.Cannot_answer ];
    (* A newer message, and a new run: the one that raised is not walked
       again. *)
    receive base_path (message (thread_key (message_ts 3)) 3);
    let again = Slack_guest_runner_rig.rig () in
    answer_all env base_path (deps again);
    check_walked "only the newer message" again [ "guest 3" ])
;;

let test_a_cancellation_leaves_the_exit_row () =
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    let rig = rig () in
    let walking, now_walking = Eio.Promise.create () in
    let never, (_ : Message.walk_run Eio.Promise.u) = Eio.Promise.create () in
    let walk ~host:(_ : Message.host) ~key:(_ : Conversation.key) ~guest:(_ : Conversation.turn)
        ~walk_id:(_ : string) =
      Eio.Promise.resolve now_walking ();
      Eio.Promise.await never
    in
    (match
       with_runner env base_path (deps ~walk rig) (fun runner ->
         Runner.wake runner ~engine_name;
         Eio.Promise.await walking;
         failwith "stop the server")
     with
     | () -> fail "the switch did not fail"
     | exception Failure message -> check string "the switch's failure" "stop the server" message);
    check_kinds "rows" base_path 1 [ "received"; "claimed"; "released" ];
    check_released "exit without state" base_path 1 Line.Before_answer_cause.Exit_without_state;
    check_posted "nothing told" rig [])
;;

(* Two walks are cancelled together: the second's exit row waits for the
   inbox lock while its fiber is cancelled, and is still written. *)
let test_a_cancellation_leaves_every_exit_row () =
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    receive base_path (message (thread_key (message_ts 2)) 2);
    let rig = rig () in
    let parked = Atomic.make 0 in
    let both, both_parked = Eio.Promise.create () in
    let never, (_ : Message.walk_run Eio.Promise.u) = Eio.Promise.create () in
    let walk ~host:(_ : Message.host) ~key:(_ : Conversation.key) ~guest:(_ : Conversation.turn)
        ~walk_id:(_ : string) =
      if Atomic.fetch_and_add parked 1 = 1 then Eio.Promise.resolve both_parked ();
      Eio.Promise.await never
    in
    (match
       with_runner ~slots:2 env base_path (deps ~walk rig) (fun runner ->
         Runner.wake runner ~engine_name;
         Eio.Promise.await both;
         failwith "stop the server")
     with
     | () -> fail "the switch did not fail"
     | exception Failure message -> check string "the switch's failure" "stop the server" message);
    check int "both walked" 2 (Atomic.get parked);
    List.iter
      (fun n ->
         check_kinds "rows" base_path n [ "received"; "claimed"; "released" ];
         check_released "exit without state" base_path n Line.Before_answer_cause.Exit_without_state)
      [ 1; 2 ])
;;

(* A walk that is cancelled raises something else, as one whose process is
   killed may: the message leaves as cancelled, put back, not closed as
   raised, and nobody is told. *)
let test_an_exception_while_cancelled_puts_the_message_back () =
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    let rig = rig () in
    let walking, now_walking = Eio.Promise.create () in
    let never, (_ : Message.walk_run Eio.Promise.u) = Eio.Promise.create () in
    let walk ~host:(_ : Message.host) ~key:(_ : Conversation.key) ~guest:(_ : Conversation.turn)
        ~walk_id:(_ : string) =
      Eio.Promise.resolve now_walking ();
      match Eio.Promise.await never with
      | run -> run
      | exception Eio.Cancel.Cancelled (_ : exn) -> failwith "the walk's process was killed"
    in
    (match
       with_runner env base_path (deps ~walk rig) (fun runner ->
         Runner.wake runner ~engine_name;
         Eio.Promise.await walking;
         failwith "stop the server")
     with
     | () -> fail "the switch did not fail"
     | exception Failure message -> check string "the switch's failure" "stop the server" message);
    check_kinds "rows" base_path 1 [ "received"; "claimed"; "released" ];
    check_released "exit without state" base_path 1 Line.Before_answer_cause.Exit_without_state;
    check_posted "nothing told" rig [])
;;

(* A patch that names a walk for the Keeper's guests: that walk's answer is
   sent and kept as a guest walk's is. Without one the guest is told the
   Keeper cannot answer, and the guest walk does not answer in its place,
   nor where the patches do not say whether there is such a walk. *)
let test_a_patch_walk_answers_in_place_of_the_guest_walk () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    List.iter (fun n -> receive base_path (message key n)) [ 1; 2; 3 ];
    let rig = rig () in
    let asked = ref [] in
    let run (received : Line.received) ~(guest : Conversation.turn) =
      asked := !asked @ [ Line.Event_id.to_string received.event_id, guest.text ];
      { Message.answer =
          (if Line.Event_id.equal received.event_id (event 1)
           then Ok "from the patch"
           else Error "the reviewer blocked the answer: secret")
      ; stopped_at = None
      }
    in
    let patch_walk ~engine_name:keeper =
      check string "asked for the Keeper the guest wrote to" engine_name keeper;
      if List.length !asked < 2 then Ok (Some run) else Error "a patch file is not read"
    in
    answer_all ~slots:1 env base_path (deps ~patch_walk rig);
    check (list (pair string string)) "the patch's walk ran while the patches named one"
      [ "Ev0001", "guest 1"; "Ev0002", "guest 2" ] !asked;
    check_walked "the guest walk never ran" rig [];
    check_kinds "answered" base_path 1 [ "received"; "claimed"; "answering"; "answered" ];
    List.iter
      (fun n ->
         check_kinds "not answered" base_path n [ "received"; "claimed"; "failed" ];
         check_failed "not answered" base_path n (Line.Executor Line.Executor_failure.Walk_failed))
      [ 2; 3 ];
    check_posted "the answer, then only the notice" rig
      [ reply "from the patch"
      ; ephemeral ~thread:(message_ts 1) Notice.Cannot_answer
      ; ephemeral ~thread:(message_ts 1) Notice.Cannot_answer
      ];
    check (list (pair string string)) "only the answered message is kept"
      [ "guest 1", "from the patch" ] (exchanges base_path key))
;;

(* The guest's permission is judged again once the patch's walk has answered,
   as it is for the guest walk's answer. *)
let test_a_refusal_before_sending_keeps_a_patch_answer_in () =
  with_base_path (fun env base_path ->
    let key = thread_key (message_ts 1) in
    receive base_path (message key 1);
    let rig = rig () in
    let answered = ref false in
    let recheck (_ : Line.received) =
      if !answered
      then Message.Refused { notice = Some refusal; detail = "test" }
      else Message.Still_admitted
    in
    let run (_ : Line.received) ~guest:(_ : Conversation.turn) =
      answered := true;
      { Message.answer = Ok "from the patch"; stopped_at = None }
    in
    let patch_walk ~engine_name:(_ : string) = Ok (Some run) in
    answer_all env base_path (deps ~recheck ~patch_walk rig);
    check bool "the patch's walk ran" true !answered;
    check_kinds "rows" base_path 1 [ "received"; "claimed"; "failed" ];
    check_failed "refused" base_path 1 (Line.Executor Line.Executor_failure.Refused_on_recheck);
    check_posted "only the notice, no answer" rig [ ephemeral refusal ];
    check_no_exchange "no exchange" base_path key)
;;

(* Patches run operator Keepers only, so a person's Keeper is not looked up. *)
let test_a_person_s_keeper_asks_no_patch () =
  with_base_path (fun env base_path ->
    receive base_path (message (thread_key (message_ts 1)) 1);
    let rig = rig () in
    let person =
      { host with
        Message.host =
          Keeper_turn_driver.Person_host
            { owner = authz "owner" Authz_types.User_id.of_string "owner-1"
            ; keeper_id = authz "keeper" Authz_types.Keeper_id.of_string "keeper-1"
            ; engine_name
            }
      }
    in
    answer_all env base_path
      (deps
         ~resolve_host:(fun ~engine_name:(_ : string) -> Ok person)
         ~patch_walk:(fun ~engine_name:(_ : string) -> fail "a person's Keeper asked the patches")
         rig);
    check_walked "the guest walk answers" rig [ "guest 1" ];
    check_posted "its answer" rig [ reply (answer_of "guest 1") ])
;;

let one_message =
  [ test_case "an answer is sent and kept" `Quick test_an_answer_is_sent_and_kept
  ; test_case "walk history is private to each grant" `Quick test_two_grants_do_not_share_a_walk_history
  ; test_case "redaction precedes the inbox, post and history" `Quick test_redacted_answer_is_sent_and_kept
  ; test_case
      "a patch's walk answers in place of the guest walk"
      `Quick
      test_a_patch_walk_answers_in_place_of_the_guest_walk
  ; test_case
      "a refusal before sending keeps a patch's answer in"
      `Quick
      test_a_refusal_before_sending_keeps_a_patch_answer_in
  ; test_case "a person's Keeper asks no patch" `Quick test_a_person_s_keeper_asks_no_patch
  ; test_case "a threaded DM answers in its original thread" `Quick test_a_threaded_dm_answers_in_the_original_thread
  ; test_case
      "a refusal on claim is told only to the guest"
      `Quick
      test_a_refusal_on_claim_is_told_only_to_the_guest
  ; test_case
      "a refusal before sending sends no answer"
      `Quick
      test_a_refusal_before_sending_sends_no_answer
  ; test_case
      "an undecided judgment puts the message back"
      `Quick
      test_an_undecided_judgment_puts_the_message_back
  ; test_case "a busy account puts the message back" `Quick test_a_busy_account_puts_the_message_back
  ; test_case "a size refusal asks for a new thread" `Quick test_a_size_refusal_asks_for_a_new_thread
  ; test_case
      "a refused runtime tells the guest only that"
      `Quick
      test_a_refused_runtime_tells_the_guest_only_that
  ; test_case "revoke after answering and before retry" `Quick test_revoked_after_durable_answer
  ; test_case "an oversized guest answer does not enter history" `Quick
      test_oversized_answer_sends_only_the_notice
  ; test_case "a failed send is failed and not kept" `Quick test_a_failed_send_is_failed_and_not_kept
  ; test_case "an app cannot send while unavailable" `Quick test_an_unavailable_app_cannot_deliver_a_notice
  ; test_case "an answer that never left is told" `Quick test_an_answer_that_never_left_is_told
  ; test_case
      "an unreadable reply ts keeps no exchange"
      `Quick
      test_an_unreadable_reply_ts_keeps_no_exchange
  ; test_case
      "a Keeper app's message goes out through that app"
      `Quick
      test_a_keeper_app_s_message_goes_out_through_that_app
  ; test_case
      "an answering row that landed closes the message"
      `Quick
      test_an_answering_row_that_landed_closes_the_message
  ]
;;

let exit_rows =
  [ test_case "an exception closes the message" `Quick test_an_exception_closes_the_message
  ; test_case "a cancellation leaves the exit row" `Quick test_a_cancellation_leaves_the_exit_row
  ; test_case
      "a cancellation leaves every exit row"
      `Quick
      test_a_cancellation_leaves_every_exit_row
  ; test_case
      "an exception while cancelled puts the message back"
      `Quick
      test_an_exception_while_cancelled_puts_the_message_back
  ]
;;
