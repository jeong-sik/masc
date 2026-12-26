open Masc_tui_core

let show view (m : Model.t) =
  let runtime = Runtime_addons_store.set_view view m.runtime in
  let pane_index = match view with
    | Browser | Logs _ -> 1
    | Installations | History | Catalog -> 0
  in
  let nav = { m.nav with pane_index; zoomed = false; pre_zoom_pane_index = None } in
  let next = Nav_clamp.clamp_for_pane { m with runtime; nav } in
  next, View_fetches.fetches_for_current_view next

let toggle view (m : Model.t) =
  show (if m.runtime.addon_view = view then Runtime_state.Installations else view) m

let logs ~now (m : Model.t) =
  match m.runtime.addon_view with
  | Catalog | Browser -> m, []
  | Logs _ -> show (Runtime_state.without_logs m.runtime.addon_view) m
  | Installations | History ->
      match Rbac.decide m.auth_session Rbac.Admin_only with
      | Rbac.Denied reason ->
          Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, []
      | Rbac.Allowed ->
          match Runtime_addon_rows.log_target m.runtime with
          | Some _ ->
              let list = if m.runtime.addon_view = History then `History else `Current in
              show (Logs list) m
          | None ->
              Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:"로그를 볼 설치나 실행을 고르세요" ~en:"Choose an installation or run to read logs") m, []
