open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_screens_core
open Masc_tui_store
open Masc_tui_keymap

let pending title : Wire_lane_addons.lane_addon_ask_row =
  { declaration_id = "course"; ask_id = "chapter"; title; asked_at = 1.;
    context = None; asked_for = None;
    study = Some { instance_id = "reader"; questions_lane = "questions";
                   review_lane = "review"; measures_lane = "totals" };
    questions =
      [{ question_id = "q"; header = "Changes"; prompt = "What changed?";
         mode = Wire_approvals.Ask_single; allow_free_text = true;
         free_text_hint = None; choices = [] }];
    resolution = Wire_approvals.Ask_open }

let with_question ~lang ~session ~width title =
  let model = Model.initial ~auth_session:session ~cols:width ~rows:32 ~lang () in
  let runtime = Runtime_addons_store.apply_lane_addon_asks ~observed_at:Clock.Mono.zero
      [pending title] model.runtime in
  { model with runtime }

let controls (model : Model.t) =
  let width = model.viewport.cols in
  let compact = Model.equal_breakpoint model.breakpoint Model.Compact in
  let gap = if compact then 1 else 2 in
  let candidates = Keymap.footer_hints ~scope_chain:(Pane_focus.focus_scope_chain model)
      ~max_width:width ~lang:model.lang in
  Footer_controls.fit ~model ~compact ~width ~notice_gap:gap ~pair_gap:gap ~max_pairs:6 candidates

let test_compact_answer ~lang title =
  let start = with_question ~lang ~session:Rbac.admin_session ~width:80 title in
  let plan = controls start in
  Alcotest.(check bool) "the compact footer offers the waiting quiz and workspace actions" true
    (Model.equal_breakpoint start.breakpoint Model.Compact && Option.is_some plan.notice
     && plan.hints <> []);
  let press key m =
    let next, commands = Update.step ~now:Clock.Mono.zero m
        (Msg.Key_event { key; mods = Keymap.Input.no_mods }) in
    Alcotest.(check bool) "opening and editing a draft do not send it" true (Cmd.flatten commands = []);
    next
  in
  let modal (model : Model.t) =
    match model.ask_modal with Some draft -> draft | None -> Alcotest.fail "no question open"
  in
  let open_ = press (Keymap.Input.Function 7) start in
  Alcotest.(check bool) "the shortcut opens this quiz and removes the notice" true
    ((modal open_).opens_study && Option.is_none (controls open_).notice
     && not (Ask_modal_draft.escape_discards_draft (modal open_)));
  let writing = open_ |> press (Keymap.Input.Char "i") |> press (Keymap.Input.Char "x")
      |> press (Keymap.Input.Function 9) in
  Alcotest.(check bool) "an editor owns the keyboard and Esc only ends editing" true
    ((modal writing).editing_free_text && not (Ask_modal_draft.escape_discards_draft (modal writing)));
  let choices = press Keymap.Input.Escape writing in
  Alcotest.(check bool) "the second Esc would discard the answer" true
    (Ask_modal_draft.escape_discards_draft (modal choices)
     && Ask_modal_draft.ask_modal_build_answers (modal choices) = Ok ["q", Wire_approvals.Ask_wrote "x"]);
  let closed = press Keymap.Input.Escape choices in
  Alcotest.(check bool) "closing removes the draft and restores the question notice" true
    (Option.is_none closed.ask_modal && Option.is_some (controls closed).notice)

let test_notice_fits () =
  let title = String.concat " " (List.init 40 (fun _ -> "위키 변경")) in
  let actions plan =
    List.map (fun (entry : Keymap.footer_hint) -> entry.action) plan.Footer_controls.hints in
  List.iter (fun lang ->
    test_compact_answer ~lang title;
    for width = 100 to 139 do
      let choose title = controls (with_question ~width ~lang ~session:Rbac.admin_session title) in
      let short = choose "A" and long = choose title in
      Alcotest.(check bool) "the question remains available alongside actions" true
        (Option.is_some long.notice && long.hints <> []);
      Alcotest.(check bool) "a long title cannot displace an available action" true
        (List.equal Keymap.equal_action (actions short) (actions long))
    done;
    let hidden = controls (with_question ~width:110 ~lang ~session:Rbac.worker_session title) in
    Alcotest.(check bool) "a member has no operator question" true
      (Option.is_none hidden.notice))
    [Say.Lang_ko; Say.Lang_en]
