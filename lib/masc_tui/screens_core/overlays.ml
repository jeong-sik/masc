open Masc_tui_core
open Masc_tui_store

(* ---------- Public Overlay Dispatcher (Exhaustive on Nav.overlay) ---------- *)

let render ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  match model.nav.overlay with
  | None -> ()
  | Some overlay ->
      if Rect.is_empty rect then ()
      else
        let theme = Theme.of_preset model.theme_preset in
        match overlay with
        | Nav.Palette ->
            Overlay_palette.render_palette grid ~cache ~rect ~theme ~model
        | Nav.Account -> Overlay_account.render grid ~cache ~rect ~theme ~model
        | Nav.Settings active_tab ->
            Overlay_settings.render_settings grid ~cache ~rect ~theme ~model
              ~active_tab
        | Nav.Incidents ->
            Overlay_incidents.render_incidents_drawer grid ~cache ~rect ~theme
              ~model
        | Nav.Queue_context active_tab ->
            Overlay_queue_context.render_queue_context_drawer grid ~cache ~rect
              ~theme ~model ~active_tab
        | Nav.Inline_action kind ->
            Overlay_inline_action.render_inline_action_modal grid ~cache ~rect
              ~theme ~model ~kind
        | Nav.Ask_answer ->
            Overlay_ask_answer.render_ask_answer_modal grid ~cache ~rect ~theme
              ~model
        | Nav.Help ->
            Overlay_help.render_help_overlay grid ~cache ~rect ~theme ~model
        | Nav.System_gate gate ->
            Overlay_system_gate.render_system_gate grid ~cache ~rect ~theme
              ~model ~gate
