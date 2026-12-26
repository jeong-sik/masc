open Masc_tui_core

let show view (m : Model.t) =
  let runtime = Runtime_addons_store.set_view view m.runtime in
  let pane_index = match view with
    | Browser | Logs -> 1
    | Installations | History | Catalog -> 0
  in
  let nav = { m.nav with pane_index; zoomed = false; pre_zoom_pane_index = None } in
  let next = Nav_clamp.clamp_for_pane { m with runtime; nav } in
  next, View_fetches.fetches_for_current_view next

let toggle view (m : Model.t) =
  show (if m.runtime.addon_view = view then Runtime_state.Installations else view) m

let logs ~now (m : Model.t) =
  match m.runtime.addon_view with
  | History | Catalog | Browser -> m, []
  | Logs -> show Installations m
  | Installations ->
      match Rbac.decide m.auth_session Rbac.Admin_only with
      | Rbac.Denied reason ->
          Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, []
      | Rbac.Allowed ->
          match Runtime_addon_rows.target m.runtime with
          | Some _ -> show Logs m
          | None ->
              Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:"로그를 볼 설치를 고르세요" ~en:"Choose an installation to read its logs") m, []
