let deliver ~events ~load_blocks ~begin_answer ~send =
  let open Result.Syntax in
  let rec loop terminal =
    match Keeper_chat_run_signal.read events with
    | Keeper_chat_run_signal.Closed -> Error "Telegram event stream closed before terminal completion"
    | Keeper_chat_run_signal.Failed { issue; _ } ->
      (* An input-restart attempt sends nothing, so the run's failure is the
         only word the asker gets once its restarts run out. Discord and
         Slack send the same notice; the send's own result is the delivery. *)
      let* messages =
        Keeper_telegram_render.render
          ~reply:(Keeper_chat_run_signal.failure_notice issue) ~blocks:None
      in
      send messages
    | Keeper_chat_run_signal.Reply details -> loop (Some details)
    | Keeper_chat_run_signal.Finished ->
      (match terminal with
       | None -> Error "Telegram run completed without terminal reply details"
       | Some details ->
         let send messages =
           let* () = begin_answer details.Keeper_chat_events.turn_ref in
           send messages
         in
         let send_row () =
           let* blocks = load_blocks details.Keeper_chat_events.turn_ref in
           let* messages = Keeper_telegram_render.render ~reply:details.reply ~blocks in
           send messages
         in
         match details.turn_outcome with
         | Keeper_turn_outcome.Visible_reply -> send_row ()
         | Awaiting_gate_approval when String.trim details.reply <> "" -> send_row ()
         | Continuation_checkpoint ->
           let* messages = Keeper_telegram_render.render ~reply:"" ~blocks:(Some [Keeper_chat_blocks.Status {kind=Continuation_checkpoint}]) in
           send messages
         | Awaiting_gate_approval ->
           let* messages = Keeper_telegram_render.render ~reply:"" ~blocks:(Some [Keeper_chat_blocks.Status {kind=Awaiting_gate_approval}]) in
           send messages
         | Input_restart | Terminal_effect_settled | Handed_to_next_turn | No_visible_reply -> Ok ())
    | Keeper_chat_run_signal.Progress -> loop terminal
  in loop None
