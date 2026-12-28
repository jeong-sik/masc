open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let check = Alcotest.check
let keeper = "alpha"

let open_chat (m : Model.t) =
  let fleet =
    Fleet_roster.apply_keepers ~observed_at:t0
      [ sample_keeper keeper; sample_keeper "beta" ]
      m.fleet
  in
  let m = in_alpha_chat { m with fleet } in
  { m with drafts = m.drafts |> Drafts.set_active_keeper keeper |> Drafts.set_focus true }

let in_chat () =
  open_chat (Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:36 ())

let written (m : Model.t) = Drafts.draft_for ~keeper m.drafts
let write text (m : Model.t) = { m with drafts = Drafts.insert_text text m.drafts }
let leave_box (m : Model.t) = { m with drafts = Drafts.set_focus false m.drafts }

let attach (file : Wire_attachment.t) (m : Model.t) =
  { m with drafts = Drafts.add_attachment ~keeper file m.drafts }

let picture : Wire_attachment.t =
  {
    id = "att-1";
    attachment_id = "att-1";
    sha256 = None;
    url = "/api/v1/attachments/att-1";
    mime_type = "image/png";
    kind = Kind_image;
    bytes = 10;
    width = None;
    height = None;
    filename = Some "screen.png";
    origin = None;
    retention = None;
  }

let press key m = fst (Update.step ~now:t1 m (Msg.Key_event key))
let up = press (key Keymap.Input.Up)

let send m =
  let sent, cmds = Update.step ~now:t0 m (Msg.Key_event (key Keymap.Input.Enter)) in
  let requests =
    List.filter_map
      (function
        | Cmd.Http_post_stream
            { req = Cmd.Stream_keeper_chat { request; is_btw = false }; _ } ->
            Some request
        | _ -> None)
      cmds
  in
  match requests with
  | [ request ] -> (sent, request)
  | _ -> Alcotest.failf "expected one message to go out, got %d" (List.length requests)

let end_with error (request : Wire_chat_submit.chat_submit_request) (m : Model.t) =
  Update.step ~now:t1 m
    (Msg.Chat_stream_done
       {
         epoch = m.epoch;
         keeper;
         request_id = request.request_id;
         is_btw = false;
         result = Error error;
       })

let no_connection = Msg.Transport Health.Connect_refused
let cut_off = Msg.Transport Health.Stream_eof

(* A message that never reached the server. *)
let unsent m =
  let sent, request = send m in
  (fst (end_with no_connection request sent), request)

(* A message whose stream broke before the server said anything. *)
let unconfirmed m =
  let sent, request = send m in
  (fst (end_with cut_off request sent), request)

let asks_about (request : Wire_chat_submit.chat_submit_request) =
  Cmd.reads (Cmd.Get_chat_status { keeper; operation_id = request.request_id })

let answer_status (request : Wire_chat_submit.chat_submit_request) result (m : Model.t) =
  let reply =
    Msg.chat_status_reply ~keeper ~operation_id:request.request_id ~requested_at:t1 result
  in
  fst (Update.step ~now:t2 m (Msg.Http_reply { epoch = m.epoch; reply }))

let operation_id (request : Wire_chat_submit.chat_submit_request) =
  Result.get_ok (Keeper_chat_operation.Operation_id.of_string request.request_id)

let same_request (a : Wire_chat_submit.chat_submit_request)
    (b : Wire_chat_submit.chat_submit_request) =
  String.equal a.request_id b.request_id

let test_an_unsent_message_goes_out_again_as_the_same_request () =
  let failed, first = in_chat () |> attach picture |> write "look at this" |> unsent in
  let back = up failed in
  check Alcotest.string "its words are back in the box" "look at this" (written back).text;
  check Alcotest.int "and nothing is left waiting" 0
    (List.length (Drafts.pending_txs_for_keeper ~keeper back.drafts));
  let _, again = send back in
  check Alcotest.bool "the server can tell it is the same request" true
    (same_request first again);
  check Alcotest.string "with the same words" first.message again.message;
  check Alcotest.bool "and the same files" true
    (List.equal Wire_attachment.equal first.attachments again.attachments)

let test_return_is_private_to_the_sender () =
  let reconnect id (m : Model.t) =
    let who : Wire_common.auth_whoami =
      { principal = { kind = Rbac.Human; id }; role = Rbac.Admin;
        binding = { kind = Rbac.Session; id = id ^ "-session" } }
    in
    let health = Msg.Server_health_result { epoch = m.epoch; result = Ok (sample_health ()) } in
    let probing, _ = Update.step ~now:t1 m health in
    let reply = Msg.Reply_auth_whoami (Ok who) in
    let next, _ = Update.step ~now:t2 probing (Msg.Http_reply { epoch = probing.epoch; reply }) in
    open_chat next
  in
  let failed, first =
    Model.initial ~cols:120 ~rows:36 () |> reconnect "one" |> attach picture
    |> write "for my eyes" |> unsent
  in
  let _, retry = failed |> reconnect "one" |> up |> send in
  check Alcotest.bool "the sender retries the same request" true (same_request first retry);
  check Alcotest.bool "with the same file" true
    (List.equal Wire_attachment.equal [ picture ] retry.attachments);
  let after_switch (old : Model.t) =
    let uploading = { old with drafts = Drafts.inc_uploading ~keeper old.drafts } in
    let next = reconnect "two" uploading in
    let late =
      Msg.Attachment_uploaded
        { epoch = old.epoch; target = Cmd.Upload_for_keeper keeper;
          filename = picture.filename; result = Ok picture }
    in
    let arrived = fst (Update.step ~now:t2 next late) in
    let outside = press (char_key "e") (leave_box arrived) in
    check Alcotest.string "editing outside the box cannot recover it" "" (written outside).text;
    check Alcotest.int "editing cannot recover another sender's file" 0
      (List.length (written outside).attachments);
    let current = up arrived in
    check Alcotest.string "the previous sender's words cannot be restored" "" (written current).text;
    let _, fresh = send (write "for my eyes" current) in
    check Alcotest.int "neither the old file nor a late upload was sent" 0
      (List.length fresh.attachments);
    check Alcotest.bool "this is a different request" false (same_request first fresh)
  in
  after_switch failed;
  after_switch (up failed)

let test_only_a_message_that_did_not_go_comes_back () =
  let starting =
    let json =
      `Assoc
        [
          ("error", `String "the server is still starting");
          ("code", `String "server_booting");
        ]
    in
    match Wire_common.decode_api_error json with
    | Ok api_error ->
        Msg.Http_error
          { status = 503; body = Yojson.Safe.to_string json; api_error = Some api_error }
    | Error detail -> Alcotest.fail detail
  in
  let timed_out phase =
    Msg.Transport (Health.Timeout_detail { phase; after_sec = None; path = None })
  in
  let http status = Msg.Http_error { status; body = "{}"; api_error = None } in
  let comes_back error =
    let sent, request = send (write "hello" (in_chat ())) in
    let ended, cmds = end_with error request sent in
    let back = String.equal (written (up ended)).text "hello" in
    check Alcotest.bool "either the box or the server knows about it" (not back)
      (asks_about request cmds);
    back
  in
  List.iter
    (fun (name, expected, error) ->
      check Alcotest.bool name expected (comes_back error))
    [
      ("no connection", true, no_connection);
      ("no connection in time", true, timed_out Health.Timeout_connect);
      ("a refusal", true, http 409);
      ("a server that is still starting", true, starting);
      ("no answer in time", false, timed_out Health.Timeout_response);
      ("a broken connection", false, cut_off);
      ("an error of a server in between", false, http 502);
    ]

let test_other_words_are_another_request () =
  let failed, first = unsent (write "hello" (in_chat ())) in
  let back = up failed in
  let _, edited = send (write " again" back) in
  check Alcotest.string "the edited words go out" "hello again" edited.message;
  check Alcotest.bool "as another request" false (same_request first edited);
  let emptied = { back with drafts = Drafts.clear_current_draft_all back.drafts } in
  let _, retyped = send (write "hello" emptied) in
  check Alcotest.bool "so do the same words written anew" false
    (same_request first retyped)

let test_a_request_the_server_took_does_not_go_out_again () =
  let waiting, first = unconfirmed (write "hello" (in_chat ())) in
  let operation : Wire_chat_operations.chat_operation =
    {
      id = operation_id first;
      sequence = 1L;
      state = Keeper_chat_operation.State_name.Failed;
      message = None;
      failure_detail = Some "the provider is out of credit";
      batch_execution_id = None;
    }
  in
  let failed = answer_status first (Ok operation) waiting in
  let _, again = send (up failed) in
  check Alcotest.string "the words go out" "hello" again.message;
  check Alcotest.bool "as a request that can run" false (same_request first again)

let test_a_message_without_a_record_is_not_run_twice () =
  let waiting, first = unconfirmed (write "hello" (in_chat ())) in
  let absence =
    { Keeper_chat_operation_read.keeper_name = keeper; operation_id = operation_id first }
  in
  let body =
    Keeper_chat_operation_read.public_error_json ~absence
      ~code:Keeper_chat_operation_read.unknown_operation_code
      ~message:"The operation was not found." ~incident_id:"incident-1" ()
    |> Yojson.Safe.to_string
  in
  let unknown =
    answer_status first (Error (Msg.Http_error { status = 404; body; api_error = None })) waiting
  in
  let _, again = send (up unknown) in
  check Alcotest.bool "if the server had it after all, it finds it" true
    (same_request first again)

let test_a_message_joins_what_is_written () =
  let one, _ = in_chat () |> attach picture |> write "one" |> unsent in
  let two, second = one |> attach picture |> write "two" |> unsent in
  let writing = two |> write "three" |> up in
  check Alcotest.string "Up is the cursor's own while something is written" "three"
    (written writing).text;
  let take_back m = press (char_key "e") (leave_box m) in
  let back = take_back writing in
  check Alcotest.string "the last one comes first" "two\n\nthree" (written back).text;
  check Alcotest.bool "and the box is ready to write in" true
    (Drafts.is_focused back.drafts);
  let back = take_back back in
  check Alcotest.string "then the one before it" "one\n\ntwo\n\nthree" (written back).text;
  check Alcotest.int "a file they share is there once" 1
    (List.length (written back).attachments);
  let _, joined = send back in
  check Alcotest.bool "together they are another request" false
    (same_request second joined)

let test_a_message_set_aside_stays_the_same_request () =
  let failed, first = unsent (write "hello" (in_chat ())) in
  let back = up failed in
  let elsewhere = { back with drafts = Drafts.set_active_keeper "beta" back.drafts } in
  let sent, by_name = send (write "@alpha look" elsewhere) in
  check Alcotest.bool "a message addressed by name is its own request" false
    (same_request first by_name);
  check Alcotest.string "what waited in that box is still there" "hello" (written sent).text;
  let _, again = send { sent with drafts = Drafts.set_active_keeper keeper sent.drafts } in
  check Alcotest.bool "and is still the request it was" true (same_request first again)

let test_every_reconnect_asks_what_became_of_it () =
  let waiting, request = unconfirmed (write "hello" (in_chat ())) in
  let settled, settled_request = unsent (write "hello" (in_chat ())) in
  let reconnect (m : Model.t) (replay, needs_cold_resync) =
    let event =
      Msg.Sse_observer_handshake
        {
          handshake = { instance_id = "observer-1"; replay };
          identity = None;
          needs_cold_resync;
        }
    in
    snd (Update.step ~now:t1 m (Msg.Sse_event { epoch = m.epoch; event }))
  in
  List.iter
    (fun (name, handshake) ->
      check Alcotest.bool name true (asks_about request (reconnect waiting handshake));
      check Alcotest.bool "not about one that never went" false
        (asks_about settled_request (reconnect settled handshake)))
    [
      ("after a short break", (Sse_wire.Resumed, false));
      ("after a longer one", (Sse_wire.Resumed_after_gap { missed_through = 10 }, false));
      ("on a new connection", (Sse_wire.Fresh, false));
      ("from another server", (Sse_wire.Reset Instance_changed, true));
    ]

let test_the_chat_asks_again () =
  let waiting, request = unconfirmed (write "hello" (in_chat ())) in
  let waiting = leave_box waiting in
  let _, refreshed = Update.execute_action ~now:t1 waiting Keymap.Refresh in
  check Alcotest.bool "when it is refreshed" true (asks_about request refreshed);
  let elsewhere = { waiting with nav = { waiting.nav with workspace = Nav.Pulse } } in
  let _, opened =
    Update.execute_action ~now:t1 elsewhere (Keymap.Switch_workspace Nav.Keepers)
  in
  check Alcotest.bool "and when it is opened" true (asks_about request opened)

let suites =
  [
    ( "messages that did not go",
      [
        Alcotest.test_case "sent again unchanged, it is the same request" `Quick
          test_an_unsent_message_goes_out_again_as_the_same_request;
        Alcotest.test_case "only the sender can recover a message and its files" `Quick
          test_return_is_private_to_the_sender;
        Alcotest.test_case "only a refused message comes back" `Quick
          test_only_a_message_that_did_not_go_comes_back;
        Alcotest.test_case "other words are another request" `Quick
          test_other_words_are_another_request;
        Alcotest.test_case "a request the server took does not go out again" `Quick
          test_a_request_the_server_took_does_not_go_out_again;
        Alcotest.test_case "a message without a record is not run twice" `Quick
          test_a_message_without_a_record_is_not_run_twice;
        Alcotest.test_case "it joins what is written" `Quick
          test_a_message_joins_what_is_written;
        Alcotest.test_case "set aside, it stays the same request" `Quick
          test_a_message_set_aside_stays_the_same_request;
        Alcotest.test_case "every reconnect asks about an unconfirmed one" `Quick
          test_every_reconnect_asks_what_became_of_it;
        Alcotest.test_case "the chat asks again" `Quick test_the_chat_asks_again;
      ] );
  ]
