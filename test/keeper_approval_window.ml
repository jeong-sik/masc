(* Read both the session writers and the provider message from each
   registered route. The test uses text only and the official client
   encoder to leave exactly enough room for the last request. *)
open Masc

module Channel = Keeper_continuation_channel
module Entry = Keeper_input_entry
module Speaker = Keeper_input_speaker
module Window = Runtime_model_input_tail_window

let ok = function Ok value -> value | Error detail -> Alcotest.fail detail

let project ~place ~trace_id ~keeper_name ~first ~owner =
  let trace_id = ok (Keeper_id.Trace_id.of_string trace_id) in
  let enter number reply_to text : Agent_core.Types.message =
    let surface, channel_user_id =
      match reply_to with
      | Channel.Slack { team_id; channel_id; thread_ts; user_id; _ } ->
        Surface_ref.Slack { team_id; channel_id; thread_ts; channel_name = None }, user_id
      | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
        Alcotest.fail "expected the registered Slack route"
    in
    let person =
      Keeper_request_speaker.person_of_parts
        ~chat_writer:(Keeper_chat_writer.of_route ~keeper_name (Some reply_to))
        ~sender:Keeper_request_speaker.Route_speaker ~channel:(Surface_ref.lane_label surface)
        ~channel_user_id ~channel_user_name:""
    in
    let speaker = Speaker.Person person in
    let writer =
      Entry.speaker_writer ~accounts_off:Keeper_turn_principal.accounts_off
        ~dashboard_sender:None ~surface ~reply_to person
    in
    let entry : Entry.t =
      { speaker; writer; surface; received_at = float_of_int number; reply_to
      ; quoted = []; blocks = [Keeper_multimodal_input.User_text text] }
    in
    ok (Keeper_session_record.enter_turn place ~trace_id ~number ~made_in:[]
          (Entry.writers [entry]));
    { (Agent_core.Types.user_msg (Entry.text entry.blocks)) with metadata = Speaker.metadata speaker }
  in
  let earlier = enter 1 first "Check the build" in
  let follow_up = enter 2 owner "Continue" in
  let latest = enter 3 owner "Run the check" in
  let measure_message_bytes message =
    String.length (Keeper_official_client_host.encode_history_message message)
  in
  let capacity_bytes = measure_message_bytes Window.preamble_message + measure_message_bytes latest in
  let projected =
    Window.project ~measure_message_bytes ~capacity_bytes ~reserved_bytes:0 [earlier; follow_up; latest]
    |> Result.map_error Window.budget_error_to_string |> ok
  in
  Alcotest.(check bool) "only the owner's last request fits" true (projected = [latest]);
  projected
;;
