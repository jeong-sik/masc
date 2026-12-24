open Masc_tui_core
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let json_of_goal (g : Wire_goals.goal) : Yojson.Safe.t =
  let opt_s = function Some s -> `String s | None -> `Null in
  let crit =
    match g.criterion_verdict with
    | Wire_goals.Criterion_pending -> `String "pending"
    | Wire_goals.Criterion_valid -> `String "valid"
    | Wire_goals.Criterion_invalid r -> `Assoc [ ("invalid", `String r) ]
    | Wire_goals.Criterion_unavailable r -> `Assoc [ ("unavailable", `String r) ]
  in
  `Assoc
    [
      ("id", `String g.id);
      ("title", `String g.title);
      ("phase", `String (Wire_goals.goal_phase_to_string g.phase));
      ("priority", `Int g.priority);
      ("due_date", opt_s g.due_date);
      ("measure", `String g.measure);
      ("procedure", `String g.procedure);
      ("criterion_revision", opt_s g.criterion_revision);
      ("criterion_verdict", crit);
      ("last_review_note", opt_s g.last_review_note);
    ]

let json_of_task (tk : Wire_tasks.task) : Yojson.Safe.t =
  let opt_s = function Some s -> `String s | None -> `Null in
  let st_json =
    match tk.status with
    | Wire_tasks.Todo -> `Assoc [ ("state", `String "Todo") ]
    | Wire_tasks.Claimed { assignee; claimed_at } ->
        `Assoc
          [
            ("state", `String "Claimed");
            ("assignee", `String assignee);
            ("claimed_at", `String claimed_at);
          ]
    | Wire_tasks.InProgress { assignee; started_at } ->
        `Assoc
          [
            ("state", `String "InProgress");
            ("assignee", `String assignee);
            ("started_at", `String started_at);
          ]
    | Wire_tasks.AwaitingVerification
        { assignee; started_at; submitted_at; verification_id } ->
        `Assoc
          [
            ("state", `String "AwaitingVerification");
            ("assignee", `String assignee);
            ("started_at", `String started_at);
            ("submitted_at", `String submitted_at);
            ("verification_id", `String verification_id);
          ]
    | Wire_tasks.Done { assignee; completed_at; notes } ->
        `Assoc
          [
            ("state", `String "Done");
            ("assignee", `String assignee);
            ("completed_at", `String completed_at);
            ("notes", opt_s notes);
          ]
    | Wire_tasks.Cancelled { cancelled_by; cancelled_at; reason } ->
        `Assoc
          [
            ("state", `String "Cancelled");
            ("cancelled_by", `String cancelled_by);
            ("cancelled_at", `String cancelled_at);
            ("reason", opt_s reason);
          ]
  in
  let gl_json =
    match tk.goal_link with
    | Wire_tasks.Unlinked -> `Null
    | Wire_tasks.Linked gid -> `String gid
  in
  `Assoc
    [
      ("id", `String tk.id);
      ("title", `String tk.title);
      ("priority", `Int tk.priority);
      ("goal_id", gl_json);
      ("status", st_json);
      ("description", opt_s tk.description);
    ]

let split_dive_with_json ~(model : Model.t) (rect : Rect.t) =
  let bp = Ops_common.layout_bp model in
  if model.infra.show_raw_json && rect.w >= 88 then
    let ratio =
      Sidebar_layout.effective_split_ratio_for_width ~total_w:rect.w ~base:0.58 model
    in
    match Layout.split_h_bp bp rect [ Layout.Ratio ratio; Layout.Flex 1 ] with
    | [ l; r ] -> (l, r)
    | _ -> (rect, Rect.empty)
  else if model.infra.show_raw_json then (Rect.empty, rect)
  else (rect, Rect.empty)

let render_opt_in_json_tree grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~cache json =
  let spec : Card.spec =
    {
      (Card.default_spec
         ~title:
           (Ops_common.say model ~ko:"구조화 JSON 트리 [Space]"
              ~en:"Structured Json_tree [Space]"))
      with
      footer_hint =
        Some
          (if rect.w >= 44 then
             Ops_common.say model ~ko:"[↑↓] 스크롤 · [Tab] 본문 · [Space] 숨김"
               ~en:"[↑↓] Scroll · [Tab] Main · [Space] Hide"
           else "[↑↓] · [Tab] · [Space]");
      elevated = false;
      focused =
        (match Pane_layout.dive_work_json_pane_index model with
        | Some idx -> Pane_focus.pane_focused model idx
        | None -> false);
    }
  in
  let inner = Card.draw ~cache grid ~rect ~theme spec in
  if not (Rect.is_empty inner) then begin
    let pad_x = Ops_common.pad_x_for ~model inner in
    let content = Card.pad_inner ~pad_x inner in
    let scrubbed = Ops_common.scrub_json_secrets json in
    let lines = Json_tree.flatten ~max_depth:4 ~redact_secrets:true scrubbed in
    ignore
      (Json_tree.draw grid ~rect:content ~theme
         ~scroll:model.nav.json_scroll_offset lines)
  end
