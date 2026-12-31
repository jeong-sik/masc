open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

(* The Keepers list, Pulse All-clear guard (#54672), and a keeper's work tab
   read the active schedules: the list's next-due column, Pulse's honest
   All-clear banner, and the tab's schedule rows depend on them. Opening the
   tab from Knowledge (whose own fetches never ask for schedules) proves the
   request comes from the tab itself, and a schedule change refetches them. *)
let test_keepers_views_request_active_schedules () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let is_active_schedules = function
    | Cmd.Http_get { req = Cmd.Get_schedules { cursor = None } as req; _ } ->
        let path = Cmd.get_request_path req in
        String.equal path (Wire_schedules.schedules_path ())
        && String.starts_with ~prefix:"/graphql?query=" path
    | _ -> false
  in
  let requests_active_schedules m =
    List.exists is_active_schedules
      (View_fetches.fetches_for_current_view ~force:false m)
  in
  let keepers = { m0 with nav = { m0.nav with workspace = Nav.Keepers } } in
  Alcotest.(check bool) "Keepers requests active schedules" true
    (requests_active_schedules keepers);
  let pulse = { m0 with nav = { m0.nav with workspace = Nav.Pulse } } in
  Alcotest.(check bool) "Pulse requests active schedules for honest All-clear guard" true
    (requests_active_schedules pulse);
  let knowledge = { m0 with nav = { m0.nav with workspace = Nav.Knowledge } } in
  Alcotest.(check bool) "Knowledge alone does not request schedules" false
    (requests_active_schedules knowledge);
  let work_tab =
    {
      knowledge with
      fleet =
        knowledge.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox;
      nav =
        {
          knowledge.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  Alcotest.(check bool) "Keeper work tab over Knowledge requests active schedules" true
    (requests_active_schedules work_tab);
  let _, cmds =
    Update.step ~now:t0 work_tab
      (Msg.Sse_event
         {
           epoch = work_tab.epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = Some 1;
                 decoded =
                   Wire_observer.Event Wire_observer.Schedule_store_changed;
               };
         })
  in
  Alcotest.(check bool) "a schedule change refetches them for the work tab" true
    (List.exists is_active_schedules cmds)

(* ---------- Keepers roster, Ctrl+T Context tab and keeper-costs reads ---------- *)

let sent_get req cmds =
  List.exists
    (function
      | Cmd.Http_get { req = sent; _ } -> sent = req
      | Cmd.Http_post _
      | Cmd.Http_put _ | Cmd.Http_delete _
      | Cmd.Http_post_stream _
      | Cmd.Sync_streams _
      | Cmd.Open_keeper_gift_windows _
      | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
      | Cmd.Voice_cmd _
      | Cmd.Copy_clipboard _
      | Cmd.Render_memory_diagram _
      | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models
      | Cmd.Fetch_artifact_and_copy _
      | Cmd.Export_artifact _
      | Cmd.Upload_attachment_file _
      | Cmd.Paste_clipboard_image _
      | Cmd.Fetch_inspector_image _
      | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback
      | Cmd.Open_memory_postcard _
      | Cmd.Open_external_url _
      | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
      | Cmd.Start_local_server
      | Cmd.Restart_tui
      | Cmd.Quit _ ->
          false)
    cmds

(* A Keeper's work tab lists what the Keeper wrote on the Board, so the tab asks
   for the list itself when nothing has read it yet. *)
let test_work_tab_reads_the_board () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let work_tab =
    { m0 with
      fleet =
        m0.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox;
      nav = { m0.nav with workspace = Nav.Keepers; zoomed = true } }
  in
  let asks_for_the_board (m : Model.t) =
    sent_get
      (Cmd.Get_board_feed
         { filter = Knowledge_board_store.board_filter m.knowledge })
      (View_fetches.fetches_for_current_view ~force:false m)
  in
  Alcotest.(check bool) "an unread Board is asked for" true
    (asks_for_the_board work_tab);
  let read =
    { work_tab with
      knowledge =
        Knowledge_board_store.apply_board ~observed_at:t0
          { posts = []; has_more = false; unreadable_sources = [] }
          work_tab.knowledge }
  in
  Alcotest.(check bool) "a Board in hand is not asked for again" false
    (asks_for_the_board read)

let keeper_costs_req = Cmd.Get_keeper_costs { window_minutes = 1440 }

let test_roster_keeps_unreadable_keepers_apart () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let roster : Wire_keepers_roster.keepers_roster =
    {
      keepers = [ sample_keeper "alpha" ];
      unreadable = [ { name = "broken"; reason = "keeper.toml: unknown field" } ];
      declared = [];
    }
  in
  let m1, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         { epoch = m0.epoch; reply = roster_reply (Ok roster) })
  in
  Alcotest.(check (list string)) "readable rows become keepers" [ "alpha" ]
    (match Observed.to_option m1.fleet.keepers with
    | Some ks -> List.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name) ks
    | None -> []);
  Alcotest.(check (list (pair string string)))
    "unreadable rows keep their name and reason"
    [ ("broken", "keeper.toml: unknown field") ]
    (List.map
       (fun (u : Wire_keepers_roster.unreadable_keeper) -> (u.name, u.reason))
       m1.fleet.unreadable_keepers);
  let m2, _ =
    Update.step ~now:t1 m1
      (Msg.Http_reply
         {
           epoch = m1.epoch;
           reply = roster_reply (Ok (roster_of [ sample_keeper "alpha" ]));
         })
  in
  Alcotest.(check int) "the next roster replaces the unreadable rows" 0
    (List.length m2.fleet.unreadable_keepers)

(* A Keeper declared in config that has never started is a roster row with no
   runtime fields (#55725). The store keeps it apart from the table rows, and
   counts it when it decides whether a roster accounts for every name. *)
let test_roster_keeps_declared_keepers_apart () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let imp requirements : Wire_keepers_roster.declared_keeper =
    { name = "imp"; requirements; boot_refusal = None }
  in
  let requirement_words (m : Model.t) =
    List.map
      (fun (d : Wire_keepers_roster.declared_keeper) ->
        ( d.name,
          List.map
            (function
              | Wire_keepers_roster.Runtime_check_required -> "runtime"
              | Wire_keepers_roster.Sandbox_check_required -> "sandbox"
              | Wire_keepers_roster.Declaration_invalid -> "invalid")
            d.requirements ))
      m.fleet.declared_keepers
  in
  let roster : Wire_keepers_roster.keepers_roster =
    {
      keepers = [ sample_keeper "alpha" ];
      unreadable = [];
      declared = [ imp [ Wire_keepers_roster.Runtime_check_required; Wire_keepers_roster.Sandbox_check_required ] ];
    }
  in
  let extras : Wire_keepers_roster.keeper_roster_extras =
    {
      sandbox_profiles = [];
      candle_balances_milli = [];
      candle_summary = None;
      turn_pulses = [];
      diagnostics = [];
      roster_total = Some 2;
      roster_truncated = false;
    }
  in
  let m1, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply { epoch = m0.epoch; reply = roster_reply ~extras (Ok roster) })
  in
  Alcotest.(check (list string)) "readable rows become keepers" [ "alpha" ]
    (match Observed.to_option m1.fleet.keepers with
    | Some ks -> List.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name) ks
    | None -> []);
  Alcotest.(check (list (pair string (list string))))
    "declared rows keep their name and what they still need"
    [ ("imp", [ "runtime"; "sandbox" ]) ]
    (requirement_words m1);
  Alcotest.(check bool) "a roster that counts the declared Keeper accounts for every name" true
    (Fleet_roster.can_read_roster_member ~keeper:"imp" m1.fleet);
  let m2, _ =
    Update.step ~now:t1 m1
      (Msg.Http_reply
         {
           epoch = m1.epoch;
           reply =
             Msg.Reply_keeper_row
               {
                 keeper = "imp";
                 observer_instance_id = "roster-owner";
                 started_at = t1;
                 result =
                   Ok
                     ( Wire_keepers_roster.Declared_only
                         ( imp [ Wire_keepers_roster.Declaration_invalid ],
                           { sandbox_profile = None; balance_milli = None;
                             pulse = None; diagnostics = None } ),
                       None );
               };
         })
  in
  Alcotest.(check (list (pair string (list string))))
    "a named read replaces the declared row" [ ("imp", [ "invalid" ]) ]
    (requirement_words m2);
  let m3, _ =
    Update.step ~now:t1 m2
      (Msg.Http_reply
         {
           epoch = m2.epoch;
           reply = roster_reply ~started_at:t1 (Ok (roster_of [ sample_keeper "alpha" ]));
         })
  in
  Alcotest.(check int) "the next roster replaces the declared rows" 0
    (List.length m3.fleet.declared_keepers)

let test_context_tab_reads_turn_records_and_costs () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m1, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         {
           epoch = m0.epoch;
           reply = roster_reply (Ok (roster_of [ sample_keeper "alpha" ]));
         })
  in
  Alcotest.(check (option string)) "the drawer addresses the selected keeper"
    (Some "alpha") (Model.target_keeper m1);
  let turn_records = Cmd.Get_keeper_turn_records { keeper = "alpha"; limit = 60 } in
  Alcotest.(check string) "the request asks the server for 60 turns"
    (Keeper_turn_records_graphql_query.get_path ~keeper:"alpha" ~limit:60)
    (Cmd.get_request_path turn_records);
  Alcotest.(check string) "a limit above the server's 500 is clamped"
    (Keeper_turn_records_graphql_query.get_path ~keeper:"alpha" ~limit:500)
    (Cmd.get_request_path
       (Cmd.Get_keeper_turn_records { keeper = "alpha"; limit = 900 }));
  let m_queue, queue_cmds =
    Nav_open.open_overlay m1 (Nav.Queue_context Nav.Drawer_queue)
  in
  Alcotest.(check bool) "the Queue tab reads no turn records" false
    (sent_get turn_records queue_cmds);
  let m_ctx, ctx_cmds = Nav_tabs.cycle_sub_tab m_queue Keymap.Next in
  Alcotest.(check bool) "Tab moves to the Context tab" true
    (m_ctx.nav.overlay = Some (Nav.Queue_context Nav.Drawer_context));
  Alcotest.(check bool) "the Context tab reads alpha's turn records" true
    (sent_get turn_records ctx_cmds);
  Alcotest.(check bool) "the Context tab reads keeper-costs" true
    (sent_get keeper_costs_req ctx_cmds);
  Alcotest.(check bool) "the Context tab reads alpha's compaction facts" true
    (sent_get (Cmd.Get_keeper_memory_os_internals { keeper = "alpha" }) ctx_cmds);
  let _, opened_cmds =
    Nav_open.open_overlay m1 (Nav.Queue_context Nav.Drawer_context)
  in
  Alcotest.(check bool) "opening straight on the Context tab reads them too" true
    (sent_get turn_records opened_cmds);
  let records : Wire_turn_context_fill.keeper_turn_records =
    {
      keeper = "alpha";
      skipped_rows = 0;
      rows =
        [
          {
            absolute_turn = 3;
            input_tokens = Some 50_000;
            usage_scope = Wire_turn_context_fill.Usage_per_request;
            input_provenance = Some Wire_turn_context_fill.Input_measured_request;
            context_window = Some 200_000;
            provider_context_window = None;
          };
        ];
    }
  in
  let m_ok, _ =
    Update.step ~now:t1 m_ctx
      (Msg.Http_reply
         {
           epoch = m_ctx.epoch;
           reply =
             Msg.Reply_keeper_turn_records { keeper = "alpha"; result = Ok records };
         })
  in
  Alcotest.(check (option (list int))) "the reply fills alpha's slot" (Some [ 3 ])
    (Option.map
       (fun (r : Wire_turn_context_fill.keeper_turn_records) ->
         List.map (fun (row : Wire_turn_context_fill.turn_record_row) -> row.absolute_turn) r.rows)
       (Observed.to_option (Fleet_transcript_view.turn_records_for ~keeper:"alpha" m_ok.fleet)));
  Alcotest.(check bool) "a fresh slot is not read again" false
    (sent_get turn_records (View_fetches.fetches_for_current_view m_ok));
  (* Opened over alpha's chat, the drawer reads the turns alpha finishes:
     the roster the finished turn brings leaves the records stale. *)
  let in_chat =
    {
      m_ok with
      nav =
        {
          m_ok.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      fleet =
        Fleet_roster.mark_keepers_stale m_ok.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
    }
  in
  let _, roster_cmds =
    Update.step ~now:t1 in_chat
      (Msg.Http_reply
         {
           epoch = in_chat.epoch;
           reply =
             roster_reply (Ok (roster_of [ sample_keeper "alpha" ]));
         })
  in
  Alcotest.(check bool)
    "a roster reply under a chat dive reads the stale turn records" true
    (sent_get turn_records roster_cmds);
  let m_err, _ =
    Update.step ~now:t1 m_ctx
      (Msg.Http_reply
         {
           epoch = m_ctx.epoch;
           reply =
             Msg.Reply_keeper_turn_records
               {
                 keeper = "alpha";
                 result =
                   Error
                     (Msg.Http_error
                        { status = 500; body = "boom"; api_error = None });
               };
         })
  in
  Alcotest.(check bool) "a failed read lands on alpha's slot" true
    (match Fleet_transcript_view.turn_records_for ~keeper:"alpha" m_err.fleet with
    | Observed.Failed _ -> true
    | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
        false)

let test_keepers_view_reads_keeper_costs () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m_k = { m0 with nav = { m0.nav with workspace = Nav.Keepers } } in
  Alcotest.(check bool) "the Keepers table reads cost and tokens from keeper-costs"
    true
    (sent_get keeper_costs_req (View_fetches.fetches_for_current_view m_k))

let test_context_display_keeps_estimates_and_reasons_apart () =
  Alcotest.(check bool) "a measured ratio is a fill" true
    (Fleet_live_state.context_display
       (Wire_keepers_roster.Context_measured
          {
            ratio = Some 0.42;
            tokens = 84_000;
            window = Some 200_000;
            absolute_turn = None;
            measured_at_unix = None;
          })
    = Fleet_live_state.Context_fill { ratio = 0.42; estimated = false });
  Alcotest.(check bool) "the server's estimate is a fill marked as an estimate" true
    (Fleet_live_state.context_display
       (Wire_keepers_roster.Context_not_measured
          { reason = Wire_keepers_roster.Context_input_estimate; estimated_ratio = Some 0.3 })
    = Fleet_live_state.Context_fill { ratio = 0.3; estimated = true });
  Alcotest.(check bool) "tokens without a window stay tokens" true
    (Fleet_live_state.context_display
       (Wire_keepers_roster.Context_measured
          {
            ratio = None;
            tokens = 84_000;
            window = None;
            absolute_turn = None;
            measured_at_unix = None;
          })
    = Fleet_live_state.Context_tokens_only 84_000);
  Alcotest.(check bool) "no measurement and no estimate keeps the reason" true
    (Fleet_live_state.context_display
       (Wire_keepers_roster.Context_not_measured
          { reason = Wire_keepers_roster.Context_cumulative_usage; estimated_ratio = None })
    = Fleet_live_state.Context_unavailable Wire_keepers_roster.Context_cumulative_usage)

let keeper_wardrobe_fixture () =
  let keeper = "alpha" in
  let target : Wire_wardrobe.target = { keeper; workspace = "/ws" } in
  let ws : Wire_common.workspace_identity =
    { base_path = target.workspace; masc_root = "/ws/.masc"; instance_id = None; workspace_sha256 = None } in
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let model = { base with
    server_identity = { base.server_identity with workspace = Some ws };
    fleet = base.fleet |> Fleet_roster.select_keeper keeper
                       |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox;
    nav = { base.nav with workspace = Nav.Keepers; zoomed = true; sidebar_focused = false } } in
  let item = match Keeper_portrait_item.of_id "crown" with
    | Some value -> value | None -> Alcotest.fail "unknown fixture item" in
  let account : Wire_wardrobe.account = {
    balance_milli = 25; equipment = Keeper_portrait_look.bare; owned = [];
    catalog = [{ item; price_milli = Some 100 }] } in
  keeper, target, model, item, account

let test_shop_receipts_follow_the_buyer () =
  let _, target, model, item, account = keeper_wardrobe_fixture () in
  let row seq id amount =
    `Assoc [ "seq", `Int seq; "at", `String "2026-12-03T14:00:00Z";
             "item", `String id; "amount_milli", `String amount ] in
  let decode buyer rows =
    Wire_wardrobe.decode_receipts target (`Assoc [ "keeper", `String buyer; "receipts", `List rows; "next_before_seq", `Null ]) in
  let free = row 8 "crown" "0" and paid = row 3 "lantern" "125" in
  let malformed = `Assoc ["keeper", `String target.keeper; "receipts", `List [free]] in
  Alcotest.(check bool) "a missing cursor cannot complete the history" true
    (Result.is_error (Wire_wardrobe.decode_receipts target malformed));
  Alcotest.(check bool) "an older page cannot repeat the boundary purchase" true
    (Result.is_error (Wire_wardrobe.decode_receipts ~before_seq:8 target
      (`Assoc ["keeper", `String target.keeper; "receipts", `List [free]; "next_before_seq", `Null])));
  let purchases = Result.get_ok (decode target.keeper [free; paid]) in
  Alcotest.(check bool) "another buyer or repeated receipt is refused" true
    (Result.is_error (decode "someone-else" [free]) && Result.is_error (decode target.keeper [paid; paid]));
  let press m c = Update.step ~now:t1 m (Msg.Key_event (char_key c)) in
  let model = { model with work = { model.work with preview_item = Some item;
    wardrobe = Some (target, Observed.known ~observed_at:t0 (Wire_wardrobe.Ready account)) }} in
  let open_book model =
    let opened, commands = press model "%" in
    let gets = List.filter_map (function
      | Cmd.Http_get { req = Cmd.Get_shop_receipts { target = asked; generation; _ }; _ } when asked = target -> Some generation
      | _ -> None) commands in
    match gets with [generation] -> opened, generation | _ -> Alcotest.fail "open must request this buyer exactly once"
  in
  let opened, generation = open_book model in
  let http_reply (m : Model.t) ~epoch generation result = fst (Update.step ~now:t1 m
    (Msg.Http_reply { epoch; reply = Msg.Reply_shop_receipts { target; generation; before_seq = None; result }})) in
  let reply (m : Model.t) generation = http_reply m ~epoch:m.epoch generation in
  let book (m : Model.t) = Work_store.receipt_book_for target m.work in
  let selected m = Option.bind (book m) Work_store.selected_receipt in
  let loaded = reply opened generation (Ok purchases) in
  Alcotest.(check bool) "original price, item and newest transaction" true
    (match selected loaded with Some r -> r.item = item && r.amount_milli = 0 && r.seq = 8 | None -> false);
  let browsed, cmds = press loaded "<" in
  Alcotest.(check bool) "browse the older purchase without changing the try-on or sending a purchase" true
    (match selected browsed with
     | Some r -> r.seq = 3 && r.amount_milli = 125 && Keeper_portrait_item.id r.item = "lantern"
                 && browsed.work.preview_item = Some item && Work_store.wardrobe_request target browsed.work = None
                 && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
     | None -> false);
  let with_more = reply opened generation (Ok { purchases with next_before_seq = Some 3 }) in
  let at_end, _ = press with_more "<" in
  let fetching_older, page_cmds = press at_end "<" in
  let page_generation = List.find_map
      (function
       | Cmd.Http_get { req = Cmd.Get_shop_receipts { generation; before_seq = Some 3; _ }; _ } ->
           Some generation
       | _ -> None)
      page_cmds in
  let older = Result.get_ok (decode target.keeper [row 2 "crown" "5"]) in
  let page_generation = Option.get page_generation in
  let paged = fst (Update.step ~now:t1 fetching_older
      (Msg.Http_reply { epoch = fetching_older.epoch;
        reply = Msg.Reply_shop_receipts { target; generation = page_generation;
          before_seq = Some 3; result = Ok older } })) in
  Alcotest.(check (option int)) "paging selects the first older receipt"
    (Some 2) (Option.map (fun (r : Wire_wardrobe.receipt) -> r.seq) (selected paged));
  let back, _ = press paged ">" in
  Alcotest.(check (option int)) "going newer still reaches the earlier page"
    (Some 3) (Option.map (fun (r : Wire_wardrobe.receipt) -> r.seq) (selected back));
  let announce dataset (m : Model.t) =
    let data = Yojson.Safe.to_string (`Assoc ["type", `String "workspace_dataset_changed"; "dataset", `String dataset]) in
    let delivery = Wire_observer.decode_frame { id = None; data } in
    Update.step ~now:t1 m (Msg.Sse_event { epoch = m.epoch; event = Msg.Sse_observer_delivery delivery })
  in
  let refresh = announce "candle_shop_receipts" in
  let asking = List.filter_map (function
    | Cmd.Http_get { req = Cmd.Get_shop_receipts { generation; _ }; _ } -> Some generation
    | _ -> None) in
  let wallet, wallet_reads = announce "candle_ledger" browsed in
  Alcotest.(check bool) "ledger event still reads wallet and ledger" true
    (List.exists (function Cmd.Http_get { req = Cmd.Get_keeper_items _; _ } -> true | _ -> false) wallet_reads
     && List.exists (function Cmd.Http_get { req = Cmd.Get_candle_ledger _; _ } -> true | _ -> false) wallet_reads);
  let _, receipt_gets = List.fold_left (fun (m, gets) () ->
      let next, cmds = announce "candle_ledger" m in
      next, List.length (asking cmds) + gets)
      (wallet, List.length (asking wallet_reads)) (List.init 99 (fun _ -> ())) in
  Alcotest.(check int) "one hundred ordinary ledger events leave receipts alone" 0 receipt_gets;
  let _, closed_cmds = refresh model in
  Alcotest.(check int) "closed drawer does not read the projection" 0 (List.length (asking closed_cmds));
  let refresh_book model =
    let next, commands = refresh model in
    match asking commands with
    | [generation] -> next, generation
    | _ -> Alcotest.fail "Candle change refreshes open receipt book once"
  in
  let refreshing, refresh_generation = refresh_book browsed in
  let _, concurrent = refresh refreshing in
  Alcotest.(check bool) "same-buyer refresh keeps the selected receipt visible without a second read" true
    (selected refreshing = selected browsed && asking concurrent = []);
  let http_error status = Msg.Http_error { status; body = ""; api_error = None } in
  let failed = reply refreshing refresh_generation (Error (http_error 500)) in
  Alcotest.(check bool) "HTTP 500 keeps the selected receipt and a stale observation" true
    (selected failed = selected browsed &&
     match book failed with
     | Some { receipts = Observed.Value { data; freshness = Stale; reading = Read_failed _; _ }; _ } ->
         data = purchases.rows
     | Some _ | None -> false);
  let retrying, retry_generation = refresh_book failed in
  let new_purchases = Result.get_ok (decode target.keeper [row 9 "crown" "0"; free; paid]) in
  let recovered = reply retrying retry_generation (Ok new_purchases) in
  Alcotest.(check bool) "success replaces the stale data and retains receipt identity" true
    (selected recovered = selected browsed &&
     match book recovered with
     | Some { receipts = Observed.Value { data; freshness = Fresh; reading = Idle; _ }; _ } ->
         data = new_purchases.rows
     | Some _ | None -> false);
  let refreshing, refresh_generation = refresh_book recovered in
  List.iter (fun status ->
    let denied = reply refreshing refresh_generation (Error (http_error status)) in
    Alcotest.(check bool) "authority refusal clears private receipts and selection" true
      (selected denied = None &&
       match book denied with
       | Some { receipts = Observed.Failed _; selected_receipt = None; _ } -> true
       | Some _ | None -> false)) [401; 403];
  let demoted, _ = Update.step ~now:t1 refreshing
    (Msg.Http_reply { epoch = refreshing.epoch; reply = Msg.Reply_auth_whoami (Error (Msg.startup_probe_error (http_error 403))) }) in
  Alcotest.(check bool) "demotion withdraws the book and discards the old request's success" true
    (book demoted = None &&
     book (http_reply demoted ~epoch:refreshing.epoch refresh_generation (Ok new_purchases)) = None);
  (* #56897: a receipt event that arrives while the open read is out is
     deferred. When that read settles with an older rebuilding 503, the
     deferred event still brings exactly one fresh read. *)
  let rebuilding =
    Msg.Http_error { status = 503; body = {|{"error":"candle_receipts_rebuilding"}|}; api_error = None } in
  let fresh_open, open_generation = open_book model in
  let notified, notified_cmds = refresh fresh_open in
  Alcotest.(check int) "the event waits for the read that is out" 0
    (List.length (asking notified_cmds));
  let settle_with (m : Model.t) generation result =
    Update.step ~now:t1 m
      (Msg.Http_reply { epoch = m.epoch;
        reply = Msg.Reply_shop_receipts { target; generation; before_seq = None; result } }) in
  let rebuilt, after_503 = settle_with notified open_generation (Error rebuilding) in
  let again = match asking after_503 with
    | [generation] -> generation
    | _ -> Alcotest.fail "the older 503 must consume the deferred event with one read" in
  let _, after_second_503 = settle_with rebuilt again (Error rebuilding) in
  Alcotest.(check int) "a second 503 with no newer event asks nothing more" 0
    (List.length (asking after_second_503));
  let denied_open, denied_generation = open_book model in
  let denied_notified, _ = refresh denied_open in
  let _, after_denial = settle_with denied_notified denied_generation (Error (http_error 403)) in
  Alcotest.(check int) "an access denial is not retried by the deferred event" 0
    (List.length (asking after_denial));
  let missed, missed_cmds = Update.step ~now:t1 browsed (Msg.Stream_gap 1) in
  Alcotest.(check bool) "a missed notice reads the open book again and leaves what is open" true
    (List.length (asking missed_cmds) = 1
     && selected missed = selected browsed && missed.work.preview_item = Some item);
  let closed, _ = press browsed "%" in
  let reopened, next_generation = open_book closed in
  Alcotest.(check bool) "reopen reads again, late reply cannot resurrect old purchases" true
    (next_generation > generation && selected (reply reopened generation (Ok purchases)) = None);
  let left, _ = press loaded "]" in
  Alcotest.(check bool) "leaving the wardrobe clears private purchases" true (left.work.receipt_book = None)

let test_keeper_wardrobe_previews_are_scoped_and_read_only () =
  let keeper, target, model, item, account = keeper_wardrobe_fixture () in
  let model = { model with work = { model.work with wardrobe_generation = 2;
    wardrobe = Some (target, Observed.known ~observed_at:t0 (Wire_wardrobe.Ready account)) }} in
  let gift_commands m =
    let _, commands = Update.step ~now:t1 m (Msg.Key_event (char_key "*")) in
    commands |> List.filter_map (function
      | Cmd.Open_keeper_gift_windows keeper -> Some keeper
      | _ -> None)
  in
  Alcotest.(check (list string)) "open this Keeper’s gift windows" [keeper] (gift_commands model);
  Alcotest.(check (list string)) "other tabs do not open gift windows" []
    (gift_commands { model with fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory model.fleet });
  let step model = Update.step ~now:t1 model (Msg.Key_event (char_key ">")) in
  let preview, commands = step model in
  Alcotest.(check bool) "trial chooses an unowned item" true (preview.work.preview_item = Some item);
  Alcotest.(check bool) "trial sends no transaction" false
    (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands);
  Alcotest.(check bool) "observed wallet and equipment survive a trial" true
    (Observed.to_option (Work_store.wardrobe_for target preview.work) = Some (Wire_wardrobe.Ready account));
  let style m = fst (Update.step ~now:t1 m (Msg.Key_event (char_key "S"))) in
  let classic = style preview in
  let gothic = style classic in
  let gore = style gothic in
  Alcotest.(check bool) "style key cycles independently of the trial and wallet" true
    (classic.work.portrait_style = Some Keeper_portrait_style.Classic
     && gothic.work.portrait_style = Some Keeper_portrait_style.Gothic
     && gore.work.portrait_style = Some Keeper_portrait_style.Gore
     && (style gore).work.portrait_style = None
     && gore.work.preview_item = Some item && gore.work.wardrobe = preview.work.wardrobe);
  Alcotest.(check bool) "stepping the outfit preserves its rendering style" true
    ((fst (step gothic)).work.portrait_style = Some Keeper_portrait_style.Gothic);
  Alcotest.(check bool) "another workspace cannot advance this Keeper's style" true
    ((Work_store.cycle_wardrobe_style { target with workspace = "/other" } gothic.work).portrait_style
     = gothic.work.portrait_style);
  let scene m = Update.step ~now:t1 m (Msg.Key_event (char_key "w")) in
  let chapel, commands = scene gothic in
  let eclipse, _ = scene chapel in
  let restored, _ = scene eclipse in
  Alcotest.(check bool) "scene key preserves style, try-on and wallet and cycles back to portrait" true
    (chapel.work.wardrobe_scene = Some Keeper_portrait_scene.Chapel
     && eclipse.work.wardrobe_scene = Some Keeper_portrait_scene.Eclipse
     && restored.work.wardrobe_scene = None
     && eclipse.work.preview_item = Some item
     && eclipse.work.portrait_style = gothic.work.portrait_style
     && eclipse.work.wardrobe = gothic.work.wardrobe);
  Alcotest.(check bool) "changing scene sends no transaction" false
    (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands);
  Alcotest.(check bool) "styling or trying an item returns to its native portrait" true
    ((style chapel).work.wardrobe_scene = None && (fst (step chapel)).work.wardrobe_scene = None);
  let manifest = commands |> List.find_map (function
    | Cmd.Http_get {req = Cmd.Get_memory_scene request; _} -> Some request
    | _ -> None) |> Option.get in
  let revision = String.make 64 'a' in
  let edition : Wire_wardrobe.scene_edition = {
    revision; source_revision = String.make 64 'c'; moment_ms = 1_796_380_199_000; refresh_after_ms = 1_000 } in
  let pinned = {manifest with moment = Some edition.moment_ms} in
  let scene_query path field = Uri.get_query_param (Uri.of_string path) field in
  let moment_paths =
    [ Cmd.get_request_path (Cmd.Get_memory_scene pinned);
      Cmd.post_request_path (Cmd.Post_memory_scene (pinned, revision));
      Cmd.get_request_path (Cmd.Get_memory_scene_image (pinned, revision)) ] in
  Alcotest.(check bool) "capture, rendering and thumbnail URLs carry the proper moment and workspace" true
    (scene_query (Cmd.get_request_path (Cmd.Get_memory_scene manifest)) "moment" = None
     && List.for_all (fun path ->
       scene_query path "moment" = Some (string_of_int edition.moment_ms)
       && scene_query path "expected_workspace" = Some target.workspace) moment_paths);
  let reply current r = Update.step ~now:t1 current (Msg.Http_reply { epoch = current.epoch; reply = r }) in
  let painting, writes = reply chapel (Msg.Reply_memory_scene (manifest, Ok (Wire_wardrobe.Scene_missing edition))) in
  Alcotest.(check bool) "scene opening captures a fresh moment, generation pins the returned one" true
    (manifest.moment = None && List.exists (function Cmd.Http_post {req = Cmd.Post_memory_scene (held, rev); _} ->
       held = pinned && rev = revision && held.target = target | _ -> false) writes);
  let pixels = Masc_tui_term.Png_decode.{width = 1; height = 1; rgba = Bytes.of_string "\050\051\052\255"} in
  let fetching, pending = reply painting (Msg.Reply_memory_scene (pinned, Ok (Wire_wardrobe.Scene_ready edition))) in
  Alcotest.(check bool) "only the pinned current image is fetched" true
    (List.exists (function Cmd.Http_get {req = Cmd.Get_memory_scene_image (held, rev); _} ->
       held = pinned && rev = revision | _ -> false) pending);
  let visible, _ = reply fetching (Msg.Reply_memory_scene_image (pinned, revision, Ok pixels)) in
  let shows m = Option.bind m.Model.work.memory_scene (fun (_, state) -> state.shown) in
  Alcotest.(check bool) "decoded server pixels reach the selected wardrobe" true
    (shows visible = Some Work_store.{edition; pixels});
  let refreshed, reads = Update.step ~now:t1 visible (Msg.Sse_event {epoch = visible.epoch;
    event = Sse_observer_delivery {cursor = None; decoded = Event (Dataset_changed { dataset = `Memory_health; keeper = Some keeper })}}) in
  let read_scene cmds = List.find_map (function Cmd.Http_get {req = Cmd.Get_memory_scene r; _} -> Some r
      | _ -> None) cmds in
  let expired = {edition with refresh_after_ms = 0} in
  let stale m req = reply m (Msg.Reply_memory_scene (req, Ok (Wire_wardrobe.Scene_missing expired))) in
  let recaptured, recapture_cmd = stale chapel manifest in
  let current = Option.get (read_scene recapture_cmd) in
  let _, repeated_expiry = stale recaptured current in
  let posts cmds = List.exists (function Cmd.Http_post {req = Cmd.Post_memory_scene _; _} -> true
    | _ -> false) cmds in
  let recheck model msg =
    let model, reads = Update.step ~now:t1 model msg in
    let held = Option.get (read_scene reads) in
    Alcotest.(check bool) "recheck preserves the selected moment" true (held.moment = pinned.moment);
    reply model (Msg.Reply_memory_scene (held, Ok (Wire_wardrobe.Scene_missing edition))) in
  let competing = Msg.Http_error {status=409; body={|{"error":"generation_in_progress"}|}; api_error=None} in
  let after err =
    let model, _ = reply painting (Msg.Reply_memory_scene (pinned, Error err)) in
    let now = Option.get (Memory_scene_view.deadline model) in
    let poll, reads = Memory_scene_view.tick ~now model in
    reply poll (Msg.Reply_memory_scene (Option.get (read_scene reads), Ok (Wire_wardrobe.Scene_missing edition))) in
  let retryable, poll_cmds = after competing in
  let passive = Msg.Sse_event {epoch=painting.epoch; event=Sse_observer_delivery
    {cursor=None; decoded=Event (Dataset_changed { dataset = `Memory_health; keeper = Some keeper })}} in
  let still_retryable, passive_cmds = recheck retryable passive in
  let retry_key = Msg.Key_event (char_key "r") in
  let busy = Msg.Http_error {status=409; body={|{"error":"provider_account_busy"}|}; api_error=None} in
  let refused, immediate = reply painting (Msg.Reply_memory_scene (pinned, Error busy)) in
  let _, resubmitted = recheck refused retry_key in
  Alcotest.(check bool) "a busy account refused before dispatch can retry the same edition" true
    (not (posts immediate) && List.filter_map (function
       | Cmd.Http_post {req = Cmd.Post_memory_scene (held, rev); _} -> Some (held.moment, rev)
       | _ -> None) resubmitted = [pinned.moment, revision]);
  (* #56950: a passive reread after the busy refusal finds the edition
     missing; it shows the refusal again and waits for the explicit retry. *)
  let busy_reread, busy_passive_cmds = recheck refused passive in
  let _, busy_retried = recheck busy_reread retry_key in
  Alcotest.(check bool) "a busy refusal waits through a passive reread for one explicit retry" true
    (not (posts busy_passive_cmds)
     && (match busy_reread.work.memory_scene with
         | Some (_, {phase = Work_store.Scene_error _; _}) -> true
         | Some _ | None -> false)
     && List.filter_map (function
          | Cmd.Http_post {req = Cmd.Post_memory_scene (held, rev); _} -> Some (held.moment, rev)
          | _ -> None) busy_retried = [pinned.moment, revision]);
  let _, manual = recheck still_retryable retry_key in
  let pinned_posts = List.filter_map (function
    | Cmd.Http_post {req=Cmd.Post_memory_scene (held, rev); _} -> Some (held.moment, rev)
    | _ -> None) manual in
  Alcotest.(check bool) "missing after a competing draw waits through passive reads for one explicit retry" true
    (not (posts poll_cmds) && not (posts passive_cmds) && pinned_posts = [pinned.moment, revision]);
  let uncertain, _ = after (Msg.Transport (Health.Other_io "lost reply")) in
  let uncertain, unattended = recheck uncertain passive in
  let _, manual_check = recheck uncertain retry_key in
  Alcotest.(check bool) "a lost draw reply only rechecks the receipt, including when requested" true
    (not (posts unattended) && not (posts manual_check));
  Alcotest.(check bool) "expired fresh capture retries once without ever generating the old quarter" true
    (current.moment = None && current.generation > manifest.generation && not (posts recapture_cmd)
     && read_scene repeated_expiry = None && not (posts repeated_expiry));
  let second_request = Option.get (read_scene reads) in
  Alcotest.(check bool) "an observer notification rechecks the pinned visit" true
    (second_request.generation > manifest.generation && second_request.moment = pinned.moment);
  List.iter (fun code ->
    let reason = Msg.Http_error {status = 503; body = Yojson.Safe.to_string (`Assoc ["error", `String code]); api_error = None} in
    let unavailable, cmds = reply refreshed (Msg.Reply_memory_scene (second_request, Error reason)) in
    let later = Clock.Mono.after_ms t1 1200 in
    let _, ticks = Update.step ~now:later unavailable (Msg.Tick {wall_unix = 0.}) in
    Alcotest.(check bool) "an unavailable generator drops the raster and suspends timed captures" true
      (shows unavailable = None && not (posts cmds) && read_scene ticks = None);
    let resumed, reads = Update.step ~now:later unavailable (Msg.Sse_event {epoch = unavailable.epoch;
      event = Sse_observer_delivery {cursor = None; decoded = Event Runtime_config_changed}}) in
    let available = Option.get (read_scene reads) in
    let _, writes = reply resumed (Msg.Reply_memory_scene (available, Ok (Wire_wardrobe.Scene_missing edition))) in
    Alcotest.(check bool) "restoring the painter captures a new visit before dispatch" true
      (available.moment = None && posts writes))
    ["generator_unavailable"; "personal_generator_unavailable"];
  let _, assigned = Update.step ~now:t1 visible (Msg.Sse_event {epoch = visible.epoch;
    event = Sse_observer_delivery {cursor = None; decoded = Event (Keeper_roster_changed (Some keeper))}}) in
  Alcotest.(check bool) "Keeper assignment changes revalidate the painter" true (Option.is_some (read_scene assigned));
  let again, same_reads = reply refreshed (Msg.Reply_memory_scene (second_request, Ok (Wire_wardrobe.Scene_ready edition))) in
  Alcotest.(check bool) "unchanged revision reuses authorized decoded pixels" true
    (shows again = shows visible &&
     not (List.exists (function Cmd.Http_get {req = Cmd.Get_memory_scene_image _; _} -> true | _ -> false) same_reads));
  let next = {edition with revision = String.make 64 'b'; moment_ms = edition.moment_ms + 1000} in
  let transient = Msg.Http_error {status = 503; body = {|{"error":"generator_temporarily_unavailable"}|}; api_error = None} in
  let waiting, immediate = reply painting (Msg.Reply_memory_scene (pinned, Error transient)) in
  let _, before_due = Update.step ~now:(Clock.Mono.after_ms t1 999) waiting (Msg.Tick {wall_unix = 0.}) in
  let retrying, at_due = Update.step ~now:(Clock.Mono.after_ms t1 1000) waiting (Msg.Tick {wall_unix = 0.}) in
  let new_visit = Option.get (read_scene at_due) in
  let _, retry = reply retrying (Msg.Reply_memory_scene (new_visit, Ok (Wire_wardrobe.Scene_missing next))) in
  Alcotest.(check bool) "a pre-dispatch refusal keeps the next scheduled capture and sends its new revision" true
    (not (posts immediate) && read_scene before_due = None && new_visit.moment = None
     && List.exists (function Cmd.Http_post {req = Cmd.Post_memory_scene (held, rev); _} ->
          held.moment = Some next.moment_ms && rev = next.revision | _ -> false) retry);
  let _, early = Update.step ~now:(Clock.Mono.after_ms t1 999) again (Msg.Tick {wall_unix = 0.}) in
  Alcotest.(check bool) "display ticks do not ask the painter before the next server boundary" true (read_scene early = None);
  let roll, at_boundary = Update.step ~now:(Clock.Mono.after_ms t1 1000) again (Msg.Tick {wall_unix = 0.}) in
  let capture = Option.get (read_scene at_boundary) in
  let rolling, new_draws = reply roll (Msg.Reply_memory_scene (capture, Ok (Wire_wardrobe.Scene_missing next))) in
  Alcotest.(check bool) "quarter hour captures a fresh moment while the approved painting remains on view" true
    (capture.moment = None && shows rolling = shows visible && List.exists (function
       | Cmd.Http_post {req = Cmd.Post_memory_scene (held, rev); _} -> held.moment = Some next.moment_ms && rev = next.revision
       | _ -> false) new_draws);
  let focus m now sequence =
    let module Input = Masc_tui_term.Input_decoder in
    match Input.feed_string (Input.create ()) sequence with
    | [Input.Focus_in] -> Update.step ~now m (Msg.Terminal_focus true)
    | [Input.Focus_out] -> Update.step ~now m (Msg.Terminal_focus false)
    | _ -> Alcotest.fail "expected a terminal focus report" in
  let background, _ = focus again t1 "\x1b[O" in
  let hidden, hidden_tick = Update.step ~now:(Clock.Mono.after_ms t1 1001) background (Msg.Tick {wall_unix = 0.}) in
  let hidden_open, _ = focus chapel t1 "\x1b[O" in
  let _, hidden_reply = reply hidden_open (Msg.Reply_memory_scene (manifest, Ok (Wire_wardrobe.Scene_missing edition))) in
  let _, hidden_event = Update.step ~now:t1 hidden (Msg.Sse_event {epoch = hidden.epoch;
    event = Sse_observer_delivery {cursor = None; decoded = Event (Dataset_changed { dataset = `Memory_health; keeper = Some keeper })}}) in
  let _, quick_return = focus background (Clock.Mono.after_ms t1 100) "\x1b[I" in
  let back, late_return = focus hidden (Clock.Mono.after_ms t1 1002) "\x1b[I" in
  Alcotest.(check bool) "background terminal preserves the room but emits no metadata or model requests across a quarter" true
    (hidden.work.wardrobe_scene = again.work.wardrobe_scene && shows hidden = None
     && Memory_scene_view.deadline hidden = None && not (Memory_scene_view.has_visible_painting hidden)
     && List.for_all (fun cmds -> read_scene cmds = None && not (posts cmds)) [hidden_tick; hidden_reply; hidden_event]);
  Alcotest.(check bool) "returning before rollover rechecks the pin; after rollover captures a fresh moment" true
    ((Option.get (read_scene quick_return)).moment = pinned.moment && back.work.wardrobe_scene = again.work.wardrobe_scene
     && (Option.get (read_scene late_return)).moment = None);
  let away_drawing, _ = focus painting t1 "\x1b[O" in
  let returned, resume_cmd = focus away_drawing (Clock.Mono.after_ms t1 1002) "\x1b[I" in
  let pending_pin = Option.get (read_scene resume_cmd) in
  let _, ambiguous = stale returned pending_pin in
  let old_response, _ = reply returned (Msg.Reply_memory_scene (pinned, Ok (Wire_wardrobe.Scene_ready edition))) in
  Alcotest.(check bool) "foreground rechecks an outstanding paid pin across rollover and ignores its old reply" true
    (pending_pin.moment = pinned.moment && pending_pin.generation > pinned.generation
     && not (posts resume_cmd) && not (posts ambiguous) && old_response.work.memory_scene = returned.work.memory_scene);
  let changed_edition = {edition with source_revision = String.make 64 'd'; revision = next.revision} in
  let changed, _ = reply refreshed (Msg.Reply_memory_scene (second_request, Ok (Wire_wardrobe.Scene_missing changed_edition))) in
  Alcotest.(check bool) "a different memory source drops previous pixels immediately" true (shows changed = None);
  let retired = Msg.Http_error {status=410; body={|{"error":"scene_moment_retired"}|}; api_error=None} in
  let lost, lost_cmds = reply fetching (Msg.Reply_memory_scene_image (pinned, revision, Error retired)) in
  let recovery = Option.get (read_scene lost_cmds) in
  Alcotest.(check bool) "eviction releases the old pin and asks for the current visit" true
    (recovery.moment = None && shows lost = None);
  let delayed, _ = reply refreshed (Msg.Reply_memory_scene_image (pinned, revision, Ok pixels)) in
  Alcotest.(check bool) "late artwork cannot replace a new revision or another Keeper" true
    (delayed.work.memory_scene = refreshed.work.memory_scene &&
     (fst (reply eclipse (Msg.Reply_memory_scene_image (pinned, revision, Ok pixels)))).work.memory_scene = eclipse.work.memory_scene);
  Alcotest.(check bool) "another workspace cannot change the current scene" true
    ((Work_store.cycle_wardrobe_scene { target with workspace = "/other" } chapel.work).wardrobe_scene
     = chapel.work.wardrobe_scene);
  let request m = Update.step ~now:t1 m (Msg.Key_event (char_key "R")) in
  let attachment : Wire_attachment.t = {
    id = "att_draft"; attachment_id = "att_draft"; sha256 = None;
    url = "/api/v1/attachments/att_draft"; mime_type = "text/plain";
    kind = Kind_document; bytes = 1; width = None; height = None;
    filename = Some "note.txt"; origin = None; retention = None } in
  let prior = "@beta keep this note" in
  let drafts = preview.drafts
    |> Drafts.set_active_keeper keeper
    |> Drafts.set_current_text prior
    |> Drafts.add_attachment ~keeper attachment
    |> Drafts.inc_uploading ~keeper
    |> Drafts.set_active_keeper "beta"
    |> Drafts.set_current_text "another draft" in
  let with_account wallet =
    { preview with lang = Say.Lang_en; drafts; work = { preview.work with
      wardrobe = Some (target, Observed.known ~observed_at:t0 (Wire_wardrobe.Ready wallet)) } } in
  let worn = Keeper_portrait_item.preview item account.equipment in
  let free = { account with balance_milli = 0; equipment = worn;
    catalog = [{ item; price_milli = Some 0 }] } in
  let ready = with_account free in
  let chat, commands = request ready in
  let draft = Drafts.current_draft chat.drafts in
  let purchase = "Please buy crown for at most 0 milli-Candle and equip it in the head slot." in
  Alcotest.(check string) "free, unowned displayed item retains its zero cap and slot"
    (purchase ^ "\n\n" ^ prior) draft.text;
  Alcotest.(check bool) "explicit request opens the selected Keeper's editable draft without sending" true
    (chat.fleet.keeper_dive_tab = Nav.Keeper_chat && chat.drafts.active_keeper = Some keeper
     && chat.drafts.focused && draft.attachments = [attachment] && draft.uploading_count = 1
     && (Drafts.draft_for ~keeper:"beta" chat.drafts).text = "another draft"
     && chat.drafts.pending_txs = [] && chat.work.wardrobe = ready.work.wardrobe
     && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands));
  let repeated, _ = request { ready with drafts = Drafts.set_focus false chat.drafts } in
  Alcotest.(check string) "reopening the request keeps a single copy"
    draft.text (Drafts.current_draft repeated.drafts).text;
  let edited = drafts |> Drafts.set_active_keeper keeper
    |> Drafts.set_current_text (prior ^ "\n" ^ purchase) in
  let moved, _ = request { ready with drafts = edited } in
  Alcotest.(check string) "a repeated request ahead of a leading mention targets this Keeper"
    draft.text (Drafts.current_draft moved.drafts).text;
  let owned, _ = request (with_account { account with owned = [item] }) in
  Alcotest.(check string) "owned item requests only equipping"
    ("Please equip crown in the head slot.\n\n" ^ prior) (Drafts.current_draft owned.drafts).text;
  let stale = { ready with work = { ready.work with wardrobe =
    Option.map (fun (held, obs) -> held, Observed.invalidate obs) ready.work.wardrobe } } in
  let wrong = { ready with work = { ready.work with wardrobe =
    Option.map (fun (_, obs) -> { target with workspace = "/other" }, obs) ready.work.wardrobe } } in
  List.iter (fun m -> let next, _ = request m in
    Alcotest.(check bool) "ineligible or unauthorized preview leaves every draft intact" true
      (next.drafts = drafts && next.fleet.keeper_dive_tab = Nav.Keeper_work_sandbox))
    [with_account account; with_account { account with catalog = [{item; price_milli = None}] };
     with_account { free with owned = [item] }; stale; wrong; { ready with auth_session = Rbac.player_session }];
  let quick_chat, _ = Update.step ~now:t1 ready (Msg.Key_event (char_key "c")) in
  Alcotest.(check string) "ordinary quick chat opens the existing draft untouched"
    prior (Drafts.current_draft quick_chat.drafts).text;
  let after_old_reply, _ = Update.step ~now:t2 preview (Msg.Http_reply {
    epoch = preview.epoch; reply = Msg.Reply_keeper_items { target; generation = 1; result = Ok (Wire_wardrobe.Off (Keeper_portrait_equipment.Ready account.equipment)) } }) in
  Alcotest.(check bool) "old read cannot replace displayed account" true
    (Observed.to_option (Work_store.wardrobe_for target after_old_reply.work) = Some (Wire_wardrobe.Ready account));
  Alcotest.(check bool) "catalog wraps back to the observed outfit" true
    ((fst (step after_old_reply)).work.preview_item = None)

let test_candle_ledger_failures_preserve_only_observed_data () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let roster_summary =
    Wire_keepers_roster.Candle_ready
      { issued_milli = "10000"; burned_milli = "2500"; circulating_milli = "7500" }
  in
  let on_candle =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work };
      fleet = { m0.fleet with candle_summary_fallback = Some roster_summary };
      work = Work_store.set_tab Nav.Work_candle_scorecard m0.work;
    }
  in
  let reads ?(force = false) model =
    View_fetches.fetches_for_current_view ~force model
    |> List.exists (function
         | Cmd.Http_get { req = Cmd.Get_candle_ledger _; _ } -> true
         | _ -> false)
  in
  let reply ~now (model : Model.t) result =
    Update.step ~now model
      (Msg.Http_reply { epoch = model.epoch; reply = Msg.Reply_candle_ledger result })
    |> fst
  in
  let unavailable =
    Error (Msg.Http_error { status = 404; body = "not found"; api_error = None })
  in
  Alcotest.(check bool) "the Candle tab asks for the ledger" true (reads on_candle);
  let first_failure = reply ~now:t0 on_candle unavailable in
  Alcotest.(check bool) "the roster summary never becomes a successful ledger" true
    (match first_failure.work.candle_ledger with
     | Observed.Failed { retryable = false; _ } -> true
     | _ -> false);
  let ledger : Wire_candle.candle_ledger =
    {
      ledger_state = Wire_candle.Ledger_present;
      total_events = 12;
      balance_error = None;
      policy_configuration = Wire_candle.Configuration_enabled;
      pricing_mode = "fixed";
      half_life = Wire_candle.Half_life_off;
      issued_milli = "10000";
      burned_milli = "2500";
      circulating_milli = "7500";
      total_supply_milli = "7500";
      active_keepers = 1;
      diagnostics =
        { unattributed_count = 1; backlog_fenced_count = 0;
          zero_linked_tasks_goals = 0; held_windows_count = 0 };
      balances = [];
      recent_events = [];
    }
  in
  let loaded = reply ~now:t1 first_failure (Ok ledger) in
  let after_failure = reply ~now:t2 loaded unavailable in
  let failed_read (m : Model.t) = Observed.read_failure m.work.candle_ledger in
  Alcotest.(check bool) "both first and later 404s report a failed ledger read" true
    (List.for_all
       (fun m -> match failed_read m with
        | Some { retryable = false; _ } -> true
        | Some _ | None -> false)
       [ first_failure; after_failure ]);
  Alcotest.(check bool) "a successful read clears the failure" true
    (Option.is_none (failed_read loaded));
  Alcotest.(check bool) "a 404 keeps the original ledger, marked stale" true
    (match after_failure.work.candle_ledger with
     | Observed.Value
         { data; observed_at; freshness = Observed.Stale;
           reading = Observed.Read_failed { retryable = false; _ } } ->
         data = ledger && Clock.Mono.equal observed_at t1
     | _ -> false);
  List.iter
    (fun model ->
      Alcotest.(check bool) "404 stops automatic reads" false (reads model);
      Alcotest.(check bool) "explicit refresh retries the ledger" true
        (reads ~force:true model))
    [ first_failure; after_failure ];
  let retry = reply ~now:t2 loaded (Error (Msg.Transport (Health.Other_io "connection lost"))) in
  Alcotest.(check bool) "transport failure permits retry" true (reads retry)

let test_keeper_lifecycle_and_addon_crud_requests () =
  (* 1. Exact wire paths and JSON bodies for Keeper Lifecycle & Lane-Addon CRUD *)
  let expected_workspace : Wire_common.expected_workspace =
    { base_path = "/repo"; masc_root = "/repo/.masc" } in
  let boot_req =
    Cmd.Post_keeper_lifecycle
      {
        keeper = "alpha";
        op = Wire_keeper_lifecycle.Keeper_boot;
        expected_workspace;
        req_seq = 1;
        modal_submission_id = None;
      }
  in
  Alcotest.(check string) "keeper boot path" "/api/v1/keepers/alpha/boot"
    (Cmd.post_request_path boot_req);
  Alcotest.(check bool) "keeper boot preserves the workspace" true
    (Yojson.Safe.Util.member "expected_workspace" (Cmd.post_request_body boot_req)
      = Wire_common.encode_expected_workspace expected_workspace);
  let resume_req =
    Cmd.Post_keeper_lifecycle
      {
        keeper = "alpha";
        op = Wire_keeper_lifecycle.Keeper_resume { operator_operation_id = "op-42" };
        expected_workspace;
        req_seq = 2;
        modal_submission_id = None;
      }
  in
  Alcotest.(check string) "keeper directive path"
    "/api/v1/keepers/alpha/directive"
    (Cmd.post_request_path resume_req);
  let data = Cmd.post_request_body resume_req in
  Alcotest.(check bool) "resume binds the operation to the workspace" true
    Yojson.Safe.Util.(member "action" data = `String "resume"
                       && member "operator_operation_id" data = `String "op-42"
                       && member "expected_workspace" data = Wire_common.encode_expected_workspace expected_workspace);
  let purge_req =
    Cmd.Post_keeper_purge { keeper = "alpha"; expected_workspace; submission_id = 1 }
  in
  Alcotest.(check string) "keeper purge path" "/api/v1/dashboard/agents/purge"
    (Cmd.post_request_path purge_req);
  Alcotest.(check bool) "Keeper-only purge uses the expected workspace" true
    (Yojson.Safe.equal
       (`Assoc [ "agent_name", `String "alpha"; "expected_target_kind", `String "keeper";
                 "expected_workspace", `Assoc [ "base_path", `String "/repo"; "masc_root", `String "/repo/.masc" ] ])
       (Cmd.post_request_body purge_req));
  let attach_req =
    Cmd.Post_lane_addon_attach
      {
        manifest_path = "addons/browser/manifest.toml";
        expected_execution_revision = None;
        run_id = "run-1";
        binding = `Assoc [ ("mode", `String "local") ];
        submission_id = Some 1;
      }
  in
  Alcotest.(check string) "addon attach path" "/api/v1/lane-addons/attach"
    (Cmd.post_request_path attach_req);
  Alcotest.(check string) "addon attach JSON"
    {|{"manifest_path":"addons/browser/manifest.toml","run_id":"run-1","binding":{"mode":"local"}}|}
    (Yojson.Safe.to_string (Cmd.post_request_body attach_req));
  let detach_req = Cmd.Post_lane_addon_detach (Nav.Detach_worker "inst-1") in
  Alcotest.(check string) "addon detach path" "/api/v1/lane-addons/detach"
    (Cmd.post_request_path detach_req);
  Alcotest.(check string) "addon detach JSON" {|{"instance_id":"inst-1"}|}
    (Yojson.Safe.to_string (Cmd.post_request_body detach_req));
  let act_req =
    Cmd.Post_lane_addon_action
      {
        submission_id = 1;
        instance_id = "inst-1";
        expected_incarnation = "inst-1";
        request_id = "req-1";
        action = `Assoc [ ("action", `String "navigate") ];
      }
  in
  Alcotest.(check string) "addon action path" "/api/v1/lane-addons/actions"
    (Cmd.post_request_path act_req);
  Alcotest.(check string) "addon action JSON"
    {|{"instance_id":"inst-1","expected_incarnation":"inst-1","request_id":"req-1","action":{"action":"navigate"}}|}
    (Yojson.Safe.to_string (Cmd.post_request_body act_req));
  Alcotest.(check string) "addon asks GET path"
    "/api/v1/lane-addons/asks?include_resolved=false"
    (Cmd.get_request_path (Cmd.Get_lane_addon_asks { include_resolved = false }));
  let ask_ans_req =
    Cmd.Post_lane_addon_ask_answer
      {
        declaration_id = "decl-browser";
        ask_id = "ask-addon-1";
        answers = [ ("q1", Wire_approvals.Ask_chose [ "c1" ]) ];
      }
  in
  Alcotest.(check string) "addon ask-answer path" "/api/v1/lane-addons/ask-answer"
    (Cmd.post_request_path ask_ans_req);
  Alcotest.(check string) "addon ask-answer JSON"
    {|{"declaration_id":"decl-browser","ask_id":"ask-addon-1","answers":[{"question_id":"q1","response":{"kind":"chose","choice_ids":["c1"]}}]}|}
    (Yojson.Safe.to_string (Cmd.post_request_body ask_ans_req));
  let set_fields pairs (m : Model.t) =
    match m.inline_modal with
    | None -> Alcotest.fail "expected inline_modal open"
    | Some st ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              match List.assoc_opt f.key pairs with
              | Some v -> { f with value = v }
              | None -> f)
            st.fields
        in
        { m with inline_modal = Some { st with fields } }
  in
  (* 2. Keeper Lifecycle on 4 Keepers & Keeper_dive *)
  let ws_id : Wire_common.workspace_identity =
    {
      instance_id = Some "inst-2";
      base_path = "/repo";
      masc_root = "/repo/.masc";
      workspace_sha256 = Some "sha-ws";
    }
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let k_paused = { (sample_keeper ~health:Wire_keepers_roster.Keeper_paused "alpha") with paused = true } in
  let k_offline = { (sample_keeper ~health:Wire_keepers_roster.Keeper_offline "beta") with paused = false } in
  let k_live = sample_keeper ~health:Wire_keepers_roster.Keeper_healthy "gamma" in
  let m_keepers0 =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Keepers; sidebar_focused = false };
      server_identity = { m0.server_identity with workspace = Some ws_id };
    }
  in
  let m_keepers, _ =
    Update.step ~now:t0 m_keepers0
      (Msg.Http_reply
         {
           epoch = m_keepers0.epoch;
           reply = roster_reply (Ok (roster_of [ k_paused; k_offline; k_live ]));
         })
  in
  (* Fleet_roster.sort_roster_keepers orders this roster as:
     [0] gamma (healthy, rank 4), [1] alpha (paused, rank 5), [2] beta (offline, rank 6). *)
  (* Move to paused keeper alpha -> [a] emits Keeper_resume immediately *)
  let m_alpha, _ =
    Update.step ~now:t0 m_keepers (Msg.Key_event (key Keymap.Input.Down))
  in
  let _, resume_cmds =
    Update.step ~now:t0 m_alpha (Msg.Key_event (char_key "a"))
  in
  Alcotest.(check bool) "[a] on paused keeper emits Keeper_resume" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_keeper_lifecycle
                   {
                     keeper = "alpha";
                     op = Wire_keeper_lifecycle.Keeper_resume { operator_operation_id };
                     _;
                   };
               _;
             }
           when not (String.equal operator_operation_id "") ->
             true
         | _ -> false)
       resume_cmds);
  (* Move to offline keeper beta -> [a] emits Keeper_boot *)
  let m_beta, _ =
    Update.step ~now:t0 m_alpha (Msg.Key_event (key Keymap.Input.Down))
  in
  let _, boot_cmds = Update.step ~now:t0 m_beta (Msg.Key_event (char_key "a")) in
  Alcotest.(check bool) "[a] on offline keeper emits Keeper_boot" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_keeper_lifecycle
                   { keeper = "beta"; op = Wire_keeper_lifecycle.Keeper_boot; _ };
               _;
             } ->
             true
         | _ -> false)
       boot_cmds);
  (* Live keeper gamma is initially selected at index 0 -> [x] opens Keeper_lifecycle_form seeded with pause; destructive shutdown requires confirm *)
  let m_gamma = m_keepers in
  let m_lc_open, _ = Update.step ~now:t0 m_gamma (Msg.Key_event (char_key "x")) in
  (match m_lc_open.nav.overlay with
  | Some (Nav.Inline_action (Nav.Keeper_lifecycle_form { keeper = "gamma" })) -> ()
  | _ -> Alcotest.fail "[x] on Keepers must open Keeper_lifecycle_form");
  let m_lc_sd =
    set_fields [ ("lifecycle_action", "shutdown"); ("confirm_keeper", "") ] m_lc_open
  in
  let _, sd_blocked_cmds =
    Update.step ~now:t0 m_lc_sd (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check int) "shutdown without keeper confirmation emits no POST" 0
    (List.length sd_blocked_cmds);
  let m_lc_sd_ok =
    set_fields [ ("lifecycle_action", "shutdown"); ("confirm_keeper", "gamma") ] m_lc_open
  in
  let _, sd_cmds =
    Update.step ~now:t0 m_lc_sd_ok (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "confirmed shutdown emits Post_keeper_lifecycle(Keeper_shutdown)" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_keeper_lifecycle
                   { keeper = "gamma"; op = Wire_keeper_lifecycle.Keeper_shutdown; _ };
               _;
             } ->
             true
         | _ -> false)
       sd_cmds);
  (* A purge submission is not a completed deletion. *)
  let m_kdive =
    {
      m_gamma with
      fleet =
        m_gamma.fleet
        |> Fleet_roster.select_keeper "gamma"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
      nav =
        {
          m_gamma.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let m_purge_open, _ =
    Update.step ~now:t0 m_kdive (Msg.Key_event (char_key "d"))
  in
  (match m_purge_open.nav.overlay with
  | Some (Nav.Inline_action (Nav.Keeper_purge_confirm { keeper = "gamma" })) -> ()
  | _ -> Alcotest.fail "[d] in Keepers Focus Mode must open Keeper_purge_confirm");
  let m_purge_filled =
    set_fields [ ("confirm_purge_keeper", "gamma") ] m_purge_open
  in
  let m_purge_submitting, purge_cmds =
    Update.step ~now:t0 m_purge_filled (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "confirmed purge emits Post_keeper_purge" true
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_keeper_purge { keeper = "gamma"; _ }; _ } ->
             true
         | _ -> false)
       purge_cmds);
  let submission_id = (Option.get m_purge_submitting.inline_modal).submission_id in
  let receipt id kind =
    `Assoc ([ "ok", `Bool true; "accepted", `Bool true; "target_kind", `String "keeper";
              "keeper_name", `String id; "operation_id", `String "op-gamma" ] @ kind)
  in
  let answer submission_id json =
    let result = Wire_keeper_lifecycle.decode_keeper_purge ~keeper:"gamma" json
        |> Result.map_error (fun detail -> Msg.Decode_error detail) in
    Update.step ~now:t1 m_purge_submitting
      (Msg.Http_reply { epoch = m_purge_submitting.epoch;
         reply = Msg.Reply_keeper_purge { keeper = "gamma"; submission_id; result } })
  in
  let accepted = receipt "gamma" [] in
  List.iter (fun json ->
      let uncertain, cmds = answer submission_id json in
      Alcotest.(check bool) "unconfirmed deletion keeps the form and never retries" true
        (uncertain.nav.zoomed && Option.is_some (Option.get uncertain.inline_modal).error
         && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)))
    [ `Assoc [ "ok", `Bool true ]; receipt "other" [];
      receipt "gamma" [ "operation_kind", `String "unknown" ];
      `Assoc [ "ok", `Bool true; "accepted", `Bool false; "target_kind", `String "agent" ] ];
  let old, _ = answer (submission_id - 1) accepted in
  Alcotest.(check bool) "a different submission cannot close this form" true
    (Option.get old.inline_modal).submitting;
  let m_purged, purged_cmds = answer submission_id accepted in
  let configured, _ =
    answer submission_id (receipt "gamma" [ "operation_kind", `String "configuration_removal" ])
  in
  List.iter (fun (after : Model.t) ->
      Alcotest.(check bool) "acceptance closes the confirmation but keeps focus and drafts" true
        (Option.is_none after.inline_modal && Option.is_none after.nav.overlay
         && after.nav.zoomed && after.drafts == m_purge_submitting.drafts
         && Option.exists (fun (toast : Model.toast) -> toast.level = Model.Toast_info) after.toast))
    [ m_purged; configured ];
  Alcotest.(check bool) "accepted purge refreshes the roster in the current epoch" true
    (List.exists
       (function
         | Cmd.Http_get { epoch; req } ->
             Epoch.equal epoch m_purge_submitting.epoch
             && String.equal (Cmd.get_request_path req) Wire_keepers_roster.dashboard_keepers_path
         | _ -> false)
       purged_cmds);
  (* 3. Lane-Addon CRUD & Asks on 5 Runtime > Addons & Browser *)
  let m_addons0 =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Runtime; sidebar_focused = false };
      runtime = Runtime_state.set_tab Nav.Runtime_addons_browser m0.runtime;
    }
  in
  let addon_fetches =
    View_fetches.fetches_for_current_view ~force:true m_addons0
  in
  Alcotest.(check bool) "Runtime_addons_browser fetches Get_lane_addon_asks" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_lane_addon_asks _; _ } -> true
         | _ -> false)
       addon_fetches);
  let sample_inst : Wire_lane_addons.addon_instance =
    {
      runtime_presence = Wire_lane_addons.Addon_live;
      instance_id = "inst-browser-1";
      addon_id = "browser-ego";
      title = "Browser Addon";
      revision = "rev-1";
      phase = Wire_lane_addons.Addon_observing;
      execution_kind = Some "worker";
      resolved_image = None;
      observation_seq = 1;
      rows_count = 3;
      observation_pending = false;
      visibility_kind = Some "shared";
      visibility_keeper = None;
      host_cycles = Some 1;
      host_waiting_count = 0;
      host_issue_kind = None;
      action_selector = Masc_tui_core.Nav.Action_choices
        [ {action_field="action_id"; action_value="request_preview"};
          {action_field="action_id"; action_value="disconnect"} ];
      config_declaration_id = Some "decl-browser";
    }
  in
  let addon_snap : Wire_lane_addons.lane_addons_snapshot =
    {
      configuration_complete = true;
      declarations =
        [ { id = "decl-browser"; title = sample_inst.title; enabled = true;
            source_path = "browser.toml"; source_revision = "s1"; desired_revision = "d1";
            applied_revision = Some "d1"; instance_id = Some sample_inst.instance_id;
            application_kind = Applied; application_messages = []; advertises_page = false;
            ui_category = Some "browser" } ];
      instances = [ sample_inst ];
      issues = [];
    }
  in
  let addon_ask : Wire_lane_addons.lane_addon_ask_row =
    {
      declaration_id = "decl-browser";
      title = "Browser Setup";
      ask_id = "ask-addon-1";
      asked_at = 100.0;
      context = Some "Allow host profile";
      study = None; study_notes = [];
      asked_for = None;
      questions =
        [
          {
            question_id = "q1";
            header = "Profile";
            prompt = "Choose browser profile";
            mode = Wire_approvals.Ask_single;
            allow_free_text = false;
            free_text_hint = None;
            choices =
              [
                { choice_id = "default"; label = "Default"; description = None };
                { choice_id = "isolated"; label = "Isolated"; description = None };
              ];
          };
        ];
      resolution = Wire_approvals.Ask_open;
    }
  in
  let m_addons1, _ =
    Update.step ~now:t0 m_addons0
      (Msg.Http_reply
         { epoch = m_addons0.epoch; reply = Msg.Reply_lane_addons (Ok addon_snap) })
  in
  let m_addons, _ =
    Update.step ~now:t0 m_addons1
      (Msg.Http_reply
         {
           epoch = m_addons1.epoch;
           reply = Msg.Reply_lane_addon_asks (Ok [ addon_ask ]);
         })
  in
  (* [n] opens Addon_attach_form and emits Post_lane_addon_attach *)
  let m_att_open, _ = Update.step ~now:t0 m_addons (Msg.Key_event (char_key "n")) in
  (match m_att_open.nav.overlay with
  | Some (Nav.Inline_action Nav.Addon_attach_form) -> ()
  | _ -> Alcotest.fail "[n] on Runtime_addons_browser must open Addon_attach_form");
  let m_att_filled =
    set_fields
      [
        ("addon_manifest_path", "addons/browser/manifest.toml");
        ("addon_run_id", "run-99");
        ("addon_binding_json", {|{"headless":false}|});
      ]
      m_att_open
  in
  let _, att_cmds =
    Update.step ~now:t0 m_att_filled (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Addon_attach_form emits Post_lane_addon_attach" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_lane_addon_attach
                   { manifest_path = "addons/browser/manifest.toml"; run_id = "run-99"; _ };
               _;
             } ->
             true
         | _ -> false)
       att_cmds);
  (* [e] opens Addon_invoke_action using a Camera-style action_id selector *)
  let m_act_open, _ = Update.step ~now:t0 m_addons (Msg.Key_event (char_key "e")) in
  let m_act_cycled, _ =
    Update.step ~now:t0 m_act_open (Msg.Key_event (key Keymap.Input.Right))
  in
  let _, act_cmds =
    Update.step ~now:t0 (set_fields [("addon_action_payload", {|{"revision":7}|})] m_act_cycled)
      (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Addon_invoke_action emits Post_lane_addon_action with cycled action" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_lane_addon_action
                   {
                     instance_id = "inst-browser-1";
                     expected_incarnation = "inst-browser-1";
                     action = `Assoc [ ("action_id", `String "disconnect"); ("revision", `Int 7) ];
                     _;
                   };
               _;
             } ->
             true
         | _ -> false)
       act_cmds);
  let explicit =
    set_fields [("addon_action_payload", {|{"action_id":"disconnect","revision":4}|})] m_act_open in
  let _, explicit_cmds = Update.step ~now:t0 explicit (Msg.Key_event (key Keymap.Input.Enter)) in
  Alcotest.(check bool) "a typed action wins over the suggested selector without an extra field" true
    (List.exists (function
       | Cmd.Http_post {req=Cmd.Post_lane_addon_action {action; _}; _} ->
           Yojson.Safe.equal action (`Assoc ["action_id", `String "disconnect"; "revision", `Int 4])
       | _ -> false) explicit_cmds);
  (* A blank selection sends the payload unchanged. *)
  let m_act_raw =
    set_fields
      [
        ("addon_action_name", "");
        ("addon_action_payload", {|{"url":"https://example.com"}|});
      ]
      m_act_open
  in
  let _, act_raw_cmds =
    Update.step ~now:t0 m_act_raw (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool)
    "Addon_invoke_action with blank action_name omits 'action' key for closed schemas"
    true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_lane_addon_action
                   {
                     instance_id = "inst-browser-1";
                     expected_incarnation = "inst-browser-1";
                     action = `Assoc [ ("url", `String "https://example.com") ];
                     _;
                   };
               _;
             } ->
             true
         | _ -> false)
       act_raw_cmds);
  (* [d] opens the exact-instance detach confirmation. *)
  let m_det_open, _ = Update.step ~now:t0 m_addons (Msg.Key_event (char_key "d")) in
  let m_det_ok = set_fields [ ("confirm_addon_detach", "inst-browser-1") ] m_det_open in
  let _, det_cmds =
    Update.step ~now:t0 m_det_ok (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Addon_detach_confirm emits Post_lane_addon_detach" true
    (List.exists
       (function
         | Cmd.Http_post
             { req = Cmd.Post_lane_addon_detach (Nav.Detach_worker "inst-browser-1"); _ } ->
             true
         | _ -> false)
       det_cmds);
  (* [c] opens Ask_answer modal for open lane-addon ask -> select choice & Enter -> Post_lane_addon_ask_answer *)
  let m_ask_open, _ = Update.step ~now:t0 m_addons (Msg.Key_event (char_key "c")) in
  (match m_ask_open.ask_modal with
  | Some { lane_addon_declaration_id = Some "decl-browser"; ask; _ }
    when String.equal ask.ask_id "ask-addon-1" ->
      ()
  | _ -> Alcotest.fail "[c] on Runtime_addons_browser must open Ask_answer modal for lane-addon ask");
  let m_ask_sel, _ =
    Update.step ~now:t0 m_ask_open (Msg.Key_event (char_key "a"))
  in
  let unrelated = { addon_ask with declaration_id = "another-browser" } in
  let other_only (m : Model.t) =
    { m with runtime = Runtime_addons_store.apply_lane_addon_asks
        ~observed_at:t1 [unrelated] m.runtime }
  in
  let acting, _ = Update.step ~now:t1 (other_only m_addons) (Msg.Key_event (char_key "c")) in
  Alcotest.(check bool) "an unrelated ask cannot take over the selected action" true
    (match acting.inline_modal with
     | Some { kind = Nav.Addon_act_form { instance_id = "inst-browser-1"; _ }; _ } -> true
     | _ -> false);
  let _, stale = Attention_answers.submit_ask_modal ~now:t1 (other_only m_ask_sel) in
  Alcotest.(check bool) "same ask id in a different installation cannot revive an answer" false
    (List.exists (function
       | Cmd.Http_post { req = Cmd.Post_lane_addon_ask_answer _; _ } -> true
       | _ -> false) stale);
  let other_ask = { addon_ask with declaration_id = "other"; asked_at = 90. } in
  let with_inbox instance asks =
    let runtime = m_addons.runtime
      |> Runtime_addons_store.apply_lane_addons ~observed_at:t0
           { addon_snap with instances = [instance] }
      |> Runtime_addons_store.apply_lane_addon_asks ~observed_at:t0 asks in
    let runtime =
      match instance.config_declaration_id with
      | Some _ -> runtime
      | None -> { runtime with addon_selected_index = List.length addon_snap.declarations }
    in
    { m_addons with runtime }
  in
  let both = with_inbox sample_inst [addon_ask; other_ask] in
  let member = { both with auth_session = Rbac.worker_session } in
  let stale = { member.runtime with
    lane_addon_asks = Observed.invalidate member.runtime.lane_addon_asks } in
  Alcotest.(check bool) "an invalidated audience cannot supply the installation's prompt" true
    (Runtime_addons_store.selected_open_asks member.runtime <> []
     && Runtime_addons_store.selected_open_asks stale = []
     && Option.is_none (Runtime_addons_store.selected_question_to_answer
                          ~session:Rbac.admin_session stale));
  let action, effects = Update.step ~now:t0 member (Msg.Key_event (char_key "c")) in
  Alcotest.(check bool) "reading a shared question leaves the member's installation action available"
    true (Option.is_none action.ask_modal && effects = []
          && match action.inline_modal with
             | Some { kind = Nav.Addon_act_form { instance_id; _ }; _ } ->
                 String.equal instance_id sample_inst.instance_id
             | _ -> false);
  let oldest, _ = Update.step ~now:t0 both (Msg.Key_event (key (Keymap.Input.Function 7))) in
  let local, _ = Update.step ~now:t0 both (Msg.Key_event (char_key "c")) in
  Alcotest.(check bool) "F7 takes the oldest question and c takes the selected installation" true
    (match oldest.ask_modal, local.ask_modal with
     | Some { lane_addon_declaration_id = Some "other"; _ },
       Some { lane_addon_declaration_id = Some "decl-browser"; _ } -> true
     | _ -> false);
  List.iter (fun (instance, asks) ->
    let current = with_inbox instance asks in
    let next, effects = Update.step ~now:t0 current (Msg.Key_event (char_key "c")) in
    Alcotest.(check bool) "another installation's question cannot replace this instance's action"
      true (Option.is_none next.ask_modal && effects = []
            && match next.inline_modal with
               | Some { kind = Nav.Addon_act_form { instance_id; _ }; _ } ->
                   String.equal instance_id instance.instance_id
               | _ -> false))
    [sample_inst, [other_ask]; { sample_inst with config_declaration_id = None }, [addon_ask]];
  let disabled =
    let declarations = List.map
        (fun (d : Wire_lane_addons.addon_declaration) ->
          { d with enabled = false; instance_id = None })
        addon_snap.declarations in
    Runtime_addons_store.apply_lane_addons ~observed_at:t1
      { addon_snap with declarations; instances = [] } both.runtime
  in
  Alcotest.(check bool) "unanswered questions remain on the disabled installation" true
    (match Runtime_addons_store.selected_open_asks disabled with
     | [row] -> String.equal row.declaration_id "decl-browser"
     | _ -> false);
  let history = both.runtime
    |> Runtime_addons_store.set_view History
    |> Runtime_addons_store.apply_history ~observed_at:t1
         { addon_snap with instances = [{ sample_inst with runtime_presence = Addon_retained }] }
  in
  Alcotest.(check bool) "a retained worker is not an installation inbox" true
    (match Runtime_addon_rows.selected history with
     | Some (Record _) -> Runtime_addons_store.selected_open_asks history = []
     | _ -> false);
  let m_closed, _ =
    Update.step ~now:t0 m_ask_sel
      (Msg.Http_reply
         { epoch = m_ask_sel.epoch; reply = Msg.Reply_lane_addon_asks (Ok [ other_ask ]) })
  in
  let _, stale_cmds =
    Update.step ~now:t0 m_closed (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "same ask id at another installation cannot be answered from this modal"
    false (List.exists (function
      | Cmd.Http_post { req = Cmd.Post_lane_addon_ask_answer _; _ } -> true
      | _ -> false) stale_cmds);
  let m_ask_sub, ask_cmds =
    Update.step ~now:t0 m_ask_sel (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Ask_answer modal emits Post_lane_addon_ask_answer" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_lane_addon_ask_answer
                   {
                     declaration_id = "decl-browser";
                     ask_id = "ask-addon-1";
                     answers = [ ("q1", Wire_approvals.Ask_chose [ "default" ]) ];
                   };
               _;
             } ->
             true
         | _ -> false)
       ask_cmds);
  let demoted_identity : Wire_common.auth_whoami =
    {
      principal = { kind = Human; id = "operator-admin" };
      role = Worker;
      binding = { kind = Session; id = "ses-admin" };
    }
  in
  let demoted_session =
    Rbac.Signed_in
      {
        principal = demoted_identity.principal;
        role = demoted_identity.role;
        binding = demoted_identity.binding;
        auth_methods = Rbac.default_auth_methods;
      }
  in
  let revalidated, _ =
    Update.step ~now:t1 m_ask_sel
      (Msg.Http_reply
         { epoch = m_ask_sel.epoch; reply = Msg.Reply_auth_whoami (Ok demoted_identity) })
  in
  Alcotest.(check bool) "a recheck that demotes the Admin dismisses a Lane Add-on Ask" true
    ( (not (Rbac.is_allowed revalidated.auth_session Rbac.Admin_only))
    && Option.is_none revalidated.ask_modal
    && Option.is_none revalidated.nav.overlay );
  let blocked, blocked_cmds =
    Attention_answers.submit_ask_modal ~now:t1 { m_ask_sel with auth_session = demoted_session }
  in
  Alcotest.(check bool) "a stale Lane Add-on Ask cannot enter submitting after recheck" true
    (blocked_cmds = []
     && Option.fold ~none:false ~some:(fun (modal : Model.ask_modal) -> not modal.submitting)
          blocked.ask_modal);
  let m_other_ask, _ =
    Update.step ~now:t1 m_ask_sub
      (Msg.Http_reply
         {
           epoch = m_ask_sub.epoch;
           reply = Msg.Reply_lane_addon_ask_answer
             { declaration_id = "different-addon"; ask_id = "ask-addon-1"; result = Ok None };
         })
  in
  Alcotest.(check bool) "another declaration's receipt preserves the pending ask" true
    (Option.fold ~none:false ~some:(fun (modal : Model.ask_modal) -> modal.submitting)
       m_other_ask.ask_modal);
  let m_ask_done, ask_done_cmds =
    Update.step ~now:t1 m_ask_sub
      (Msg.Http_reply
         {
           epoch = m_ask_sub.epoch;
           reply =
             Msg.Reply_lane_addon_ask_answer
               { declaration_id = "decl-browser"; ask_id = "ask-addon-1"; result = Ok None };
         })
  in
  Alcotest.(check bool) "Reply_lane_addon_ask_answer Ok closes ask_modal and refreshes asks" true
    (Option.is_none m_ask_done.ask_modal
    && Option.is_none m_ask_done.nav.overlay
    && List.exists
         (function
           | Cmd.Http_get { req = Cmd.Get_lane_addon_asks _; _ } -> true
           | _ -> false)
         ask_done_cmds);
  (* The server has recorded the answer in these two as well, and would refuse
     a second one. *)
  let recorded_with_a_warning label result ~incident =
    let m, cmds =
      Update.step ~now:t1 m_ask_sub
        (Msg.Http_reply
           {
             epoch = m_ask_sub.epoch;
             reply =
               Msg.Reply_lane_addon_ask_answer
                 { declaration_id = "decl-browser"; ask_id = "ask-addon-1"; result };
           })
    in
    let check what = Alcotest.(check bool) (label ^ ": " ^ what) true in
    check "the question closes"
      (Option.is_none m.ask_modal && Option.is_none m.nav.overlay);
    check "the open questions are read again"
      (List.exists
         (function
           | Cmd.Http_get { req = Cmd.Get_lane_addon_asks _; _ } -> true
           | _ -> false)
         cmds);
    check "the person is warned"
      (match m.toast with
      | Some { level = Model.Toast_warning; _ } -> true
      | Some _ | None -> false);
    check "the reason stays among the incidents" (List.exists incident m.incidents.entries)
  in
  recorded_with_a_warning "an answer that did not reach the Keeper"
    (Ok (Some { Wire_lane_addons.keeper_name = "alpha"; detail = "its queue is closed" }))
    ~incident:(fun (incident : Health.incident) ->
      incident.source = Health.Source_keeper "alpha"
      && String.equal incident.detail "its queue is closed");
  recorded_with_a_warning "an answer whose reply cannot be read"
    (Error (Msg.Decode_error "told has no detail"))
    ~incident:(fun (incident : Health.incident) ->
      incident.source = Health.Source_runtime "lane_addon_asks"
      && String.ends_with ~suffix:"told has no detail" incident.detail)

(* #42667: how long a keeper has been failing, beside its last failure.
   [failing_since] counts only while the roster still calls it unhealthy. *)
let test_keeper_failing_since () =
  let since = 1_795_700_000.0 in
  let failing = sample_keeper ~health:Wire_keepers_roster.Keeper_failing in
  let keepers =
    [
      failing "fails";
      failing "fails-no-since";
      { (failing "paused") with paused = true };
      sample_keeper ~health:Wire_keepers_roster.Keeper_degraded "degraded";
      sample_keeper ~health:Wire_keepers_roster.Keeper_healthy "recovered";
    ]
  in
  let with_since = { Wire_keeper_diagnostics.empty_keeper_diagnostics with failing_since_unix = Some since } in
  let extras : Wire_keepers_roster.keeper_roster_extras =
    {
      sandbox_profiles = [];
      candle_balances_milli = [];
      candle_summary = None;
      turn_pulses = [];
      diagnostics =
        [
          ("fails", with_since);
          ( "fails-no-since",
            { Wire_keeper_diagnostics.empty_keeper_diagnostics with
              last_failure_cause = Some "429" } );
          ("paused", with_since);
          ("degraded", with_since);
          ("recovered", with_since);
        ];
      roster_total = None;
      roster_truncated = false;
    }
  in
  let m0 = Model.initial ~cols:140 ~rows:40 () in
  let m =
    {
      m0 with
      fleet =
        m0.fleet
        |> Fleet_roster.apply_roster ~observed_at:t0 (roster_of keepers)
        |> Fleet_roster.apply_roster_extras extras;
    }
  in
  let since_of name = Keeper_banner.keeper_failing_since ~name m in
  Alcotest.(check (option (float 0.0))) "a failing keeper names when it began"
    (Some since) (since_of "fails");
  Alcotest.(check (option (float 0.0))) "a degraded keeper names it too"
    (Some since) (since_of "degraded");
  Alcotest.(check (option (float 0.0))) "no field names nothing" None
    (since_of "fails-no-since");
  Alcotest.(check (option (float 0.0))) "a paused keeper names nothing" None
    (since_of "paused");
  Alcotest.(check (option (float 0.0)))
    "a reading left on a healthy keeper names nothing" None
    (since_of "recovered");
  Alcotest.(check (option (float 0.0))) "a keeper not in the roster names nothing"
    None (since_of "absent")

(* The run of failed turns is read under the rule of [keeper_failing_since]:
   only while the roster says the keeper is unhealthy and not paused. A streak
   the server restored after a restart has a count and no start, and a
   heartbeat failure can give the row a [failing_since] that is not the
   streak's. *)
let test_keeper_turn_failure_streak () =
  let since = 1_795_700_000.0 in
  let failing = sample_keeper ~health:Wire_keepers_roster.Keeper_failing in
  let keepers =
    [
      failing "started";
      failing "restored";
      failing "restored-heartbeat";
      failing "no-streak";
      { (failing "paused") with paused = true };
      sample_keeper ~health:Wire_keepers_roster.Keeper_degraded "degraded";
      sample_keeper ~health:Wire_keepers_roster.Keeper_healthy "recovered";
    ]
  in
  let started : Wire_keeper_diagnostics.turn_failure_streak = { count = 3; since_unix = Some since } in
  let restored : Wire_keeper_diagnostics.turn_failure_streak = { count = 63; since_unix = None } in
  let with_streak streak =
    { Wire_keeper_diagnostics.empty_keeper_diagnostics with turn_failure_streak = Some streak }
  in
  let extras : Wire_keepers_roster.keeper_roster_extras =
    {
      sandbox_profiles = [];
      candle_balances_milli = [];
      candle_summary = None;
      turn_pulses = [];
      diagnostics =
        [
          ("started", { (with_streak started) with failing_since_unix = Some since });
          ("restored", with_streak restored);
          ( "restored-heartbeat",
            { (with_streak restored) with failing_since_unix = Some (since +. 60.0) } );
          ( "no-streak",
            { Wire_keeper_diagnostics.empty_keeper_diagnostics with failing_since_unix = Some since } );
          ("paused", with_streak started);
          ("degraded", with_streak started);
          ("recovered", with_streak started);
        ];
      roster_total = None;
      roster_truncated = false;
    }
  in
  let m0 = Model.initial ~cols:140 ~rows:40 () in
  let m =
    {
      m0 with
      fleet =
        m0.fleet
        |> Fleet_roster.apply_roster ~observed_at:t0 (roster_of keepers)
        |> Fleet_roster.apply_roster_extras extras;
    }
  in
  let streak_of name = Keeper_banner.keeper_turn_failure_streak ~name m in
  let check_streak label expected name =
    Alcotest.(check bool) label true (streak_of name = expected)
  in
  check_streak "a failing keeper names its streak" (Some started) "started";
  check_streak "a restored streak keeps its count and has no start" (Some restored)
    "restored";
  Alcotest.(check (option (float 0.0))) "a restored streak gives the row no start"
    None
    (Keeper_banner.keeper_failing_since ~name:"restored" m);
  check_streak "a heartbeat failure's start is not the streak's" (Some restored)
    "restored-heartbeat";
  Alcotest.(check (option (float 0.0))) "the row has the heartbeat failure's start"
    (Some (since +. 60.0))
    (Keeper_banner.keeper_failing_since ~name:"restored-heartbeat" m);
  check_streak "a failing keeper without the field names nothing" None "no-streak";
  check_streak "a degraded keeper names it too" (Some started) "degraded";
  check_streak "a paused keeper names nothing" None "paused";
  check_streak "a reading left on a healthy keeper names nothing" None "recovered";
  check_streak "a keeper not in the roster names nothing" None "absent"

let test_personal_keeper_replies_for_unselected_keeper_preserve_requested_conversation () =
  let mk_pk keeper_id : Wire_personal_keepers.personal_keeper =
    { keeper_id; engine_name = "pk-" ^ keeper_id; runtime_id = Some "rt-1" }
  in
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let pk =
    Personal_keepers_store.empty
    |> Personal_keepers_store.apply_keepers ~observed_at:t0
         [ mk_pk "keeper-A"; mk_pk "keeper-B" ]
    |> Personal_keepers_store.select_keeper_by_id "keeper-B"
    |> Personal_keepers_store.set_requested_conversation (Some "conv_old")
  in
  let m0 =
    {
      base with
      nav = { base.nav with workspace = Nav.Keepers };
      fleet = Fleet_roster.set_fleet_mode Nav.Fleet_personal base.fleet;
      personal_keepers = pk;
    }
  in
  let has_conv_get ~keeper_id cmds =
    List.exists
      (function
        | Cmd.Http_get
            { req = Cmd.Get_auth_keeper_conversation { keeper_id = k; _ }; _ } ->
            String.equal k keeper_id
        | _ -> false)
      cmds
  in
  let err_503_not_deleted =
    Msg.Http_error
      {
        status = 503;
        body = "";
        api_error =
          Some
            {
              code = Wire_common.Conversation_not_deleted;
              message = "retry delete";
              field = None;
              expected_instance = None;
              observed_instance = None;
              observed_workspace_sha256 = None;
            };
      }
  in
  let keeper_a_replies : (string * Msg.http_reply) list =
    [
      ( "assign Ok"
      , Msg.Reply_auth_keeper_assign
          {
            keeper_id = "keeper-A";
            runtime_id = "rt-2";
            result =
              Ok
                {
                  keeper_id = "keeper-A";
                  runtime_id = "rt-2";
                  record = Wire_personal_keepers.Record_assigned;
                };
          } );
      ( "conversation_start Ok"
      , Msg.Reply_auth_keeper_conversation_start
          {
            keeper_id = "keeper-A";
            result =
              Ok { keeper_id = "keeper-A"; conversation_id = "conv-a-new" };
          } );
      ( "conversation_start Decode_error"
      , Msg.Reply_auth_keeper_conversation_start
          {
            keeper_id = "keeper-A";
            result = Error (Msg.Decode_error "malformed json");
          } );
      ( "turn Ok Turn_recorded"
      , Msg.Reply_auth_keeper_turn
          {
            keeper_id = "keeper-A";
            message = "hello";
            result =
              Ok
                {
                  keeper_id = "keeper-A";
                  runtime_id = "rt-1";
                  model = "m";
                  text = "world";
                  recording =
                    Wire_personal_keepers.Turn_recorded
                      { conversation_id = "conv-a-1"; continued = true };
                };
          } );
      ( "conversation_delete Ok"
      , Msg.Reply_auth_keeper_conversation_delete
          {
            keeper_id = "keeper-A";
            conversation_id = "conv-a-1";
            result =
              Ok
                {
                  conversation_id = "conv-a-1";
                  vendor_copy = Wire_personal_keepers.Vendor_copy_removed;
                };
          } );
      ( "conversation_delete 503 conversation_not_deleted"
      , Msg.Reply_auth_keeper_conversation_delete
          {
            keeper_id = "keeper-A";
            conversation_id = "conv-a-1";
            result = Error err_503_not_deleted;
          } );
    ]
  in
  List.iter
    (fun (label, reply) ->
      let m_after, cmds =
        Update.step ~now:t1 m0 (Msg.Http_reply { epoch = m0.epoch; reply })
      in
      Alcotest.(check (option string))
        (label ^ ": preserves keeper-B requested_conversation_id")
        (Some "conv_old") m_after.personal_keepers.requested_conversation_id;
      Alcotest.(check bool)
        (label ^ ": emits no Get_auth_keeper_conversation for unselected keeper-A")
        false (has_conv_get ~keeper_id:"keeper-A" cmds))
    keeper_a_replies;
  (* Positive check: when keeper-A IS selected, its reply still resets
     requested_conversation_id and reloads keeper-A's conversation. *)
  let m_sel_a =
    {
      m0 with
      personal_keepers =
        m0.personal_keepers
        |> Personal_keepers_store.select_keeper_by_id "keeper-A"
        |> Personal_keepers_store.set_requested_conversation (Some "conv_a_old");
    }
  in
  let m_sel_a_after, cmds_sel_a =
    Update.step ~now:t1 m_sel_a
      (Msg.Http_reply
         {
           epoch = m_sel_a.epoch;
           reply =
             Msg.Reply_auth_keeper_conversation_start
               {
                 keeper_id = "keeper-A";
                 result =
                   Ok { keeper_id = "keeper-A"; conversation_id = "conv-a-new" };
               };
         })
  in
  Alcotest.(check (option string))
    "selected keeper-A start clears requested_conversation_id" None
    m_sel_a_after.personal_keepers.requested_conversation_id;
  Alcotest.(check bool)
    "selected keeper-A start reloads keeper-A conversation" true
    (has_conv_get ~keeper_id:"keeper-A" cmds_sel_a)

let suites =
  [ ( "keeper_failing_since"
    , [ Alcotest.test_case "failing_since only while the keeper is unhealthy" `Quick
            test_keeper_failing_since
      ; Alcotest.test_case "the turn failure streak under the same rule" `Quick
            test_keeper_turn_failure_streak
      ] )
  ; ( "keeper_context_and_cost"
    , [ Alcotest.test_case "A roster keeps unreadable keepers apart from the rest"
            `Quick test_roster_keeps_unreadable_keepers_apart
      ; Alcotest.test_case "A roster keeps declared keepers apart from the rest"
            `Quick test_roster_keeps_declared_keepers_apart
      ; Alcotest.test_case "The Ctrl+T Context tab reads turn records, costs and compaction"
            `Quick test_context_tab_reads_turn_records_and_costs
      ; Alcotest.test_case "The Keepers view reads keeper-costs"
            `Quick test_keepers_view_reads_keeper_costs
      ; Alcotest.test_case "Context display keeps estimates and reasons apart"
            `Quick test_context_display_keeps_estimates_and_reasons_apart
      ; Alcotest.test_case "Shop receipts follow the buyer and view" `Quick test_shop_receipts_follow_the_buyer
      ; Alcotest.test_case "Keeper wardrobe previews are scoped and read-only"
            `Quick test_keeper_wardrobe_previews_are_scoped_and_read_only
      ; Alcotest.test_case "Candle ledger failures preserve only observed data"
            `Quick test_candle_ledger_failures_preserve_only_observed_data
      ] )
  ; ( "keeper_lifecycle_and_addon_crud"
    , [ Alcotest.test_case "keeper lifecycle/purge & lane-addon attach/detach/action/asks"
            `Quick test_keeper_lifecycle_and_addon_crud_requests
      ] )
  ; ( "keepers_view"
    , [ Alcotest.test_case "Keepers views request active schedules" `Quick
            test_keepers_views_request_active_schedules
      ; Alcotest.test_case "a Keeper's work tab reads the Board" `Quick
            test_work_tab_reads_the_board
      ; Alcotest.test_case "unselected personal keeper replies preserve selected requested_conversation_id"
            `Quick
            test_personal_keeper_replies_for_unselected_keeper_preserve_requested_conversation
      ] )
  ]
