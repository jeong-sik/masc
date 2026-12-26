open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_screens_core
open Masc_tui_store
open Masc_tui_term
open Masc_tui_ui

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

(* Measure the space allocated to controls in the real frame without
   depending on any particular translation, shortcut label or palette. *)
let widths ~cols ~lang ~auth_session title =
  let rows = 32 in
  let model = Model.initial ~auth_session ~cols ~rows ~lang () in
  let runtime = Runtime_addons_store.apply_lane_addon_asks ~observed_at:Clock.Mono.zero
      [pending title] model.runtime in
  let model = { model with runtime } in
  let grid = Cell_grid.create ~cols ~rows in
  let noop _ _ = () in
  ignore (Chrome.render_frame ~model ~cache:(Card.Cache.create ())
            ~render_body:noop ~render_overlay:noop grid);
  let y = (Chrome.compute_layout ~model ~cols ~rows).footer.y in
  let theme = Theme.of_preset model.theme_preset in
  let occupied style =
    let rec loop x cells =
      if x = cols then cells
      else
        let hit = Style.equal (Cell_grid.get grid ~x ~y).style style in
        loop (x + 1) (if hit then cells + 1 else cells)
    in
    loop 0 0
  in
  occupied (Typography.keycap theme), occupied (Typography.ai ~bold:true theme)

let test_notice_fits () =
  let title = String.concat " " (List.init 40 (fun _ -> "위키 변경")) in
  List.iter (fun lang ->
    let view = widths ~auth_session:Rbac.admin_session ~lang in
    for cols = 100 to 139 do
      let baseline, _ = view ~cols "A" in
      let keys, notice = view ~cols title in
      Alcotest.(check bool) "both notice and controls fit" true (keys > 0 && notice > 0);
      Alcotest.(check int) "a long title cannot displace controls" baseline keys
    done;
    let _, narrow = view ~cols:100 title and _, wide = view ~cols:200 title in
    Alcotest.(check bool) "spare space expands the notice" true (wide > narrow);
    let _, hidden = widths ~cols:110 ~lang ~auth_session:Rbac.worker_session title in
    Alcotest.(check int) "a worker sees no cached study notice" 0 hidden)
    [Say.Lang_ko; Say.Lang_en]
