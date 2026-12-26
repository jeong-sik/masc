open Masc_tui_core
open Masc_tui_ui
open Masc_tui_store

let draw_in grid ~inner ~theme ~(model : Model.t) subject =
  if not (Rect.is_empty inner) then
    Work_dive_panes.raw_json subject
    |> Ops_common.scrub_json_secrets
    |> Json_tree.flatten ~max_depth:Work_dive_content.raw_json_depth ~redact_secrets:true
    |> Json_tree.draw grid
         ~rect:(Card.pad_inner ~pad_x:(Ops_common.pad_x_for ~model inner) inner)
         ~theme ~scroll:model.nav.json_scroll_offset
    |> ignore

let has_focus model =
  Pane_focus.body_has_focus model
  &&
  match Pane_layout.focused_dive_pane model with
  | Some (Raw_json _) -> true
  | Some
      ( Goal_tasks _ | Goal_verifications _ | Task_description _
      | Task_verification _ | Verification_card _ )
  | None ->
      false

(* The hint keeps only its keys on a card narrower than this. *)
let full_hint_min_width = 44

let draw grid ~(rect : Rect.t) ~theme ~(model : Model.t) ~cache subject =
  let inner =
    Card.draw ~cache grid ~rect ~theme
      {
        (Card.default_spec
           ~title:
             (Ops_common.say model ~ko:"구조화 JSON 트리 [Space]"
                ~en:"Structured Json_tree [Space]"))
        with
        footer_hint =
          Some
            (if rect.w >= full_hint_min_width then
               Ops_common.say model ~ko:"[↑↓] 스크롤 · [Tab] 본문 · [Space] 숨김"
                 ~en:"[↑↓] Scroll · [Tab] Main · [Space] Hide"
             else "[↑↓] · [Tab] · [Space]");
        elevated = false;
        focused = has_focus model;
      }
  in
  draw_in grid ~inner ~theme ~model subject
