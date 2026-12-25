open Masc_tui_core
open Masc_tui_protocol

let confirmation ~keeper action (modal : Model.inline_modal_state) =
  Nav.equal_inline_action_kind modal.kind (Nav.Keeper_control_confirm { keeper; action })

let close matches (m : Model.t) =
  if Option.exists matches m.inline_modal then
    { m with nav = { m.nav with overlay = None }; inline_modal = None }
  else m

let fail ~now ~keeper ~context matches err (m : Model.t) =
  let inline_modal =
    Option.map (fun (modal : Model.inline_modal_state) ->
      if matches modal then
        { modal with submitting = false; error = Some (Msg.http_error_detail err) }
      else modal)
      m.inline_modal
  in
  let next, cmds =
    Update_incident.record_http_incident ~now ~source:(Health.Source_keeper keeper)
      ~context err { m with inline_modal }
  in
  Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err) next, cmds

let checkpoint_success ~now ~keeper ~inventory ~matches msg (m : Model.t) =
  let cmds =
    match inventory with
    | Some _ -> []
    | None ->
        [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_checkpoints { keeper } } ]
  in
  close matches m |> Model.with_toast ~now ~level:Model.Toast_success msg, cmds

let checkpoint_purge ~now ~keeper result (m : Model.t) =
  let matches = confirmation ~keeper Nav.Keeper_act_apply_purge in
  match result with
  | Error err ->
      let context = Say.make ~ko:"체크포인트 정리" ~en:"Checkpoint purge" in
      fail ~now ~keeper ~context matches err m
  | Ok (res : Wire_keeper_checkpoints.checkpoint_purge_result) ->
      let keeper_context =
        Keeper_context_store.apply_purge_result ~observed_at:now ~keeper res
          m.keeper_context
      in
      let rpt = res.report in
      let msg =
        if res.applied then
          Say.make
            ~ko:
              (Printf.sprintf "체크포인트 정리 적용됨 (%s): %d→%d msgs, -%dB"
                 keeper rpt.messages_before rpt.messages_after rpt.bytes_removed)
            ~en:
              (Printf.sprintf "Checkpoint purge applied (%s): %d→%d msgs, -%dB"
                 keeper rpt.messages_before rpt.messages_after rpt.bytes_removed)
        else
          Say.make
            ~ko:
              (Printf.sprintf
                 "체크포인트 정리 미리보기 (%s): %d→%d msgs, -%dB (apply=%b)"
                 keeper rpt.messages_before rpt.messages_after rpt.bytes_removed
                 res.apply_allowed)
            ~en:
              (Printf.sprintf
                 "Checkpoint purge preview (%s): %d→%d msgs, -%dB (apply=%b)"
                 keeper rpt.messages_before rpt.messages_after rpt.bytes_removed
                 res.apply_allowed)
      in
      checkpoint_success ~now ~keeper ~inventory:res.inventory ~matches msg
        { m with keeper_context }

let checkpoint_delete ~now ~keeper result (m : Model.t) =
  let matches = confirmation ~keeper Nav.Keeper_act_delete_history in
  match result with
  | Error err ->
      let context = Say.make ~ko:"체크포인트 이력 삭제" ~en:"Checkpoint history delete" in
      fail ~now ~keeper ~context matches err m
  | Ok (res : Wire_keeper_checkpoints.checkpoint_delete_result) ->
      let keeper_context =
        match res.inventory with
        | Some inv ->
            Keeper_context_store.apply_checkpoints ~observed_at:now ~keeper inv
              m.keeper_context
        | None -> m.keeper_context
      in
      let msg =
        Say.make
          ~ko:
            (Printf.sprintf "체크포인트 이력 삭제 (%s): 삭제 %d · 누락 %d · 거절 %d"
               keeper (List.length res.deleted) (List.length res.missing)
               (List.length res.refused))
          ~en:
            (Printf.sprintf "Checkpoint history delete (%s): deleted %d · missing %d · refused %d"
               keeper (List.length res.deleted) (List.length res.missing)
               (List.length res.refused))
      in
      checkpoint_success ~now ~keeper ~inventory:res.inventory ~matches msg
        { m with keeper_context }

let control ~now ~keeper ~label ~refresh_roster result (m : Model.t) =
  (* The control reply names the Keeper and carries no action identifier.
     These three forms share it. Checkpoints have their own replies. *)
  let matches (modal : Model.inline_modal_state) =
    confirmation ~keeper Nav.Keeper_act_shutdown modal
    || confirmation ~keeper Nav.Keeper_act_reset modal
    || Nav.equal_inline_action_kind modal.kind (Nav.Keeper_clear_form keeper)
  in
  match result with
  | Error err -> fail ~now ~keeper ~context:label matches err m
  | Ok () ->
      let m = close matches m in
      let keeper_context =
        Keeper_context_store.mark_keeper_context_stale ~keeper m.keeper_context
      in
      let next =
        { m with keeper_context }
        |> Model.with_toast ~now ~level:Model.Toast_success label
      in
      let ks_cur = Keeper_context_store.get_keeper ~keeper keeper_context in
      let cmds =
        (if refresh_roster then
           [
             Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keepers_roster };
             Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_dashboard_shell };
           ]
         else [])
        @ [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_turns } ]
        @ (if ks_cur.checkpoints_auth_denied then []
           else
             [
               Cmd.Http_get
                 { epoch = m.epoch; req = Cmd.Get_keeper_checkpoints { keeper } };
             ])
        @ [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_keeper_context_turn_records
                    { keeper; limit = Some 50; turn_ref = None };
              };
          ]
      in
      (next, cmds)

let purge ~now ~keeper result (m : Model.t) =
  let matches_purge = Nav.equal_inline_action_kind (Nav.Keeper_purge_confirm { keeper }) in
  let matches (modal : Model.inline_modal_state) =
    modal.submitting && matches_purge modal.kind
  in
  match result with
  | Error err ->
      let context = Say.make ~ko:("Keeper 삭제: @" ^ keeper) ~en:("Purge Keeper: @" ^ keeper) in
      fail ~now ~keeper ~context matches err m
  | Ok () ->
      let close_modal = Option.exists matches m.inline_modal in
      let viewing_purged_keeper =
        Nav.equal_workspace m.nav.workspace Nav.Keepers
        && Option.is_none (Model.active_inspector m)
        &&
        match Model.selected_keeper_name m with
        | Some name -> String.equal name keeper
        | None -> false
      in
      let nav0 =
        if viewing_purged_keeper then
          {
            m.nav with
            zoomed = false;
            pre_zoom_pane_index = None;
            pane_index = 0;
            keeper_detail_scroll_offset = 0;
            filter_focused = false;
          }
        else m.nav
      in
      let drafts =
        if viewing_purged_keeper then Drafts.set_focus false m.drafts
        else m.drafts
      in
      let nav =
        if not close_modal then nav0
        else
          match nav0.overlay with
          | Some (Nav.Inline_action k) when matches_purge k ->
              { nav0 with overlay = nav0.return_overlay; return_overlay = None }
          | Some
              ( Nav.Inline_action _
              | Nav.Palette
              | Nav.Account
              | Nav.Settings _
              | Nav.Incidents
              | Nav.Queue_context _
              | Nav.Ask_answer
              | Nav.Help
              | Nav.System_gate _ )
          | None ->
              nav0
      in
      let inline_modal = if close_modal then None else m.inline_modal in
      let next =
        { m with nav; drafts; inline_modal }
        |> Model.with_toast ~now ~level:Model.Toast_success
             (Say.make ~ko:("Keeper 영구 삭제 요청 완료: @" ^ keeper)
                ~en:("Keeper purge accepted: @" ^ keeper))
      in
      (next, [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keepers_roster } ])
