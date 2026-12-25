open Masc_tui_core
open Masc_tui_protocol

let window_is_open ~now ~window_s armed_at =
  let elapsed = Clock.Mono.seconds_since now ~since:armed_at in
  elapsed >= 0.0 && elapsed < window_s

let quit_arm_window_s = 2.5

let quit_is_armed ~now (m : Model.t) =
  match m.quit_armed_at with
  | Some armed_at -> window_is_open ~now ~window_s:quit_arm_window_s armed_at
  | None -> false

let quit_arm_toast_message =
  Say.make ~ko:"한 번 더 Ctrl+Q를 누르면 종료합니다"
    ~en:"Press Ctrl+Q again to quit"

let disarm_quit m =
  match m.Model.quit_armed_at with
  | None -> m
  | Some _ ->
      let toast =
        match m.Model.toast with
        | Some t -> (
            match t.Model.tag with
            | Model.Toast_quit_arm -> None
            | Model.Toast_generic | Model.Toast_keeper_stop_arm -> m.Model.toast)
        | None -> None
      in
      { m with Model.quit_armed_at = None; toast }

let keeper_stop_arm_window_s = 2.5

let keeper_stop_is_armed ~now (m : Model.t) =
  match m.keeper_stop_armed with
  | Some (_, armed_at) ->
      window_is_open ~now ~window_s:keeper_stop_arm_window_s armed_at
  | None -> false

let unbind_arm_window_s = keeper_stop_arm_window_s

let equal_unbind_target a b =
  match (a, b) with
  | Model.Unbind_oauth_provider x, Model.Unbind_oauth_provider y ->
      String.equal x.keeper y.keeper && String.equal x.provider y.provider
      && String.equal x.account y.account
  | Model.Unbind_connector_target x, Model.Unbind_connector_target y ->
      String.equal x.connector y.connector
      && Wire_connectors.equal_binding_target x.target y.target
      && String.equal x.keeper_name y.keeper_name
  | Model.Unbind_oauth_provider _, Model.Unbind_connector_target _
  | Model.Unbind_connector_target _, Model.Unbind_oauth_provider _ ->
      false

let unbind_is_armed ~now target m =
  match m.Model.unbind_armed with
  | Some (armed, armed_at) when equal_unbind_target armed target ->
      window_is_open ~now ~window_s:unbind_arm_window_s armed_at
  | Some _ | None -> false

let keeper_stop_arm_toast_message ~name =
  Say.make
    ~ko:
      (Printf.sprintf
         "한 번 더 [D]를 누르면 '%s'을(를) 중지(오프라인)합니다 (Esc 취소)"
         name)
    ~en:
      (Printf.sprintf "Press [D] again to stop '%s' (Esc to cancel)" name)

let disarm_keeper_stop m =
  match m.Model.keeper_stop_armed with
  | None -> m
  | Some _ ->
      let toast =
        match m.Model.toast with
        | Some t -> (
            match t.Model.tag with
            | Model.Toast_keeper_stop_arm -> None
            | Model.Toast_generic | Model.Toast_quit_arm -> m.Model.toast)
        | None -> None
      in
      { m with Model.keeper_stop_armed = None; toast }
