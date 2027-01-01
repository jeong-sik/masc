open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let now = Clock.Mono.of_ns 1_000_000_000L

let key (model : Model.t) key =
  Update.step ~now model (Msg.Key_event { key; mods = Keymap.Input.no_mods })

let receive (model : Model.t) reply =
  Update.step ~now model (Msg.Http_reply { epoch = model.epoch; reply })

let notice (model : Model.t) event =
  Update.step ~now model
    (Msg.Sse_event { epoch = model.epoch; event =
      Msg.Sse_observer_delivery { cursor = None; decoded = Wire_observer.Event event } })

let questions_changed m =
  notice m (Wire_observer.Observation_changed { topic = `Installation_asks; scope = `Workspace })

let grade_changed m =
  notice m (Wire_observer.Dataset_changed { dataset = `Lane_addons; keeper = None })

let posted commands =
  List.exists (function Cmd.Http_post _ -> true | _ -> false) commands

let study_reads commands =
  List.filter_map (function
    | Cmd.Http_get { req = Cmd.Get_study request; _ } -> Some request
    | _ -> None) commands

let request commands =
  match study_reads commands with
  | [] -> Alcotest.fail "missing study read"
  | [request] -> request
  | _ :: _ :: _ -> Alcotest.fail "duplicate study reads"

let shown model =
  Option.fold ~none:None
    ~some:(fun (p : Study_session.position) -> Some p.card.item_id)
    (Study_session.current model.Model.runtime.study_session)

let session ?(auth_session = Rbac.admin_session) workspace =
  let m = Model.initial ~auth_session ~cols:112 ~rows:32 () in
  { m with nav = { m.nav with workspace } }

let presentation : Wire_lane_addons.study =
  { instance_id = "worker-7"; questions_lane = "questions";
    review_lane = "missed"; measures_lane = "totals"; sessions_lane = "sessions" }

let ask : Wire_lane_addons.lane_addon_ask_row =
  { declaration_id = "learning"; ask_id = "round"; title = "Course"; asked_at = 1.;
    context = None; study_notes = []; asked_for = None; study = Some (Wire_lane_addons.Serving presentation);
    questions =
      [{ question_id = "q"; header = "h"; prompt = "What changed?";
         mode = Wire_approvals.Ask_single; allow_free_text = false; free_text_hint = None;
         choices = [{ choice_id = "a"; label = "one"; description = None };
                    { choice_id = "b"; label = "two"; description = None }] }];
    resolution = Wire_approvals.Ask_open }

let with_ask ?(row = ask) m =
  fst (receive m (Msg.Reply_lane_addon_asks (Ok [row])))

let opened ?row m =
  let model, commands = key (with_ask ?row m) (Keymap.Input.Function 7) in
  Alcotest.(check bool) "opening does not answer or read the keys" true
    (not (posted commands) && study_reads commands = []);
  model

let submitted ?row () =
  let model = opened ?row (session Nav.Knowledge) in
  let picked, _ = key model (Keymap.Input.Char "b") in
  let next, commands = key picked Keymap.Input.Enter in
  Alcotest.(check bool) "answer goes to the declaration, with its chosen id" true
    (List.exists (function
      | Cmd.Http_post { req = Cmd.Post_lane_addon_ask_answer
           { declaration_id = "learning"; ask_id = "round";
             answers = ["q", Wire_approvals.Ask_chose ["b"]] }; _ } -> true
      | _ -> false) commands);
  next

let receipt ?(declaration_id = "learning") ?(ask_id = "round") ?(result = Ok None) model =
  receive model (Msg.Reply_lane_addon_ask_answer { declaration_id; ask_id; result })

let card item_id verdict : Wire_study.card =
  { item_id; observed_at = 1.; judgment_id = None;
    topic = "Wiki"; prompt = "What changed?"; choices = ["one"; "two"];
    response = Some ["two"]; expected = Wire_study.Choices ["one"]; verdict;
    sources = [{ source_id = "wiki"; pin = "demo@1"; quote = "one" }];
    grading_problem = None; rationale = None; explanation = None; study_note = None }

let report review : Wire_study.report =
  { round = [card "current" Incorrect]; review; measures =
      Some { score = { n = 2; d = 3 }; participation = { n = 3; d = 4 };
             recovery = { n = 1; d = 2 } } }

let answer model (read : Wire_study.request) reply =
  receive model (Msg.Reply_study { generation = read.generation; result = Ok reply })
