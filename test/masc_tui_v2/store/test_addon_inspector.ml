open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let now = Clock.Mono.of_ns 1_000_000_000L

let initial session =
  let m = Model.initial ~auth_session:session ~cols:140 ~rows:40 () in
  { m with nav = { m.nav with workspace = Nav.Runtime; pane_index = 0; sidebar_focused = false };
           runtime = Runtime_state.set_tab Nav.Runtime_addons_browser m.runtime }

let reply (m : Model.t) reply =
  Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply })

let press m text =
  let key : Keymap.Input.key_event =
    { key = Char text; mods = { ctrl = false; alt = false; shift = false } }
  in
  Update.step ~now m (Msg.Key_event key)

let has (m : Model.t) req commands =
  List.mem (Cmd.Http_get { epoch = m.epoch; req }) commands

let declaration id instance_id : Wire_lane_addons.addon_declaration =
  { id; title = "Same package"; source_path = id ^ ".toml"; enabled = Option.is_some instance_id;
    source_revision = "source-" ^ id; desired_revision = "desired-" ^ id;
    applied_revision = Option.map (fun _ -> "desired-" ^ id) instance_id;
    instance_id; application_kind = (if Option.is_some instance_id then Applied else Inactive);
    application_messages = []; advertises_page = false; ui_category = None }

let active = declaration "a & b" (Some "current")
let disabled = declaration "package" None
let target = Wire_addon_impact.target active

let worker instance_id config_declaration_id runtime_presence : Wire_lane_addons.addon_instance =
  { instance_id; config_declaration_id; runtime_presence;
    addon_id = "package"; title = "Same package"; revision = "1.2";
    phase = (match runtime_presence with Addon_live -> Addon_attached | Addon_retained -> Addon_detached);
    execution_kind = None; resolved_image = None; observation_seq = 1; rows_count = 0;
    observation_pending = false; visibility_kind = None; visibility_keeper = None;
    host_cycles = None; host_waiting_count = 0; host_issue_kind = None; action_selector = Masc_tui_core.Nav.No_action_schema }

let current = worker "current" (Some active.id) Addon_live
let previous = worker "older" (Some active.id) Addon_retained
let manual = worker "manual" None Addon_live

let inventory declarations : Wire_lane_addons.lane_addons_snapshot =
  { configuration_complete = true; declarations; instances = [previous; manual; current]; issues = [] }

let load m declarations = reply m (Reply_lane_addons (Ok (inventory declarations)))

let picked (m : Model.t) =
  Option.map (fun (r : Wire_lane_addons.addon_instance) -> r.instance_id)
    (Runtime_addons_store.selected_addon_instance m.runtime)

let test_inventory () =
  let start = initial Rbac.admin_session in
  let reqs = View_fetches.fetches_for_current_view ~force:true start in
  Alcotest.(check bool) "only current inventory on entry" true
    (has start Get_lane_addons reqs && not (has start Get_addon_history reqs)
     && not (has start Get_browser_lane reqs));
  let loaded, cmds = load start [active; disabled] in
  Alcotest.(check bool) "read the selected declaration" true (has loaded (Get_addon_impact target) cmds);
  let waiting = { loaded with runtime = { loaded.runtime with addon_detail = None } } in
  let read = Cmd.Http_get { epoch = loaded.epoch; req = Get_addon_impact target } in
  let reserved, sent = Addon_inspector_reads.follow ~now waiting [read] in
  Alcotest.(check bool) "an impact read already in the queue is sent once" true (sent = [read]);
  let _, repeated = Addon_inspector_reads.follow ~now reserved [] in
  Alcotest.(check bool) "the queued read reserves the selected installation" false
    (has reserved (Get_addon_impact target) repeated);
  Alcotest.(check (option string)) "pair by instance and owner" (Some "current") (picked loaded);
  let reordered, _ = load loaded [disabled; active] in
  Alcotest.(check (option string)) "keep the selection across reorder" (Some "current") (picked reordered);
  let off, cmds = press reordered "k" in
  Alcotest.(check bool) "inspect a disabled installation" true
    (has off (Get_addon_impact (Wire_addon_impact.target disabled)) cmds);
  Alcotest.(check (option string)) "an inactive declaration has no action target" None (picked off);
  let _, observation = press off "D" in
  Alcotest.(check bool) "do not broaden an absent worker to a workspace read" false
    (has off (Get_lane_addon_slice {run_id = None; instance_id = None; lane_id = None}) observation);
  let unmatched, _ = press loaded "j" |> fun (off, _) -> press off "j" in
  Alcotest.(check (option string)) "manual run is still selectable" (Some "manual") (picked unmatched);
  Alcotest.(check bool) "a matching package name does not assign an owner" true
    (Option.is_none (Runtime_addon_rows.declaration unmatched.runtime));
  let changed, _ = load loaded [{active with applied_revision = Some "old"}] in
  Alcotest.(check (option string)) "an old revision cannot receive the current action" None (picked changed);
  let gone, _ = load loaded [disabled] in
  Alcotest.(check bool) "no neighbouring action target after removal" true
    (Option.is_none (Runtime_addon_rows.selected gone.runtime))

let test_history_and_browser () =
  let loaded, _ = load (initial Rbac.admin_session) [active; disabled] in
  let history, cmds = press loaded "H" in
  Alcotest.(check bool) "history is an explicit full read" true (has history Get_addon_history cmds);
  let history, _ = reply history (Reply_addon_history (Ok (inventory [active]))) in
  Alcotest.(check (option string)) "past runs are not action targets" None (picked history);
  let logs, cmds = press history "L" in
  let source = Wire_addon_impact.Owned { owner = active.id; instance_id = previous.instance_id } in
  Alcotest.(check bool) "past run requests the recorded owner's journal" true
    (has logs (Get_addon_logs source) cmds && String.equal (Wire_addon_impact.log_id source) active.id);
  let history, _ = press logs "L" in
  let _, slice = press history "D" in
  Alcotest.(check bool) "inspect the recorded worker, not the replacement" true
    (has history (Get_lane_addon_slice {run_id = None; instance_id = Some "older"; lane_id = None}) slice);
  let restored, _ = press history "H" in
  let late, _ = reply restored (Reply_addon_history (Ok (inventory []))) in
  Alcotest.(check (option string)) "late history cannot replace the current list" (Some "current") (picked late);
  let catalog, cmds = press late "p" in
  Alcotest.(check bool) "browse packages without touching the browser" true
    (has catalog Get_addon_package_catalog cmds && not (has catalog Get_browser_lane cmds));
  let browser, cmds = press catalog "t" in
  Alcotest.(check bool) "browser inventory is opt-in" true
    (browser.runtime.addon_view = Browser && has browser Get_browser_lane cmds)

let test_list_cursors () =
  let loaded, _ = load (initial Rbac.admin_session) [active; disabled] in
  let second, _ = press loaded "j" in
  let browse, _ = press second "H" in
  let past = worker "next" None Addon_retained in
  let records = { (inventory []) with instances = [previous; past] } in
  let browse, _ = reply browse (Reply_addon_history (Ok records)) in
  let chosen, _ = press browse "j" in
  let changed, _ = load chosen [disabled; active] in
  let back, _ = press changed "H" in
  Alcotest.(check bool) "return to the same installation even when rows moved" true
    (Runtime_addon_rows.declaration back.runtime = Some disabled);
  let again, _ = press back "H" in
  let again, _ = reply again (Reply_addon_history (Ok {records with instances = [past; previous]})) in
  Alcotest.(check bool) "return to the matching history record" true
    (Runtime_addons_store.inspected_instance again.runtime = Some past)

let test_detail () =
  let loaded, _ = load (initial Rbac.admin_session) [active; disabled] in
  let next, _ = press loaded "j" in
  let impact : Wire_addon_impact.t = { complete = true; items = [] } in
  let old_impact = Msg.Reply_addon_impact {target; started_at = now; result = Ok impact} in
  let other, _ = reply next old_impact in
  Alcotest.(check bool) "ignore the previous selection's impact" true
    (other.runtime.addon_detail = next.runtime.addon_detail);
  let edited, cmds = load loaded [{active with source_revision = "changed"}] in
  let newer = { target with source_revision = "changed" } in
  Alcotest.(check bool) "same ID, new revision triggers a new read" true
    (has edited (Get_addon_impact newer) cmds);
  let edited_after, _ = reply edited old_impact in
  Alcotest.(check bool) "ignore earlier source revision" true
    (edited_after.runtime.addon_detail = edited.runtime.addon_detail);
  let current, _ = reply loaded old_impact in
  Alcotest.(check bool) "the matching impact populates its own slot" true
    (match current.runtime.addon_detail with
     | Some (Impact (key, slot)) -> key = target && Observed.to_option slot = Some impact
     | Some (Journal _) | None -> false);
  let journal, cmds = press loaded "L" in
  Alcotest.(check bool) "admin can request logs for this installation" true
    (has journal (Get_addon_logs (Registered target)) cmds);
  let first, _ = press journal "L" in
  let late, _ = reply first
      (Reply_addon_logs { target = Registered target; started_at = now; result = Ok { unreadable_rows = 0; entries = [] } }) in
  Alcotest.(check bool) "a late log cannot overwrite the impact" true
    (late.runtime.addon_detail = first.runtime.addon_detail);
  let manual_view, _ = load (initial Rbac.admin_session) [] in
  let manual_logs, cmds = press manual_view "L" in
  Alcotest.(check bool) "manual workers use instance ID for logs" true
    (has manual_logs (Get_addon_logs (Manual manual.instance_id)) cmds
     && Wire_addon_impact.log_id (Manual manual.instance_id) = manual.instance_id);
  let late, _ = reply manual_logs
      (Reply_addon_logs { target = Registered target; started_at = now;
                          result = Ok { unreadable_rows = 0; entries = [] } }) in
  Alcotest.(check bool) "an owner reply cannot fill manual logs" true
    (late.runtime.addon_detail = manual_logs.runtime.addon_detail);
  let worker_view, _ = load (initial Rbac.worker_session) [active] in
  let denied, cmds = press worker_view "L" in
  Alcotest.(check bool) "non-admin never asks for logs" true
    (denied.runtime.addon_view = Installations && not (has denied (Get_addon_logs (Registered target)) cmds))

let test_display () =
  let open Runtime_addon_detail in
  let start = initial Rbac.admin_session in
  let read = Cmd.read_of_get ~epoch:start.epoch ~now (Get_addon_impact target) in
  let ready = Observed.settle (Observed.answer ~observed_at:now 3) Observed.unreported in
  let pending = Observed.supersede read ready in
  let failure = Observed.failure ~reason:"offline" ~retryable:true ~at:now in
  let failed = Observed.settle (Observed.answer_failed failure) pending in
  Alcotest.(check bool) "only a settled fresh count may be displayed" true
    (display ready = Current 3 && display (Observed.invalidate ready) = Outdated
     && display pending = Checking && display failed = Unavailable "offline"
     && display Observed.unreported = Not_read)

let test_connection_changes () =
  let answer = Msg.Reply_addon_impact
      {target; started_at = now; result = Ok { complete = true; items = [] }} in
  let loaded, _ = load (initial Rbac.admin_session) [active; disabled] in
  let ready, _ = reply loaded answer in
  let confirmation, commands = press ready "x" in
  let slash id = Update.execute_slash ~now ready (Slash.Addon (Slash.Addon_detach id)) in
  let same, cmds = slash current.instance_id in
  Alcotest.(check bool) "slash detach also discards old counts for this worker" true
    (same.runtime.addon_detail = None && has same (Get_addon_impact target) cmds);
  let other, cmds = slash manual.instance_id in
  Alcotest.(check bool) "a different worker does not borrow this installation's connections" false
    (has other (Get_addon_impact target) cmds);
  Alcotest.(check bool) "detach checks the current wiring, even for an unchanged file" true
    (Option.is_some confirmation.inline_modal && has confirmation (Get_addon_impact target) commands
     && match confirmation.runtime.addon_detail with
        | Some (Impact (held, slot)) -> held = target && Observed.is_loading slot
        | Some (Journal _) | None -> false);
  let notice (m : Model.t) event =
    Update.step ~now m (Msg.Sse_event {epoch = m.epoch; event = Msg.Sse_observer_delivery {
        cursor = Some 1; decoded = Wire_observer.Event event }})
  in
  let patch = Wire_observer.Dataset_changed {dataset = `Patchbay; keeper = None} in
  let rereads m cmds = has m (Cmd.Get_addon_impact target) cmds in
  let shown, _ = reply confirmation answer in
  let changed, cmds = notice shown patch in
  Alcotest.(check bool) "refresh a visible detach confirmation without closing it" true
    (Option.is_some changed.inline_modal && rereads changed cmds);
  let later, cmds = notice changed Wire_observer.Schedule_store_changed in
  Alcotest.(check bool) "coalesce another change during the confirmation read" false (rereads later cmds);
  let next, cmds = reply later answer in
  Alcotest.(check bool) "ignore the old summary and reread while the confirmation stays open" true
    (rereads next cmds && match next.runtime.addon_detail with
     | Some (Impact (held, slot)) -> held = target && Observed.is_loading slot
     | Some (Journal _) | None -> false);
  let help = { ready with nav = { ready.nav with overlay = Some Nav.Help } } in
  let _, cmds = notice help patch in
  Alcotest.(check bool) "other overlays do not request the connections" false (rereads help cmds);
  List.iter (fun event ->
      let _, cmds = notice ready event in
      Alcotest.(check bool) "only this installation's connections changed" true
        (rereads ready cmds && not (has ready Get_lane_addons cmds)))
    [patch; Wire_observer.Schedule_store_changed];
  let pending, cmds = notice loaded patch in
  Alcotest.(check bool) "no parallel reads on a wiring change" false (rereads pending cmds);
  let _, follow = reply pending answer in
  Alcotest.(check bool) "read again after the older request settles" true (rereads pending follow);
  let _, changed = load ready [active; { disabled with source_revision = "reads-active" }] in
  Alcotest.(check bool) "a peer can change the selected connections" true (rereads ready changed);
  let observed declaration =
    let snap = inventory [declaration; disabled] in
    let start, _ = reply (initial Rbac.admin_session) (Reply_lane_addons (Ok snap)) in
    let settled, _ = reply start answer in
    let newer = {snap with instances = [{current with observation_seq = 2}; manual]} in
    let _, cmds = reply settled (Reply_lane_addons (Ok newer)) in
    rereads settled cmds
  in
  Alcotest.(check bool) "ordinary observations leave the contributions in place" false (observed active);
  Alcotest.(check bool) "a new page observation may change the address" true
    (observed {active with advertises_page = true})

let read_impact key =
  Yojson.Safe.from_string
    {|{"installation_id":"a & b","source_revision":"source-a & b","desired_revision":"desired-a & b",
       "complete":false,"items":[{"kind":"patch_in","name":"capture","detail":null,"effect":"provided"},
       {"kind":"patch","name":"cable","detail":"other","effect":"dependent"},
       {"kind":"storage","name":"records","detail":null,"effect":"retained"},
       {"kind":"page","name":"https://example.test/page","detail":"Inspector","effect":"provided"}]}|}
  |> Wire_addon_impact.decode_installation key

let test_routes () =
  let route req = Cmd.get_request_path req in
  Alcotest.(check string) "current inventory excludes retained via GraphQL"
    (Lane_addons_graphql_query.get_path ~include_retained:(Some false))
    (route Get_lane_addons);
  Alcotest.(check string) "history reads the original inventory via GraphQL"
    (Lane_addons_graphql_query.get_path ~include_retained:(Some true))
    (route Get_addon_history);
  Alcotest.(check string) "installation is one URL parameter" "/api/v1/lane-addons/impact?installation_id=a%20%26%20b"
    (route (Get_addon_impact target));
  Alcotest.(check bool) "same revision, typed disconnection and retention" true
    (match read_impact target with
     | Ok impact -> not impact.complete && List.map (fun (item : Wire_addon_impact.item) -> item.change)
                       impact.items = [Provided; Dependent; Retained; Provided]
     | Error _ -> false);
  Alcotest.(check bool) "different desired revision fails" true
    (Result.is_error (read_impact { target with desired_revision = "another" }));
  Alcotest.(check bool) "installation logs use GraphQL" true
    (String.starts_with ~prefix:"/graphql?query="
       (Wire_addon_impact.logs_path (Registered target)));
  let logs ?(missed = `Int 1) ?(source = "SYSTEM_LOG_DAILY_FILES")
      ?details_json installation row =
    let details =
      match details_json with
      | Some raw -> raw
      | None -> Yojson.Safe.to_string (`Assoc [ ("installation_id", `String row) ])
    in
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "dashboardLogs"
              , `Assoc
                  [ ("source", `String source)
                  ; ( "query"
                    , `Assoc
                        [ ("installation", `String installation)
                        ; ("unreadableRows", missed)
                        ] )
                  ; ( "entries"
                    , `List
                        [ `Assoc
                            [ ("seq", `Int 13)
                            ; ("ts", `String "2026-12-26T01:00:00Z")
                            ; ("level", `String "WARN")
                            ; ("source", `String "server")
                            ; ("module", `String "worker")
                            ; ("keeperName", `String "system")
                            ; ("turnId", `Null)
                            ; ("message", `String "warning")
                            ; ("detailsJson", `String details)
                            ]
                        ] )
                  ] )
            ] )
      ]
    |> Wire_addon_impact.decode_logs (Registered target)
  in
  Alcotest.(check bool) "a different installation's log cannot enter this view" true
    (Result.is_error (logs target.installation_id "other")
     && Result.is_error (logs "other" target.installation_id));
  Alcotest.(check bool) "reject wrong source, missing or negative unreadable count, bad detailsJson, and GraphQL errors" true
    (Result.is_error (logs ~missed:(`Int (-1)) target.installation_id target.installation_id)
     && Result.is_error (logs ~missed:`Null target.installation_id target.installation_id)
     && Result.is_error (logs ~source:"MASC_LOG_RING" target.installation_id target.installation_id)
     && Result.is_error (logs ~details_json:"{not-json" target.installation_id target.installation_id)
     && Result.is_error
          (Wire_addon_impact.decode_logs (Registered target)
             (`Assoc [ ("data", `Null); ("errors", `List [ `Assoc [ ("message", `String "denied") ] ]) ])));
  Alcotest.(check bool) "valid installation logs preserve torn row accounting" true
    (match logs target.installation_id target.installation_id with
     | Ok answer -> answer.unreadable_rows = 1 && List.exists
         (fun (row : Wire_infra.system_log_entry) -> row.seq = 13) answer.entries
     | Error _ -> false);
  Alcotest.(check bool) "use worker stream metadata and keep the truncation count" true
    (match logs target.installation_id target.installation_id with
     | Ok { entries = [row]; _ } ->
         let classify fields = Wire_addon_impact.log_origin
             { row with module_name = "LaneAddon"; message = "action confirmed"; details = `Assoc fields } in
         classify ["stream", `String "stderr"; "dropped_bytes", `Int 12] = Worker_stderr (Some 12)
         && classify ["stream", `String "stderr"] = Worker_stderr None
         && classify ["event", `String "action"] = Action_receipt
         && classify [] = Other
     | Ok _ -> false
     | Error _ -> false)

let log_row ?(message = current.instance_id) seq instance =
  let details =
    `Assoc
      (("installation_id", `String active.id)
       :: Option.to_list
            (Option.map (fun id -> ("instance_id", `String id)) instance))
  in
  `Assoc
    [ ("seq", `Int seq)
    ; ("ts", `String "2026-12-26T01:00:00Z")
    ; ("level", `String "INFO")
    ; ("source", `String "server")
    ; ("module", `String "LaneAddon")
    ; ("keeperName", `String "system")
    ; ("turnId", `Null)
    ; ("message", `String message)
    ; ("detailsJson", `String (Yojson.Safe.to_string details))
    ]

let receive_logs journal expected entries =
  let open Runtime_addon_detail in
  let body =
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "dashboardLogs"
              , `Assoc
                  [ ("source", `String "SYSTEM_LOG_DAILY_FILES")
                  ; ( "query"
                    , `Assoc
                        [ ("installation", `String active.id)
                        ; ("unreadableRows", `Int 0)
                        ] )
                  ; ("entries", `List entries)
                  ] )
            ] )
      ]
  in
  let logs = match Wire_addon_impact.decode_logs expected body with
    | Ok logs -> logs | Error reason -> Alcotest.fail reason in
  let answered, _ = reply journal
      (Reply_addon_logs { target = expected; started_at = now; result = Ok logs }) in
  match answered.runtime.addon_detail with
  | Some (Journal (held, slot)) when held = expected ->
      (match display slot with
       | Current data ->
           let groups = log_groups answered.runtime data |> List.map (fun (group, rows) ->
             group, List.map (fun (entry : Wire_infra.system_log_entry) -> entry.seq) rows) in
           answered, groups
       | Checking | Outdated | Unavailable _ | Not_read -> Alcotest.fail "journal not current")
  | Some (Journal _ | Impact _) | None -> Alcotest.fail "wrong journal"

let test_log_runs () =
  let open Runtime_addon_detail in
  let loaded, _ = load (initial Rbac.admin_session) [active; disabled] in
  let events = [log_row 6 (Some previous.instance_id); log_row 5 None;
                log_row 4 (Some current.instance_id); log_row 3 (Some "other");
                log_row 2 (Some previous.instance_id); log_row 1 (Some current.instance_id)] in
  let show view expected entries =
    let journal, cmds = press view "L" in
    Alcotest.(check bool) "read the selected owner's journal" true
      (has journal (Get_addon_logs expected) cmds);
    snd (receive_logs journal expected entries)
  in
  Alcotest.(check bool) "current run first, newest first inside each run, never infer from text" true
    (show loaded (Registered target) events =
       [Selected_run "current", [4; 1]; Run "older", [6; 2]; No_run_id, [5]; Run "other", [3]]);
  let history, _ = press loaded "H" in
  let history, _ = reply history (Reply_addon_history (Ok (inventory [active]))) in
  let past = Wire_addon_impact.Owned {owner = active.id; instance_id = previous.instance_id} in
  Alcotest.(check bool) "the historical selection owns its section" true
    (show history past events =
       [Selected_run "older", [6; 2]; No_run_id, [5]; Run "current", [4; 1]; Run "other", [3]]);
  Alcotest.(check bool) "no match in the window never promotes a different run" true
    (show history past [log_row 1 (Some "current")] =
       [Selected_run "older", []; Run "current", [1]])

let test_restart_during_log_read () =
  let open Runtime_addon_detail in
  (* Keep the actual pane available in verbose test logs. Only requests,
     selection and ownership decisions determine whether the test passes. *)
  let trace stage model =
    Format.eprintf "Add-on pane (%s)@." stage;
    Runtime_addon_detail.lines ~width:72 model
    |> List.iter (fun (row : Detail_text.styled_line) -> Format.eprintf "  %s@." row.text)
  in
  let loaded, cmds = load (initial Rbac.admin_session) [active; disabled] in
  Alcotest.(check bool) "requested the selected installation's impact" true
    (has loaded (Get_addon_impact target) cmds);
  let impact = match read_impact target with Ok data -> data | Error reason -> Alcotest.fail reason in
  let shown, _ = reply loaded (Reply_addon_impact {target; started_at = now; result = Ok impact}) in
  Alcotest.(check bool) "contributions belong to this revision" true
    (match shown.runtime.addon_detail with
     | Some (Impact (held, slot)) -> held = target && display slot = Current impact
     | Some (Journal _) | None -> false);
  trace "impact" shown;
  let owner = Wire_addon_impact.Registered target in
  let pending, cmds = press shown "L" in
  Alcotest.(check bool) "request logs before the restart" true (has pending (Get_addon_logs owner) cmds);
  let replacement = { current with instance_id = "replacement" } in
  let updated = { active with instance_id = Some replacement.instance_id } in
  let snapshot = { (inventory [disabled; updated]) with instances = [manual; replacement] } in
  let restarted, cmds = reply pending (Reply_lane_addons (Ok snapshot)) in
  Alcotest.(check bool) "keep the same installation read across replacement and reorder" true
    (Runtime_addons_store.inspected_instance restarted.runtime = Some replacement
     && not (has restarted (Get_addon_logs owner) cmds));
  let other = Wire_addon_impact.Registered (Wire_addon_impact.target disabled) in
  let waiting, _ = reply restarted (Reply_addon_logs {
    target = other; started_at = now; result = Ok { unreadable_rows = 0; entries = [] } }) in
  Alcotest.(check bool) "a reply for the neighbouring installation leaves the read pending" true
    (waiting.runtime.addon_detail = restarted.runtime.addon_detail);
  let before = [log_row ~message:"configuration edited" 2 None;
                log_row ~message:"previous worker stopped" 1 (Some current.instance_id)] in
  let late, groups = receive_logs waiting owner before in
  Alcotest.(check bool) "no earlier event belongs to the new worker" true
    (groups = [Selected_run replacement.instance_id, []; No_run_id, [2]; Run current.instance_id, [1]]);
  trace "late reply" late;
  let refreshing, cmds = press late "r" in
  Alcotest.(check bool) "refresh the same installation" true (has refreshing (Get_addon_logs owner) cmds);
  let after = log_row ~message:"replacement ready" 3 (Some replacement.instance_id) :: before in
  let refreshed, groups = receive_logs refreshing owner after in
  Alcotest.(check bool) "only the new event belongs to the replacement" true
    (groups = [Selected_run replacement.instance_id, [3]; No_run_id, [2]; Run current.instance_id, [1]]);
  trace "refresh" refreshed

let test_detach () =
  let receipt id fields =
    Wire_addon_detach.decode ~instance_id:"selected"
      (`Assoc ["instance_id", `String id; "incarnation", `String id;
               "phase", `Assoc ["kind", `String "detached"];
               "lifecycle", `Assoc ["kind", `String "detached"; "release", `Assoc ["kind", `String "never_created"]];
               "declaration", `Assoc fields])
  in
  let removed = ["outcome", `String "removed"; "path", `String "one.toml"] in
  let kept = ["outcome", `String "kept"; "reason", `String "applied_by_another_instance"] in
  Alcotest.(check bool) "the receipt distinguishes a removed declaration and another instance's file" true
    (receipt "selected" removed = Ok (Wire_addon_detach.Removed "one.toml")
     && receipt "selected" kept = Ok Wire_addon_detach.Another_instance
     && receipt "selected" ["outcome", `String "kept"; "reason", `String "changed_during_cleanup"]
        = Ok Wire_addon_detach.Changed_during_cleanup
     && receipt "selected" ["outcome", `String "kept"; "reason", `String "recheck_failed"]
        = Ok Wire_addon_detach.Recheck_failed);
  Alcotest.(check bool) "never claim removal from a different or incomplete receipt" true
    (Result.is_error (receipt "other" removed)
     && Result.is_error (receipt "selected" (("success", `Bool false) :: removed))
     && Result.is_error (receipt "selected" ["outcome", `String "removed"]))

let package : Wire_lane_addon_packages.addon_package_preview =
  { title = "Package"; id = "package"; revision = "1.4"; ui_category = None;
    manifest_path = "/addons/a \"manifest\"/lane.toml"; execution = Host_process;
    execution_revision = String.make 64 'a'; command = []; directory = None;
    impact = { items = []; complete = true } }

let read_catalog ?(entry = package) fields =
  let row = `Assoc (["kind", `String "package"; "manifest_path", `String package.manifest_path;
                     "id", `String entry.id; "title", `String entry.title;
                     "revision", `String entry.revision; "description", `Null] @ fields) in
  Wire_lane_addon_packages.decode_addon_package_catalog
    (`Assoc ["root", `String "/addons"; "entries", `List [row]])
  |> Result.map_error (fun detail -> Msg.Decode_error detail)

let catalog ?entry ?(declarations = [disabled]) ?(extra = []) carried =
  let loaded, _ = load (initial Rbac.admin_session) declarations in
  let browsing, _ = press loaded "p" in
  let fields = List.map (fun name -> "carried", `String name) (Option.to_list carried) in
  let listed, cmds = reply browsing (Reply_addon_package_catalog (read_catalog ?entry (fields @ extra))) in
  Alcotest.(check bool) "preview requested for the selected path" true
    (has listed (Get_addon_package_preview { manifest_path = package.manifest_path }) cmds);
  listed

let preview listed package_data =
  fst (reply listed (Reply_addon_package_preview
    { manifest_path = package.manifest_path; result = Ok package_data }))

let modal (m : Model.t) =
  match m.inline_modal with Some form -> form | None -> Alcotest.fail "expected an open form"

let test_inactive_removal () =
  let revision = String.make 64 'd' in
  let file = {disabled with source_path = "/config/choice.toml"; source_revision = revision} in
  let identity = Wire_addon_impact.target file in
  let initial_read session = fst (load (initial session) [file; active]) in
  List.iter (fun application_kind ->
    let screen, _ = load (initial Rbac.admin_session) [{file with application_kind}] in
    let warned, cmds = press screen "x" in
    Alcotest.(check bool) "an unavailable removal leaves the file alone and warns the operator" true
      (not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
       && Option.is_none warned.inline_modal
       && match warned.toast with Some {level = Model.Toast_warning; _} -> true | _ -> false))
    [Wire_lane_addons.Cleaning; Failed; Unknown];
  List.iter (fun key ->
    let reader, _ = press (initial_read Rbac.worker_session) key in
    Alcotest.(check bool) "a reader cannot open file removal" true (Option.is_none reader.inline_modal))
    ["x"; "d"];
  let opening, reads = press (initial_read Rbac.admin_session) "x" in
  let by_delete, _ = press (initial_read Rbac.admin_session) "d" in
  Alcotest.(check bool) "the two shortcuts refer to the same selected file" true
    (Nav.equal_inline_action_kind (modal opening).kind (modal by_delete).kind);
  Alcotest.(check bool) "opening only refreshes the selected connections" true
    (has opening (Cmd.Get_addon_impact identity) reads && not (modal opening).submitting);
  let submit screen text =
    let confirmed = Modal_form.modal_update_active_field (fun _ -> text) (modal screen) in
    Update_nav_submit.submit_inline_modal ~now {screen with inline_modal = Some confirmed}
  in
  let refused m id =
    let result, cmds = submit m id in
    Alcotest.(check bool) "no deletion" true (cmds = [] && not (modal result).submitting)
  in
  refused opening file.id;
  let shown, _ = reply opening (Msg.Reply_addon_impact
    {target = identity; started_at = now; result = Ok {complete = true; items = []}}) in
  refused shown "active";
  let demoted, posts = submit {shown with auth_session = Rbac.worker_session} file.id in
  Alcotest.(check bool) "losing administrator access closes the form without a request" true
    (posts = [] && Option.is_none demoted.inline_modal && Option.is_none demoted.nav.overlay);
  let replacement, _ = load shown [{file with source_revision = String.make 64 'e'}; active] in
  refused replacement file.id;
  let reactivated, _ = load shown [{file with enabled = true; application_kind = Starting}; active] in
  refused reactivated file.id;
  let sending, commands = submit shown file.id in
  let posts = List.filter_map (function
    | Cmd.Http_post {req; _} -> Some (Cmd.post_request_path req, Cmd.post_request_body req)
    | _ -> None) commands in
  match posts with
  | [path, body] ->
      Alcotest.(check string) "file endpoint" "/api/v1/lane-addons/declaration" path;
      let open Yojson.Safe.Util in
      Alcotest.(check bool) "delete only the revision shown, without uploading any content" true
        (member "mode" body = `String "remove" && member "file_name" body = `String "choice.toml"
         && member "expected_source_revision" body = `String revision
         && not (List.mem_assoc "source_text" (to_assoc body)));
      let receipt ~owner ~state ~durability =
        let target : Nav.addon_file = {installation_id = file.id; source_path = file.source_path;
          desired_revision = file.desired_revision; source_revision = revision} in
        Wire_addon_detach.decode_removal target
          (`Assoc ["document", `Assoc ["source_path", `String file.source_path;
                                      "source_revision", `String revision; "installation_id", `String owner];
                   "write", `Assoc ["state", `String state; "durability", `String durability]])
      in
      let removed = receipt ~owner:file.id ~state:"removed" in
      Alcotest.(check bool) "only a matching removal can confirm deletion" true
        (removed ~durability:"durable" = Ok Wire_addon_detach.Durable
         && removed ~durability:"unconfirmed" = Ok Wire_addon_detach.Unconfirmed
         && Result.is_error (receipt ~owner:"other" ~state:"removed" ~durability:"durable")
         && Result.is_error (receipt ~owner:file.id ~state:"saved" ~durability:"durable"));
      let after, refresh = reply sending (Reply_action_ack {
        ack_scope = Ack_close_modal_and_refresh; for_modal = Some (modal opening).kind;
        label = Say.make ~ko:"해제" ~en:"Removed"; result = Ok () }) in
      Alcotest.(check bool) "close this confirmation and reread the inventory" true
        (Option.is_none after.inline_modal && has after Get_lane_addons refresh)
  | _ -> Alcotest.fail "expected exactly one removal request"

let submitted_attach commands =
  match List.find_map (function
    | Cmd.Http_post { req = (Post_lane_addon_attach _ as req); _ } -> Some (Cmd.post_request_body req)
    | _ -> None) commands with
  | Some body -> body
  | None -> Alcotest.fail "missing attachment"

let test_reviewed_attach () =
  let listed = catalog None in
  let changed = preview listed {package with revision = "2"} in
  let wrong = preview listed {package with manifest_path = "/different"} in
  List.iter (fun screen ->
    let attach, _ = press screen "n" and register, _ = press screen "e" in
    Alcotest.(check bool) "no form without a matching preview" true
      (Option.is_none attach.inline_modal && Option.is_none register.inline_modal))
    [listed; changed; wrong];
  let opened, _ = press (preview listed package) "n" in
  let refreshed = preview opened {package with execution_revision = String.make 64 'b'} in
  let submitted, cmds = Update_nav_submit.submit_inline_modal ~now refreshed in
  let body = submitted_attach cmds in
  Alcotest.(check string) "retain the reviewed execution revision" package.execution_revision
    Yojson.Safe.Util.(body |> member "expected_execution_revision" |> to_string);
  Alcotest.(check bool) "the server requires a sources array even for a package with no inputs" true
    (Yojson.Safe.Util.member "binding" body = `Assoc ["sources", `List []]);
  let id = (modal submitted).submission_id in
  let answer m owner result =
    reply m (Reply_lane_addon_mutation { submission_id = owner; result })
  in
  let failed, reads = answer submitted (Some id) (Error (Msg.Decode_error "wrong package")) in
  Alcotest.(check bool) "an unconfirmed attach leaves the form editable without a second write" true
    (not (modal failed).submitting && Option.is_some (modal failed).error
     && (modal failed).fields = (modal submitted).fields && has failed Get_lane_addons reads
     && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) reads));
  let later, _ = Update_nav_submit.submit_inline_modal ~now failed in
  let next = (modal later).submission_id in
  let confirmed = Ok (Wire_addon_mutation.Attached "new-instance") in
  List.iter (fun owner ->
      let stale, _ = answer later owner confirmed in
      Alcotest.(check bool) "the newer form and its view survive unrelated replies" true
        (id <> next && (modal stale).submitting && (modal stale).submission_id = next
         && stale.runtime.addon_view = later.runtime.addon_view))
    [ None; Some id ];
  let attached, commands = answer later (Some next) confirmed in
  Alcotest.(check bool) "refresh the current inventory without waiting for SSE" true
    (Option.is_none attached.inline_modal && attached.runtime.addon_view = Installations
     && has attached Get_lane_addons commands);
  let edited = Modal_form.modal_update_active_field (fun _ -> "/another") (modal opened) in
  let blocked, cmds = Update_nav_submit.submit_inline_modal ~now {opened with inline_modal = Some edited} in
  Alcotest.(check bool) "changing the path requires a new preview" true
    (cmds = [] && Option.is_some (modal blocked).error)

let test_declaration_draft () =
  let check carried execution authority manifest =
    let reviewed = preview (catalog carried) {package with execution} in
    let opened, _ = press reviewed "e" in
    let declaration = modal opened in
    let filename = Modal_form.modal_field_value ~key:"file_name" declaration in
    Alcotest.(check string) "an existing installation needs a new name" "package-2.toml" filename;
    let body = Modal_form.modal_field_raw_value ~key:"source_text" declaration in
    let doc = match Otoml.Parser.from_string_result body with
      | Ok doc -> doc | Error reason -> Alcotest.fail reason
    in
    let field key = Otoml.find_opt doc Otoml.get_string [key] in
    Alcotest.(check (option string)) "new id" (Some "package-2") (field "id");
    Alcotest.(check (option string)) "carried reference" carried (field "package");
    Alcotest.(check (option string)) "file reference" manifest (field "manifest_path");
    Alcotest.(check bool) "operator authority only for host execution" true
      (Otoml.find_opt doc Fun.id ["operator_authority"] = authority);
    Alcotest.(check bool) "editable source binding" true
      (Otoml.find_opt doc Fun.id ["binding"; "sources"] = Some (Otoml.TomlArray []))
  in
  check (Some "server-bundle") Host_process (Some (Otoml.TomlBoolean true)) None;
  check None (Container {image = "local"; state = Available}) None (Some package.manifest_path)

let test_image_verdict () =
  let decode image =
    Wire_lane_addon_packages.decode_addon_package_preview
      (`Assoc ["manifest_path", `String package.manifest_path;
               "execution_revision", `String package.execution_revision;
               "impact", `Assoc ["complete", `Bool true; "items", `List []];
               "package", `Assoc ["id", `String package.id; "title", `String package.title;
                                  "revision", `String package.revision];
               "execution", `Assoc ["kind", `String "container"; "image_name", `String "local";
                                    "image", `Assoc image]])
  in
  let inspect fields =
    match decode fields with Ok value -> value | Error reason -> Alcotest.fail reason
  in
  let unavailable = ["state", `String "unverified"] in
  List.iter (fun fields -> Alcotest.(check bool) "no valid image verdict" true
    (Result.is_error (decode fields))) [[]; unavailable; ["state", `String "pulling"]];
  let blocked = inspect (("detail", `String "image missing") :: unavailable) in
  let ready = inspect ["state", `String "available"] in
  let listed = catalog None in
  let screen = preview listed blocked in
  Alcotest.(check bool) "keep preview and inspection failure together" true
    (Runtime_addons_store.selected_catalog_preview screen.runtime = Some (blocked, None));
  List.iter (fun key ->
    let rejected, _ = press screen key in
    let opened, _ = press (preview listed ready) key in
    Alcotest.(check bool) "open only after successful inspection" true
      (Option.is_none rejected.inline_modal && Option.is_some opened.inline_modal)) ["n"; "e"]

let submitted_declaration commands =
  let text = List.find_map (function
    | Cmd.Http_post {req = Post_lane_addon_declaration_save {mode = `Create; source_text; _}; _} ->
        Some source_text
    | _ -> None) commands in
  match text with
  | None -> Alcotest.fail "missing registration"
  | Some value ->
      match Otoml.Parser.from_string_result value with
      | Ok doc -> doc | Error reason -> Alcotest.fail reason

let test_package_bindings () =
  let draft id =
    let entry = {package with id} in
    fst (press (preview (catalog ~entry (Some id)) entry) "e")
  in
  let submit m = Update_nav_submit.submit_inline_modal ~now m in
  let theme = submit (draft "theme-studio") |> snd |> submitted_declaration in
  List.iter (fun key ->
    Alcotest.(check bool) ("no " ^ key ^ " granted") true
      (Otoml.find_opt theme Fun.id ["binding"; key] = Some (Otoml.TomlArray [])))
    ["sources"; "records"];
  let vst = draft "vst-phrase" in
  let change m key value =
    let form = modal m in
    let fields = List.map (fun (field : Model.modal_form_field) ->
      if field.key = key then {field with value} else field) form.fields in
    {m with inline_modal = Some {form with fields}}
  in
  let reject m =
    let blocked, cmds = submit m in
    Alcotest.(check bool) "no registration with invalid snapshot or header" true
      (not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
       && not (modal blocked).submitting)
  in
  reject vst;
  reject (change vst "addon_snapshot_path" "  ");
  let path = {|data/my "vst"/snapshot.json|} in
  let ready = change vst "addon_snapshot_path" path in
  reject (change ready "source_text" {|package = "theme-studio"|});
  reject (change ready "source_text" "package = \"vst-phrase\"\n[binding]\nsources = []");
  let doc = submit ready |> snd |> submitted_declaration in
  match Otoml.find_opt doc Fun.id ["binding"; "sources"] with
  | Some (Otoml.TomlTableArray [source]) ->
      List.iter (fun (key, expected) ->
        Alcotest.(check (option string)) key (Some expected) (Otoml.find_opt source Otoml.get_string [key]))
        ["source_id", "vst-phrase"; "kind", "snapshot_file"; "path", path]
  | _ -> Alcotest.fail "missing VST snapshot source"

let test_registration_address () =
  let suggestion args = "registration", `Assoc ["run_id", `String "concert"; "arguments", `List args] in
  let args = ["--project-root"; "/home/operator/\"my songs\"/projects"] in
  let open_package declarations arguments =
    let extra = [suggestion (List.map (fun s -> `String s) arguments)] in
    preview (catalog ~declarations ~extra (Some package.id)) package
  in
  let once, _ = press (open_package [] args) "n" in
  let _, commands = Update_nav_submit.submit_inline_modal ~now once in
  let body = submitted_attach commands in
  Alcotest.(check string) "manual attachment and registration suggest the same group" "concert"
    Yojson.Safe.Util.(body |> member "run_id" |> to_string);
  Alcotest.(check bool) "manual attachment has no registration arguments" true
    (not (List.mem_assoc "arguments" (Yojson.Safe.Util.to_assoc body)));
  let source declarations arguments =
    let draft, _ = press (open_package declarations arguments) "e" in
    let _, commands = Update_nav_submit.submit_inline_modal ~now draft in
    submitted_declaration commands
  in
  let main = source [] args and second = source [disabled] args and plain = source [] [] in
  List.iter (fun doc -> Alcotest.(check (option string)) "preset group" (Some "concert")
    (Otoml.find_opt doc Otoml.get_string ["run_id"])) [main; second; plain];
  Alcotest.(check bool) "the server's folder survives TOML quoting" true
    (Otoml.find_opt main Fun.id ["arguments"] =
     Some (Otoml.TomlArray (List.map (fun s -> Otoml.TomlString s) args)));
  Alcotest.(check (option string)) "different address" (Some "package-2")
    (Otoml.find_opt second Otoml.get_string ["id"]);
  List.iter (fun doc -> Alcotest.(check bool) "no implicit folder or empty command arguments" true
    (Option.is_none (Otoml.find_opt doc Fun.id ["arguments"]))) [second; plain];
  List.iter (fun fields -> Alcotest.(check bool) "refuse invalid registration data" true
    (Result.is_error (read_catalog fields)))
    [[suggestion []]; ["carried", `String "elsewhere"; suggestion []];
     ["carried", `String package.id; suggestion [`Null]];
     ["carried", `String package.id; "registration", `Null]]

let () =
  Alcotest.run "Add-on inspector"
    [ "catalog", [ Alcotest.test_case "reviewed execution" `Quick test_reviewed_attach;
                   Alcotest.test_case "image verdict" `Quick test_image_verdict;
                   Alcotest.test_case "carried input requirements" `Quick test_package_bindings;
                   Alcotest.test_case "registration address and folder" `Quick test_registration_address;
                   Alcotest.test_case "editable declaration" `Quick test_declaration_draft ];
      "detach", [ Alcotest.test_case "declaration receipt" `Quick test_detach;
                  Alcotest.test_case "unregister a disabled installation" `Quick test_inactive_removal ];
      "inventory", [ Alcotest.test_case "installation ownership" `Quick test_inventory;
                     Alcotest.test_case "independent list positions" `Quick test_list_cursors;
                     Alcotest.test_case "connection changes" `Quick test_connection_changes;
                     Alcotest.test_case "explicit history and browser" `Quick test_history_and_browser ];
      "detail", [ Alcotest.test_case "records by selected run" `Quick test_log_runs;
                  Alcotest.test_case "stale and refreshing counts" `Quick test_display;
                  Alcotest.test_case "permissions and response identity" `Quick test_detail;
                  Alcotest.test_case "typed read boundaries" `Quick test_routes;
                  Alcotest.test_case "worker replacement during a log read" `Quick test_restart_during_log_read ] ]
