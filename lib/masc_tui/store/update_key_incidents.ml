open Masc_tui_core
open Masc_tui_keymap

let dispatch_incidents_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  let norm = Keymap.replay_ime_event norm in
  match norm.key with
  | Keymap.Input.Char "J" when Update_key_text.is_printable_key norm ->
      let max_scroll = Update_nav.incidents_detail_max_scroll m in
      Some
        ( {
            m with
            incidents =
              Incidents.move_detail_scroll ~max_scroll ~delta:1 m.incidents;
          }
        , [] )
  | Keymap.Input.Char "K" when Update_key_text.is_printable_key norm ->
      let max_scroll = Update_nav.incidents_detail_max_scroll m in
      Some
        ( {
            m with
            incidents =
              Incidents.move_detail_scroll ~max_scroll ~delta:(-1) m.incidents;
          }
        , [] )
  | Keymap.Input.Char "z" when Update_key_text.is_printable_key norm -> (
      match Incidents.selected_entry m.incidents with
      | Some _ ->
          Some ({ m with incidents = Incidents.toggle_zoom m.incidents }, [])
      | None -> Some (m, []))
  | Keymap.Input.Char "j" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Down))
  | Keymap.Input.Char "k" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Up))
  | Keymap.Input.Char "g" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.Home))
  | Keymap.Input.Char "G" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m (Keymap.Move Keymap.End))
  | Keymap.Input.Char " " when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Toggle_expand)
  | Keymap.Input.Char "d" when Update_key_text.is_printable_key norm ->
      Some ({ m with incidents = Incidents.dismiss_selected m.incidents }, [])
  | Keymap.Input.Char ("c" | "D")
    when Update_key_text.is_printable_key norm && not m.incidents.zoomed ->
      if m.incidents.clear_confirm_armed then
        Some
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"장애 이력을 모두 비웠습니다"
                 ~en:"Cleared all incident history")
              { m with incidents = Incidents.clear_all m.incidents }
          , [] )
      else if Incidents.count m.incidents = 0 then Some (m, [])
      else
        Some
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"모든 장애 이력을 삭제하려면 [c] 또는 [D]를 한 번 더 누르세요"
                 ~en:"Press [c] or [D] again to clear all incidents")
              { m with incidents = Incidents.arm_clear_confirm m.incidents }
          , [] )
  | Keymap.Input.Char "?" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Open_help)
  | Keymap.Input.Char "o" when Update_key_text.is_printable_key norm -> (
      match Incidents.selected_entry m.incidents with
      | None -> Some (m, [])
      | Some inc -> (
          match inc.source with
          | Health.Source_keeper name ->
              Some
                (Update_nav.jump_to_keeper ~preserve_return:true
                   ~tab:Nav.Keeper_chat m name)
          | Health.Source_sandbox name ->
              let infra =
                m.infra
                |> Infra_store.set_tab Nav.Infra_sandboxes
                |> Infra_store.select_sandbox_by_keeper ~fleet:m.fleet name
              in
              let m' = { m with infra } in
              let zoomed =
                not
                  (Model.detail_visible
                     {
                       m' with
                       nav =
                         {
                           m'.nav with
                           workspace = Nav.Infra;
                           inspector = None;
                           inspector_return = None;
                           overlay = None;
                           zoomed = false;
                         };
                     })
              in
              Some
                (Update_nav.jump_to_workspace ~pane_index:1 ~zoomed
                   ~return_from:m m' Nav.Infra)
          | Health.Source_runtime lane_id ->
              let runtime =
                m.runtime
                |> Runtime_store.set_tab Nav.Runtime_failover_lanes
                |> Runtime_store.select_lane_by_id lane_id
              in
              Some
                (Update_nav.jump_to_workspace ~pane_index:1 ~zoomed:false
                   ~return_from:m { m with runtime } Nav.Runtime)
          | Health.Source_client_http | Health.Source_stream ->
              if m.incidents.zoomed then Some (m, [])
              else
                Some
                  ({ m with incidents = Incidents.set_zoomed true m.incidents }, [])))
  | Keymap.Input.Char "/" when Update_key_text.is_printable_key norm && not m.incidents.zoomed ->
      Some (Update_actions.execute_action ~now m Keymap.Focus_filter)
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
