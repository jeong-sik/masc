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

let controls ~lang ~session ~width title =
  let model = Model.initial ~auth_session:session ~cols:width ~rows:32 ~lang () in
  let runtime = Runtime_addons_store.apply_lane_addon_asks ~observed_at:Clock.Mono.zero
      [pending title] model.runtime in
  let candidates = Keymap.footer_hints ~scope_chain:[Keymap.Unfocused_nav; Keymap.Global]
      ~max_width:width ~lang in
  Footer_controls.fit ~model:{ model with runtime } ~compact:false ~width
    ~notice_gap:2 ~pair_gap:2 ~max_pairs:(List.length candidates) candidates

let test_notice_fits () =
  let title = String.concat " " (List.init 40 (fun _ -> "위키 변경")) in
  let actions plan =
    List.map (fun (entry : Keymap.footer_hint) -> entry.action) plan.Footer_controls.hints in
  List.iter (fun lang ->
    for width = 100 to 139 do
      let choose = controls ~width ~lang ~session:Rbac.admin_session in
      let short = choose "A" and long = choose title in
      Alcotest.(check bool) "the question remains available alongside actions" true
        (Option.is_some long.notice && long.hints <> []);
      Alcotest.(check bool) "a long title cannot displace an available action" true
        (List.equal Keymap.equal_action (actions short) (actions long))
    done;
    let hidden = controls ~width:110 ~lang ~session:Rbac.worker_session title in
    Alcotest.(check bool) "a member has no operator question" true
      (Option.is_none hidden.notice))
    [Say.Lang_ko; Say.Lang_en]
