open Masc_tui_core
open Masc_tui_keymap

let dispatch_queue_context_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  let norm = Keymap.replay_ime_event norm in
  match norm.key with
  | Keymap.Input.Char "n" when Update_key_text.is_printable_key norm ->
      (match Chat_submit.queue_run_next_target m with
       | None -> None
       | Some { keeper; request_id; interrupt_token; _ } ->
           let req = Cmd.Post_keeper_run_next { keeper; request_id; interrupt_token } in
           let queue = Fleet_chat_stream.chat_queue_for ~keeper m.fleet in
           let queue =
             { queue with
               read =
                 Observed.supersede (Cmd.read_of_post ~epoch:m.epoch ~now req)
                   (Fleet_chat_stream.queue_read_slot queue) }
           in
           let fleet = Fleet_chat_stream.set_chat_queue ~keeper queue m.fleet in
           let next =
             Model.with_toast ~now ~level:Model.Toast_info
               (Say.make ~ko:"대기 메시지 우선 실행 요청 중"
                  ~en:"Requesting priority for the queued message")
               { m with fleet }
           in
           Some (next,
             [ Cmd.Http_post { epoch = m.epoch; req } ]))
  | Keymap.Input.Char "j" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Down))
  | Keymap.Input.Char "k" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Up))
  | Keymap.Input.Char "g" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Home))
  | Keymap.Input.Char "G" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.End))
  | Keymap.Input.Char "[" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Sub_tab Keymap.Prev))
  | Keymap.Input.Char "]" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Sub_tab Keymap.Next))
  | Keymap.Input.Char "(" when Update_key_text.is_printable_key norm && Option.is_some (Update_action_reads.flow_pager_keeper m) ->
      Some (Update_actions.execute_action ~now m (Keymap.Cycle_doc_tab Keymap.Prev))
  | Keymap.Input.Char ")" when Update_key_text.is_printable_key norm && Option.is_some (Update_action_reads.flow_pager_keeper m) ->
      Some (Update_actions.execute_action ~now m (Keymap.Cycle_doc_tab Keymap.Next))
  | Keymap.Input.Char "<" when Update_key_text.is_printable_key norm ->
      Some
        (Update_actions.execute_action ~now m
           (Keymap.Step_context_item Keymap.Prev))
  | Keymap.Input.Char ">" when Update_key_text.is_printable_key norm ->
      Some
        (Update_actions.execute_action ~now m
           (Keymap.Step_context_item Keymap.Next))
  | Keymap.Input.Char "v" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Cycle_view_mode)
  | Keymap.Input.Char "?" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Open_help)
  | Keymap.Input.Tab when (not norm.mods.ctrl) && not norm.mods.alt ->
      let dir = if norm.mods.shift then Keymap.Prev else Keymap.Next in
      Some (Update_actions.execute_action ~now m (Keymap.Sub_tab dir))
  | Keymap.Input.Char _
  | Keymap.Input.Enter
  | Keymap.Input.Tab
  | Keymap.Input.Backspace
  | Keymap.Input.Escape
  | Keymap.Input.Delete
  | Keymap.Input.Insert
  | Keymap.Input.Up
  | Keymap.Input.Down
  | Keymap.Input.Left
  | Keymap.Input.Right
  | Keymap.Input.Home
  | Keymap.Input.End
  | Keymap.Input.Page_up
  | Keymap.Input.Page_down
  | Keymap.Input.Function _ ->
      None
