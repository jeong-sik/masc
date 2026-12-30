open Test_keeper_chat_store_fixture
module K = Masc.Keeper_chat_store
module MS = Masc.Keeper_world_observation_message_scope
module D = Keeper_chat_delivery_identity

let owner = Authz_types.User_id.of_string "owner-1" |> Result.get_ok
let dashboard = Masc.Surface_ref.Dashboard { session_id = None }
let question = "project:781"
let response = "answer:431"
let request_id name = D.Request_id.of_string name |> Result.get_ok
let pause n = D.Operation_native { operation_id = request_id "prior"; continuation_id = request_id n }

let with_chat ?(before_read = fun _ -> ()) ?(goes_on = false) ?(other_inputs = []) check =
  with_eio_fs @@ fun () ->
  let base_dir = temp_base_path "dashboard-exchange" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) @@ fun () ->
  let meta = make_meta "dashboard-exchange" in
  let keeper_name = meta.name and config = Masc.Workspace.default_config base_dir in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let turn absolute_turn = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  let user dashboard_sender surface id content =
    let speaker : K.speaker = { speaker_id = None; speaker_name = None; speaker_authority = K.Owner } in
    K.append_user_message_once ~base_dir ~keeper_name ~delivery_key:(failure_key id)
      ~surface ~speaker ?dashboard_sender ~content () |> Result.get_ok |> ignore
  in
  let answer delivery_key surface number =
    K.append_assistant_message_once ~base_dir ~keeper_name ~surface ~delivery_key
      ~turn_ref:(turn number) ~content:response () |> Result.get_ok |> ignore
  in
  let clear () =
    let transcript = K.open_transcript ~base_dir ~keeper_name |> Result.get_ok |> Option.get in
    let record = Masc.Keeper_session_record.place ~base_path:base_dir ~keeper_name in
    Masc_test_deps.clear_session_record record ~next_turn:(turn 3) ~chat_end:transcript.rows_end
  in
  let activity () =
    let surface = Masc.Surface_ref.Slack
      { team_id = Some "T1"; channel_id = "C1"; channel_name = None; thread_ts = None } in
    for i = 1 to MS.default_recent_direct_limit + 1 do
      K.append_user_message ~base_dir ~keeper_name ~surface ~content:("room-" ^ string_of_int i) ()
    done
  in
  let ask text =
    user (Some owner) dashboard "now" "next:782";
    before_read (chat_path ~base_dir ~keeper_name);
    let id = Keeper_chat_operation.Operation_id.of_string "now" |> Result.get_ok in
    let direct_message = Masc.Keeper_invocation_contract.direct_message
      ~input_operations:((id, text) :: other_inputs) ~media_store:(Agent_core.History.Memory_store.create ())
      ~keeper_name ~prompt:text ~direct_reply:true ~channel:"" ~user_blocks:[] ~attachments:[] ()
      |> Result.get_ok in
    Masc.Keeper_direct_turn_prompt.recent_conversation ~config ~meta ~goes_on direct_message
  in
  check ~user ~answer ~clear ~activity ~ask

let contents lines = List.map (fun (line : MS.recent_direct_line) -> line.content) lines

let reply_role lines =
  let line = List.find (fun (line : MS.recent_direct_line) -> String.equal line.content response) lines in
  line.role

let after_channel_activity () =
  with_chat @@ fun ~user ~answer ~clear:_ ~activity ~ask ->
  user (Some owner) dashboard "prior" question;
  answer (failure_key "prior") dashboard 1;
  activity ();
  let lines = ask "next:782" in
  Alcotest.(check bool) "a regular reply is quoted without inferring a decision" true
    (reply_role lines = MS.Previous_dashboard_assistant MS.Quoted);
  let prompt = MS.render_recent_direct_conversation_context lines in
  List.iter (fun needle -> check_contains ~name:"quote reaches the model" ~needle prompt)
    [question; response];
  Alcotest.(check bool) "the current operation already has its input" false
    (String_util.contains_substring prompt "next:782");
  let room = List.init MS.default_recent_direct_limit (fun i -> "room-" ^ string_of_int (i + 2)) in
  Alcotest.(check (list string)) "keep both previous lines and the complete recent activity"
    (question :: response :: room) (contents lines);
  Alcotest.(check bool) "the previous speaker is recorded with the input" true
    (Outside_text_laws.mem_identity Authz_types.User_id.equal String.equal (MS.writers lines)
       (Outside_text_laws.Masc_person owner))

let no_duplicate () =
  with_chat (fun ~user ~answer ~clear:_ ~activity ~ask ->
    user (Some owner) dashboard "prior" question;
    activity ();
    answer (pause "waiting") dashboard 1;
    let lines = ask "next:782" in
    Alcotest.(check bool) "a recent pause keeps its original timing" true
      (reply_role lines = MS.Assistant (MS.Own_line MS.Before_approval));
    Alcotest.(check (list string)) "restore just the missing question beside a visible pause"
      [question; response]
      (List.filter (fun s -> String.equal s question || String.equal s response) (contents lines)));
  with_chat (fun ~user ~answer ~clear:_ ~activity:_ ~ask ->
    user (Some owner) dashboard "prior" question;
    answer (failure_key "prior") dashboard 1;
    Alcotest.(check (list string)) "an adjacent exchange is already present"
      [question; response] (contents (ask "next:782")))

let no_unverified_exchange () =
  let other = Authz_types.User_id.of_string "owner-2" |> Result.get_ok in
  let other_lane = Masc.Surface_ref.Dashboard { session_id = Some "other" } in
  let regular = [failure_key "prior"] in
  let absent label sender surface deliveries input =
    with_chat @@ fun ~user ~answer ~clear:_ ~activity ~ask ->
    user (Some owner) dashboard "older" "even earlier";
    answer (failure_key "older") dashboard 1;
    user sender surface "prior" question;
    List.iteri (fun i key -> answer key surface (i + 2)) deliveries;
    activity ();
    let values = contents (ask input) in
    Alcotest.(check bool) label false
      (List.exists (fun s -> List.mem s [question; response; "even earlier"]) values)
  in
  absent "different operator" (Some other) dashboard regular "next:782";
  absent "unknown operator" None dashboard regular "next:782";
  absent "different dashboard" (Some owner) other_lane regular "next:782";
  absent "unanswered input" (Some owner) dashboard [] "next:782";
  absent "other request with the same response" (Some owner) dashboard [failure_key "wrong"] "next:782";
  absent "two possible pauses" (Some owner) dashboard [pause "a"; pause "b"] "next:782";
  absent "input did not supply this row" (Some owner) dashboard regular "redacted";
  with_chat @@ fun ~user ~answer ~clear ~activity ~ask ->
  user (Some owner) dashboard "prior" question;
  answer (failure_key "prior") dashboard 1;
  clear ();
  activity ();
  let values = contents (ask "next:782") in
  Alcotest.(check bool) "keeps activity after the clear" true (List.mem "room-2" values);
  Alcotest.(check bool) "no quotes from before the clear" false
    (List.mem question values || List.mem response values)

let earlier_pause () =
  with_chat @@ fun ~user ~answer ~clear:_ ~activity ~ask ->
  user (Some owner) dashboard "prior" question;
  answer (pause "waiting") dashboard 1;
  activity ();
  let lines = ask "next:782" in
  Alcotest.(check bool) "a restored pause with identical words is still pre-approval" true
    (reply_role lines = MS.Previous_dashboard_assistant MS.Before_approval)

let connector_pause () =
  let slack = Masc.Surface_ref.Slack
      { team_id = Some "T1"; channel_id = "C1"; channel_name = None; thread_ts = None } in
  let recent key =
    with_chat @@ fun ~user:_ ~answer ~clear:_ ~activity:_ ~ask ->
    answer key slack 1;
    ask "next:782"
  in
  let normal = recent (failure_key "prior") and paused = recent (pause "waiting") in
  Alcotest.(check bool) "the existing Slack quote has pre-approval evidence" true
    (reply_role paused = MS.Assistant (MS.Own_line MS.Before_approval));
  Alcotest.(check (list string)) "the submitted text is identical" (contents normal) (contents paused);
  Alcotest.(check bool) "the model can distinguish the two records" false
    (String.equal (MS.render_recent_direct_conversation_context normal)
                  (MS.render_recent_direct_conversation_context paused));
  with_chat @@ fun ~user ~answer ~clear:_ ~activity ~ask ->
  user (Some owner) dashboard "prior" question;
  answer (pause "waiting") slack 1;
  activity ();
  let values = contents (ask "next:782") in
  Alcotest.(check bool) "a connector pause cannot complete a dashboard pair" false
    (List.mem question values || List.mem response values)

let no_replayed_input () =
  let prior = Keeper_chat_operation.Operation_id.of_string "prior" |> Result.get_ok in
  let run ~goes_on ~other_inputs =
    with_chat ~goes_on ~other_inputs @@ fun ~user ~answer ~clear:_ ~activity ~ask ->
    user (Some owner) dashboard "prior" question;
    answer (pause "waiting") dashboard 1;
    activity ();
    let values = contents (ask "next:782") in
    Alcotest.(check bool) "only a continuation needs the current message from storage"
      goes_on (List.mem "next:782" values);
    Alcotest.(check bool) "a resumed or already supplied exchange is not reintroduced"
      false (List.mem question values || List.mem response values)
  in
  run ~goes_on:true ~other_inputs:[];
  run ~goes_on:false ~other_inputs:[prior, question]

let interrupted_read () =
  (* Damage only the completed test transcript. Appends still use the
     ordinary delivery index and its stricter write rules. *)
  let change apply path =
    let found = ref false in
    let replace line =
      if String.trim line = "" then line
      else
        let row = Yojson.Safe.from_string line in
        if Yojson.Safe.Util.member "content" row <> `String "boundary" then line
        else (found := true; apply row)
    in
    let updated = read_file path |> String.split_on_char '\n' |> List.map replace in
    if not !found then Alcotest.fail "missing input to fault injection";
    write_file path (String.concat "\n" updated)
  in
  let bad_field key row =
    let fields = Yojson.Safe.Util.to_assoc row |> List.remove_assoc key in
    Yojson.Safe.to_string (`Assoc ((key, `Int 42) :: fields))
  in
  let exercise label expected apply =
    with_chat ~before_read:(change apply) @@ fun ~user ~answer ~clear:_ ~activity ~ask ->
    user (Some owner) dashboard "prior" question;
    answer (failure_key "prior") dashboard 1;
    user (Some owner) dashboard "middle" "boundary";
    activity ();
    let values = contents (ask "next:782") in
    Alcotest.(check bool) "the regular context survives" true (List.mem "room-2" values);
    Alcotest.(check bool) label expected (List.mem question values);
    Alcotest.(check bool) label expected (List.mem response values)
  in
  exercise "a blank line is not a missing record" true (fun _ -> "  \t");
  exercise "do not look past invalid JSON" false (fun _ -> "{");
  exercise "do not look past an invalid surface" false (bad_field "surface");
  exercise "do not look past an invalid sender" false (bad_field "dashboard_sender")

let suites =
  [ "previous dashboard exchange",
    [ Alcotest.test_case "other-channel activity keeps the preceding exchange and its writer"
        `Quick after_channel_activity
    ; Alcotest.test_case "a visible answer is not duplicated" `Quick no_duplicate
    ; Alcotest.test_case "stop at a different writer, request, lane or clear"
        `Quick no_unverified_exchange
    ; Alcotest.test_case "approval timing survives a long gap" `Quick earlier_pause
    ; Alcotest.test_case "a continuation never revives its own input" `Quick no_replayed_input
    ; Alcotest.test_case "unreadable records end the lookback" `Quick interrupted_read
    ; Alcotest.test_case "existing connector quotes keep timing without widening history"
        `Quick connector_pause ] ]
