(* Capture the production Work inbox in isolation. No tools or answers run. *)
open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_term
open Masc_tui_screens_core
open Masc_tui_screens_ops

let cols = 190
let rows = 48
let keeper = "sample"
let at = Clock.Mono.of_ns 1_000_000_000L
let output = Sys.argv.(2)
let redaction = Masc.Keeper_secret_redaction.snapshot ~base_path:output ~keeper_name:keeper
let mask = Masc.Keeper_secret_redaction.redact_approval_text redaction

let write_data body =
  Out_channel.with_open_bin (Filename.concat output "shown.json") (fun oc ->
      Yojson.Safe.to_channel oc body)

let approval work =
  let tool = "Execute" in
  let command =
    "kubectl -n sk-prod get pod web-0; curl -H 'Cookie: sid=fake7secret9' "
    ^ "-H 'X-Api-Key: abc' -u demo:pretendPass https://example.test/api/v2"
  in
  let input = `Assoc [ "command", `String command ] in
  let module Policy = Masc.Keeper_tool_approval_policy in
  let args_preview = Policy.printed_input ~redact_text:mask input in
  let question = mask (Policy.question_for ~redact_text:mask ~tool_name:tool ~input) in
  let row : Wire_approvals.held_tool_approval =
    { approval_id = "approval-1"; tool_call_id = "call-1"; keeper; tool; args_preview;
      question; because = Some "Example only"; asked_at = 90.; timeout_sec = Some 300.;
      viewer_can_answer = true }
  in
  write_data (`Assoc ["args", `String args_preview; "question", `String question]);
  Work_store.apply_tool_approvals ~observed_at:at [row] work

let ask work =
  let text =
    "Authorization: Bearer fake7secret9 로 /api/v2/accounts/me 를 부르면 403 이 나와요. "
    ^ "X-Api-Key: abc 와 curl -u demo:pretendPass 를 확인할까요?"
  in
  let prompt = Masc.Keeper_secret_redaction.redact_prose redaction text in
  let choice choice_id label : Wire_approvals.ask_choice =
    { choice_id; label; description = None }
  in
  let row : Wire_approvals.ask_row =
    { ask_id = "ask-1"; keeper; asked_at = 99.; context = None;
      questions = [{ question_id = "q1"; header = "Example"; prompt;
                     mode = Wire_approvals.Ask_single; allow_free_text = false;
                     free_text_hint = None; choices = [choice "yes" "확인"; choice "no" "취소"] }];
      resolution = Wire_approvals.Ask_open; viewer_can_answer = true }
  in
  write_data (`Assoc ["prompt", `String prompt]);
  Work_store.apply_asks ~observed_at:at [row] work

let grid_text grid =
  Out_channel.with_open_bin (Filename.concat output "grid.txt") (fun oc ->
      for y = 0 to rows - 1 do
        for x = 0 to cols - 1 do
          match (Cell_grid.get grid ~x ~y).glyph with
          | Empty -> output_char oc ' '
          | Ascii c -> output_char oc c
          | Braille n -> output_string oc (Cell_grid.braille_utf8 n)
          | Utf8 s -> output_string oc s
          | Continuation -> ()
        done;
        output_char oc '\n'
      done)

let () =
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang:Say.Lang_ko
            ~wall_unix:100. () in
  let populate = match Sys.argv.(1) with
    | "approval" -> approval
    | "question" -> ask
    | _ -> invalid_arg "expected approval or question" in
  let work = populate (Work_store.set_tab Nav.Work_inbox m.work) in
  let model = Model.rebuild_attention { m with nav = {m.nav with workspace = Nav.Work}; work } in
  let p = Presenter.create ~cols ~rows ~capabilities:Presenter.default_capabilities in
  let cache = Masc_tui_ui.Card.Cache.create () in
  let grid = Presenter.back_grid p in
  let cursor = Chrome.render_frame ~model ~cache
      ~render_body:(fun rect grid -> Screen_work.render ~model ~cache ~rect grid)
      ~render_overlay:(fun rect grid -> Overlays.render ~model ~cache ~rect grid)
      grid in
  grid_text grid;
  ignore (Presenter.present_back p ~cursor ~write:print_string);
  flush stdout
