open Masc_tui_core
open Masc_tui_protocol

let memory_diff_for ~keeper ~window t =
  match Knowledge_state.Memory_diff_map.find_opt (keeper, window) t.Knowledge_state.memory_diffs with
  | Some obs -> obs
  | None -> Observed.unreported

let set_memory_diff ~keeper ~window obs t =
  {
    t with
    Knowledge_state.memory_diffs = Knowledge_state.Memory_diff_map.add (keeper, window) obs t.Knowledge_state.memory_diffs;
  }

let current_memory_diff t =
  memory_diff_for ~keeper:t.Knowledge_state.memory_diff_keeper ~window:t.Knowledge_state.memory_diff_window t

let memory_os_internals_for ~keeper t =
  match Knowledge_state.String_map.find_opt keeper t.Knowledge_state.memory_os_internals with
  | Some obs -> obs
  | None -> Observed.unreported

let set_memory_os_internals ~keeper obs t =
  {
    t with
    Knowledge_state.memory_os_internals = Knowledge_state.String_map.add keeper obs t.Knowledge_state.memory_os_internals;
  }

let keeper_memory_facts_for ~keeper t =
  match Knowledge_state.String_map.find_opt keeper t.Knowledge_state.keeper_memory_facts with
  | Some obs -> obs
  | None -> Observed.unreported

let set_keeper_memory_facts ~keeper obs t =
  let keeper_memory_facts_auth_denied =
    match obs with
    | Observed.Value _ ->
        Knowledge_state.String_set.remove keeper t.Knowledge_state.keeper_memory_facts_auth_denied
    | Observed.Loading _ | Observed.Absent | Observed.Unreported
    | Observed.Failed _ ->
        t.Knowledge_state.keeper_memory_facts_auth_denied
  in
  {
    t with
    Knowledge_state.keeper_memory_facts = Knowledge_state.String_map.add keeper obs t.Knowledge_state.keeper_memory_facts;
    keeper_memory_facts_auth_denied;
  }

let keeper_memory_activity_for ~keeper t =
  match Knowledge_state.String_map.find_opt keeper t.Knowledge_state.keeper_memory_activity with
  | Some obs -> obs
  | None -> Observed.unreported

let set_keeper_memory_activity ~keeper obs t =
  {
    t with
    Knowledge_state.keeper_memory_activity = Knowledge_state.String_map.add keeper obs t.Knowledge_state.keeper_memory_activity;
  }

let set_memory_diff_window memory_diff_window t =
  let prev_window_before_pin =
    match memory_diff_window with
    | Knowledge_state.Window_revs _ -> t.Knowledge_state.prev_window_before_pin
    | Knowledge_state.Window_24h | Knowledge_state.Window_7d | Knowledge_state.Window_30d -> None
  in
  {
    t with
    memory_diff_window;
    prev_window_before_pin;
    Knowledge_state.selected_diff_index = 0;
    Knowledge_state.diff_scroll_offset = 0;
    Knowledge_state.memory_reading = None;
    Knowledge_state.memory_reading_scroll = 0;
  }

let is_memory_diff_pinned t =
  match t.Knowledge_state.memory_diff_window with
  | Knowledge_state.Window_revs _ -> true
  | Knowledge_state.Window_24h | Knowledge_state.Window_7d | Knowledge_state.Window_30d -> false

let unpin_memory_diff_revs t =
  match t.Knowledge_state.memory_diff_window with
  | Knowledge_state.Window_revs _ ->
      let restored =
        match t.Knowledge_state.prev_window_before_pin with
        | Some (Knowledge_state.Window_24h | Knowledge_state.Window_7d | Knowledge_state.Window_30d as w) -> w
        | Some (Knowledge_state.Window_revs _) | None -> Knowledge_state.Window_24h
      in
      set_memory_diff_window restored { t with Knowledge_state.prev_window_before_pin = None }
  | Knowledge_state.Window_24h | Knowledge_state.Window_7d | Knowledge_state.Window_30d ->
      if Option.is_some t.Knowledge_state.prev_window_before_pin then
        { t with Knowledge_state.prev_window_before_pin = None }
      else t

let cycle_memory_diff_window t =
  let next =
    match t.Knowledge_state.memory_diff_window with
    | Knowledge_state.Window_24h -> Knowledge_state.Window_7d
    | Knowledge_state.Window_7d -> Knowledge_state.Window_30d
    | Knowledge_state.Window_30d -> Knowledge_state.Window_24h
    | Knowledge_state.Window_revs _ -> Knowledge_state.Window_24h
  in
  set_memory_diff_window next t

let reset_scoped_slot_on_switch ~changed obs =
  if not changed then Observed.invalidate obs
  else
    match obs with
    | Observed.Failed _ | Observed.Absent -> Observed.unreported
    | Observed.Loading _ | Observed.Value _ | Observed.Unreported ->
        Observed.invalidate obs

let set_memory_diff_keeper memory_diff_keeper t =
  let changed =
    not (Option.equal String.equal t.Knowledge_state.memory_diff_keeper memory_diff_keeper)
  in
  let base = if changed then unpin_memory_diff_revs t else t in
  {
    base with
    memory_diff_keeper;
    Knowledge_state.memory_health_keeper =
      reset_scoped_slot_on_switch ~changed base.Knowledge_state.memory_health_keeper;
    Knowledge_state.keeper_memory_journal =
      reset_scoped_slot_on_switch ~changed base.Knowledge_state.keeper_memory_journal;
    Knowledge_state.selected_fact_index = if changed then 0 else base.Knowledge_state.selected_fact_index;
    Knowledge_state.facts_scroll_offset = if changed then 0 else base.Knowledge_state.facts_scroll_offset;
    Knowledge_state.selected_activity_index =
      if changed then 0 else base.Knowledge_state.selected_activity_index;
    Knowledge_state.activity_scroll_offset =
      if changed then 0 else base.Knowledge_state.activity_scroll_offset;
    Knowledge_state.selected_diff_index = if changed then 0 else base.Knowledge_state.selected_diff_index;
    Knowledge_state.diff_scroll_offset = if changed then 0 else base.Knowledge_state.diff_scroll_offset;
    Knowledge_state.memory_reading = if changed then None else base.Knowledge_state.memory_reading;
    Knowledge_state.memory_reading_scroll = if changed then 0 else base.Knowledge_state.memory_reading_scroll;
    Knowledge_state.memory_diagram = if changed then None else base.Knowledge_state.memory_diagram;
  }

let set_memory_view_mode memory_view_mode t =
  {
    t with
    memory_view_mode;
    Knowledge_state.memory_reading = None;
    Knowledge_state.memory_reading_scroll = 0;
    Knowledge_state.memory_diagram = None;
    Knowledge_state.pending_wiki_edit_slug = None;
  }

let cycle_memory_view_mode t =
  let next =
    match t.Knowledge_state.memory_view_mode with
    | Knowledge_state.View_evolution -> Knowledge_state.View_facts
    | Knowledge_state.View_facts -> Knowledge_state.View_diff
    | Knowledge_state.View_diff -> Knowledge_state.View_evolution
  in
  set_memory_view_mode next t

let set_memory_facts_sort memory_facts_sort t =
  {
    t with
    memory_facts_sort;
    Knowledge_state.selected_fact_index = 0;
    Knowledge_state.facts_scroll_offset = 0;
  }

let toggle_memory_facts_sort t =
  let next =
    match t.Knowledge_state.memory_facts_sort with
    | Knowledge_state.Sort_recency -> Knowledge_state.Sort_retrieved
    | Knowledge_state.Sort_retrieved -> Knowledge_state.Sort_recency
  in
  set_memory_facts_sort next t

let toggle_memory_turn_window t =
  let memory_turn_window = match t.Knowledge_state.memory_turn_window with
    | Memory_turns.Ten -> Memory_turns.Hundred | Memory_turns.Hundred -> Memory_turns.Ten in
  { t with memory_turn_window; Knowledge_state.selected_fact_index = 0; Knowledge_state.facts_scroll_offset = 0;
           Knowledge_state.memory_reading = None; Knowledge_state.memory_reading_scroll = 0 }

let open_memory_reading entry t =
  {
    t with
    Knowledge_state.memory_reading = Some entry;
    memory_reading_scroll = 0;
    memory_diagram = None;
    pending_wiki_edit_slug = None;
  }

let close_memory_reading t =
  { t with Knowledge_state.memory_reading = None; memory_reading_scroll = 0 }

let scroll_memory_reading ~max_scroll ~delta t =
  let memory_reading_scroll =
    Store_scroll.clamp_scroll ~max_scroll:(max 0 max_scroll)
      (t.Knowledge_state.memory_reading_scroll + delta)
  in
  { t with Knowledge_state.memory_reading_scroll }

let next_memory_diagram_request_id t = t.Knowledge_state.memory_diagram_seq + 1

let open_memory_diagram (state : Knowledge_state.memory_diagram_state) t =
  {
    t with
    Knowledge_state.memory_diagram = Some state;
    memory_diagram_seq = Int.max t.Knowledge_state.memory_diagram_seq state.Knowledge_state.request_id;
    memory_reading = None;
    memory_reading_scroll = 0;
  }

let close_memory_diagram t = { t with Knowledge_state.memory_diagram = None }

let memory_diagram_matches_scope ~keeper_opt (d : Knowledge_state.memory_diagram_state) =
  match d.Knowledge_state.source, keeper_opt with
  | Knowledge_state.Diagram_source_world_graph, None -> true
  | Knowledge_state.Diagram_source_world_graph, Some _ -> false
  | ( ( Knowledge_state.Diagram_source_event _
      | Knowledge_state.Diagram_source_category_graph _
      | Knowledge_state.Diagram_source_merge_pipeline _
      | Knowledge_state.Diagram_source_merge_metrics _ )
    , Some k ) ->
      String.equal k d.Knowledge_state.keeper
  | ( ( Knowledge_state.Diagram_source_event _
      | Knowledge_state.Diagram_source_category_graph _
      | Knowledge_state.Diagram_source_merge_pipeline _
      | Knowledge_state.Diagram_source_merge_metrics _ )
    , None ) ->
      false

let scroll_memory_diagram ~max_scroll ~delta t =
  match t.Knowledge_state.memory_diagram with
  | None -> t
  | Some d ->
      let scroll =
        Store_scroll.clamp_scroll ~max_scroll:(max 0 max_scroll)
          (d.Knowledge_state.scroll + delta)
      in
      { t with Knowledge_state.memory_diagram = Some { d with Knowledge_state.scroll } }

let memory_diagram_rendered d =
  match d.Knowledge_state.render with
  | Knowledge_state.Diagram_rendered p -> Some p
  | Knowledge_state.Diagram_rendering _ | Knowledge_state.Diagram_render_failed _ -> None

let apply_memory_diagram_progress ~request_id phase t =
  let rank = function
    | Knowledge_state.Preparing_diagram -> 0
    | Knowledge_state.Starting_renderer -> 1
    | Knowledge_state.Preparing_image -> 2
    | Knowledge_state.Loading_fonts -> 3
    | Knowledge_state.Rasterizing -> 4
  in
  match t.Knowledge_state.memory_diagram with
  | None -> t
  | Some diagram -> (
      match diagram.Knowledge_state.render with
      | Knowledge_state.Diagram_rendering current
        when Int.equal request_id diagram.Knowledge_state.request_id && rank phase > rank current.phase ->
          let render = Knowledge_state.Diagram_rendering { current with phase } in
          { t with Knowledge_state.memory_diagram = Some { diagram with Knowledge_state.render } }
      | Knowledge_state.Diagram_rendering _ | Knowledge_state.Diagram_rendered _ | Knowledge_state.Diagram_render_failed _ -> t)

let apply_memory_diagram_result ~request_id ~keeper ~event_identity ~kind ~mode
    result t =
  match t.Knowledge_state.memory_diagram with
  | Some d
    when Int.equal d.Knowledge_state.request_id request_id
         && String.equal d.Knowledge_state.keeper keeper
         && String.equal d.Knowledge_state.event_identity event_identity
         && Knowledge_state.equal_memory_diagram_kind d.Knowledge_state.kind kind
         && Knowledge_state.equal_memory_diagram_mode d.Knowledge_state.mode mode ->
      let render =
        match result with
        | Ok p -> Knowledge_state.Diagram_rendered p
        | Error reason -> Knowledge_state.Diagram_render_failed reason
      in
      { t with Knowledge_state.memory_diagram = Some { d with render; Knowledge_state.scroll = 0 } }
  | Some _ | None -> t

let apply_world_memory ~observed_at mem t =
  {
    t with
    Knowledge_state.world_memory =
      Observed.settle (Observed.answer ~observed_at mem) t.Knowledge_state.world_memory;
  }

let apply_keeper_memory_facts ~observed_at ?keeper
    (facts : Wire_keeper_memory.keeper_memory_facts) t =
  let keeper_key = Option.value ~default:facts.keeper keeper in
  set_keeper_memory_facts ~keeper:keeper_key
    (Observed.settle (Observed.answer ~observed_at facts)
       (keeper_memory_facts_for ~keeper:keeper_key t))
    t

let health_row_of ~keeper
    (fleet : Wire_keeper_memory_health.keeper_memory_health_row list) =
  List.find_opt
    (fun (row : Wire_keeper_memory_health.keeper_memory_health_row) ->
      String.equal row.keeper_id keeper)
    fleet

let apply_keeper_memory_health ~observed_at fleet t =
  (* A notice reads the list again, not the one Keeper whose pane is open. That
     Keeper's row in the list is the newer answer to what the pane asked. *)
  let memory_health_keeper =
    let held = t.Knowledge_state.memory_health_keeper in
    match Observed.to_option held with
    | None -> held
    | Some (keeper, _) -> (
        match health_row_of ~keeper fleet with
        | None -> held
        | Some _ as row ->
            Observed.settle (Observed.answer ~observed_at (keeper, row)) held)
  in
  {
    t with
    Knowledge_state.keeper_memory_health =
      Observed.settle (Observed.answer ~observed_at fleet) t.Knowledge_state.keeper_memory_health;
    memory_health_keeper;
  }

(* A value keeps its data and turns stale, as before. *)
let fail_keeper_memory_health ~reason ~retryable ~at t =
  {
    t with
    Knowledge_state.keeper_memory_health =
      Observed.settle
        (Observed.answer_failed (Observed.failure ~reason ~retryable ~at))
        t.Knowledge_state.keeper_memory_health;
  }

let record_memory_act_answer ~keeper ans t =
  { t with Knowledge_state.last_memory_act_answer = Some (keeper, ans) }

let cycle_world_order t =
  let world_order = match t.Knowledge_state.world_order with
    | Knowledge_state.World_recent -> Knowledge_state.World_changes | Knowledge_state.World_changes -> Knowledge_state.World_contributors | Knowledge_state.World_contributors -> Knowledge_state.World_recent in
  {t with world_order; Knowledge_state.selected_diff_index = 0; Knowledge_state.diff_scroll_offset = 0}

let cycle_world_chart t =
  let world_chart = match t.Knowledge_state.world_chart with
    | None -> Some Masc_tui_ui.Memory_flow.Flow_io
    | Some Flow_io -> Some Net_total | Some Net_total -> None in
  {t with world_chart; Knowledge_state.selected_diff_index = 0; Knowledge_state.diff_scroll_offset = 0}

let toggle_memory_flow_mode t =
  {
    t with
    Knowledge_state.memory_flow_mode = Masc_tui_ui.Memory_flow.toggle_mode t.Knowledge_state.memory_flow_mode;
  }

let memory_flow_input_of_diff (diff : Wire_memory_diff.memory_diff)
    (window : Knowledge_state.memory_diff_window) : Masc_tui_ui.Memory_flow.input =
  let win_kind =
    match window with
    | Knowledge_state.Window_24h -> Masc_tui_ui.Memory_flow.Window_24h
    | Knowledge_state.Window_7d -> Masc_tui_ui.Memory_flow.Window_7d
    | Knowledge_state.Window_30d -> Masc_tui_ui.Memory_flow.Window_30d
    | Knowledge_state.Window_revs { from_rev; to_rev } ->
        Masc_tui_ui.Memory_flow.Window_revs { from_rev; to_rev }
  in
  let endpoint complete =
    if complete && Knowledge_memory_reading.verified_window window diff.range then diff.range.end_total else None
  in
  match diff.body with
  | Wire_memory_diff.Keeper_diff { counts; revisions; _ } ->
      let revs =
        List.map
          (fun (r : Wire_memory_diff.memory_revision_tick) ->
            {
              Masc_tui_ui.Memory_flow.rev = r.rev;
              at_unix = r.at_unix;
              added = r.added;
              (* The Keeper endpoint counts support loss within removals. *)
              removed = r.removed;
            })
          revisions
      in
      {
        Masc_tui_ui.Memory_flow.revisions = revs;
        from_unix = diff.range.from_unix;
        to_unix = diff.range.to_unix;
        end_total = endpoint
          (counts.undecodable_journal_lines = 0 &&
           match counts.history_coverage with
           | Some (Complete_history | Complete_with_retention _) -> true
           | None | Some (Partial_history _) -> false);
        is_world = false;
        window = win_kind;
      }
  | Wire_memory_diff.World_diff { counts; history; unparseable_timestamps; revisions; _ } ->
      let recognized (row : Wire_memory_diff.world_revision_tick) =
        match Wire_memory_diff.classify_world_revision_op row.op with
        | World_op_added | World_op_retracted
        | World_op_other ("updated" | "edge_added" | "index_upserted" | "digest_committed") -> true
        | World_op_other _ -> false
      in
      let revs =
        List.map
          (fun (r : Wire_memory_diff.world_revision_tick) ->
            (* Keep the delta when a legacy server has an unreadable date.
               Flow can still use other rows. Total needs every change. *)
            let at_unix =
              Result.value ~default:0. (Wire_common.parse_rfc3339_unix r.recorded_at)
            in
            let added, removed =
              match Wire_memory_diff.classify_world_revision_op r.op with
              | Wire_memory_diff.World_op_added -> (1, 0)
              | Wire_memory_diff.World_op_retracted -> (0, 1)
              | Wire_memory_diff.World_op_other _ -> (0, 0)
            in
            { Masc_tui_ui.Memory_flow.rev = r.rev; at_unix; added; removed })
          revisions
      in
      {
        Masc_tui_ui.Memory_flow.revisions = revs;
        from_unix = diff.range.from_unix;
        to_unix = diff.range.to_unix;
        end_total = endpoint
          (counts.incomplete_batches = 0 && counts.aborted_batches = 0
           && unparseable_timestamps = 0 && List.for_all recognized revisions
           && Option.exists (fun (h : Wire_memory_diff.world_change_history) ->
                h.missing_evidence = 0) history);
        is_world = true;
        window = win_kind;
      }

let memory_diff_matches_filter t text =
  let q = String.trim t.Knowledge_state.filter_query in
  String.equal q "" || Text_util.contains_ci ~needle:q text

let filtered_memory_conflicts t =
  let all =
    match Observed.to_option t.Knowledge_state.world_memory with
    | Some w -> w.active_conflicts
    | None -> []
  in
  let q = String.trim t.Knowledge_state.filter_query in
  if String.equal q "" then all
  else
    List.filter
      (fun (c : Wire_world_memory.memory_conflict) ->
        Text_util.contains_ci ~needle:q c.conflict_id
        || Text_util.contains_ci ~needle:q c.description
        || List.exists
             (fun (cl : Wire_world_memory.competing_claim) ->
               Text_util.contains_ci ~needle:q cl.keeper_id
               || Text_util.contains_ci ~needle:q cl.claim)
             c.competing_claims)
      all

let filtered_librarian_writers t =
  let all =
    match Observed.to_option t.Knowledge_state.world_memory with
    | Some w -> (
        match w.librarian_writers with
        | Wire_world_memory.Writers_running { keepers; _ } -> keepers
        | Wire_world_memory.Writers_none_in_process -> [])
    | None -> []
  in
  let q = String.trim t.Knowledge_state.filter_query in
  if String.equal q "" then all
  else
    List.filter
      (fun (w : Wire_world_memory.librarian_writer_row) ->
        Text_util.contains_ci ~needle:q w.keeper)
      all

let memory_left_rows t =
  let conflicts =
    List.map (fun c -> Knowledge_state.Left_conflict c) (filtered_memory_conflicts t)
  in
  let writers = filtered_librarian_writers t in
  if writers = [] then conflicts
  else conflicts @ (Knowledge_state.Left_world_scope :: List.map (fun w -> Knowledge_state.Left_writer w) writers)

let selected_memory_left_row t =
  let rows = memory_left_rows t in
  List.nth_opt rows (Text_util.clamp_index (List.length rows) t.Knowledge_state.selected_index)

let health_row_for_keeper ~keeper t =
  Option.bind
    (Observed.to_option t.Knowledge_state.keeper_memory_health)
    (health_row_of ~keeper)

let filtered_memory_activity_events ~keeper t =
  match Observed.to_option (keeper_memory_activity_for ~keeper t) with
  | Some act ->
      let q = String.trim t.Knowledge_state.filter_query in
      if String.equal q "" then act.events
      else
        List.filter
          (fun (ev : Wire_keeper_memory.memory_activity_event) ->
            Text_util.contains_ci ~needle:q ev.identity
            || Text_util.contains_ci ~needle:q
                 (Wire_keeper_memory.memory_activity_kind_to_string ev.kind)
            || (match ev.reason with
               | Some r -> Text_util.contains_ci ~needle:q r
               | None -> false)
            || List.exists
                 (fun (f : Wire_keeper_memory.memory_activity_fact) ->
                   Text_util.contains_ci ~needle:q f.memory_id
                   ||
                   match f.claim with
                   | Some c -> Text_util.contains_ci ~needle:q c
                   | None -> false)
                 ev.before
            || List.exists
                 (fun (f : Wire_keeper_memory.memory_activity_fact) ->
                   Text_util.contains_ci ~needle:q f.memory_id
                   ||
                   match f.claim with
                   | Some c -> Text_util.contains_ci ~needle:q c
                   | None -> false)
                 ev.after)
          act.events
  | None -> []

let selected_activity_event_for ~keeper t =
  let events = filtered_memory_activity_events ~keeper t in
  List.nth_opt events (Text_util.clamp_index (List.length events) t.Knowledge_state.selected_activity_index)

let selected_activity_event t =
  match t.Knowledge_state.memory_diff_keeper with
  | Some kp -> selected_activity_event_for ~keeper:kp t
  | None -> None

let fact_retrieval_sort_key (f : Wire_keeper_memory.keeper_ordinary_fact) =
  match f.events.retrieval with
  | Wire_keeper_memory.Never_retrieved -> (0, 0, f.last_seen_unix)
  | Wire_keeper_memory.Retrieved { count; distinct_days; last_at_unix } ->
      (count, distinct_days, last_at_unix)

let filtered_memory_fact_rows ?captures ~keeper t =
  match Observed.to_option (keeper_memory_facts_for ~keeper t) with
  | Some mf ->
      let q = String.trim t.Knowledge_state.filter_query in
      let matches_text s = String.equal q "" || Text_util.contains_ci ~needle:q s in
      let ord_rows =
        match mf.ordinary with
        | Wire_keeper_memory.Memory_store_present ord ->
            let filtered =
              List.filter
                (fun (f : Wire_keeper_memory.keeper_ordinary_fact) ->
                  matches_text f.claim || matches_text f.memory_id
                  || matches_text
                       (Wire_keeper_memory.memory_fact_category_to_string f.category)
                  || matches_text
                       (Wire_keeper_memory.memory_fact_origin_to_string f.origin))
                ord.facts
            in
            let index = Memory_turns.index ~keeper t.Knowledge_state.memory_turn_window captures in
            let scoped_counts = Option.fold ~none:false
              ~some:(fun (page : Wire_prompt_capture.prompt_capture_index) -> String.equal page.pci_keeper keeper && page.pci_entries <> []) captures
              && Memory_turns.measured_searches mf.search_history in
            let rank (fact : Wire_keeper_memory.keeper_ordinary_fact) =
              let turns = Memory_turns.of_fact index fact in
              let last_seen = Memory_instant.observed fact.last_seen_unix in
              let recent ~search =
                List.find_map (fun (turn : Memory_turns.t) ->
                  if search && turn.searches = 0 then None
                  else Memory_instant.observed turn.at_unix) turns
              in
              let captured = recent ~search:false in
              let fallback = function None -> last_seen | Some _ as value -> value in
              let most_recent = fallback captured in
              let key = match t.Knowledge_state.memory_facts_sort with
                | Knowledge_state.Sort_recency ->
                    (if Option.is_some captured then 1 else 0), most_recent,
                    fallback (recent ~search:true)
                | Knowledge_state.Sort_retrieved when scoped_counts ->
                    List.fold_left (fun n (turn : Memory_turns.t) -> n + turn.searches) 0 turns,
                    most_recent, last_seen
                | Knowledge_state.Sort_retrieved ->
                    let count, days, at = fact_retrieval_sort_key fact in
                    count, Some (Float.of_int days), Memory_instant.observed at in
              key, Knowledge_state.Fact_ordinary { revision = ord.revision; fact; turns }
            in
            List.map rank filtered
            |> List.stable_sort (fun (a, _) (b, _) -> compare b a)
            |> List.map snd
        | Wire_keeper_memory.Memory_store_absent
        | Wire_keeper_memory.Memory_store_read_error _ ->
            []
      in
      let src_rows =
        match mf.source_bound with
        | Wire_keeper_memory.Memory_store_present src ->
            let fs =
              List.filter_map
                (fun (sf : Wire_keeper_memory.keeper_source_fact) ->
                  if matches_text sf.claim || matches_text sf.path then
                    Some (Knowledge_state.Fact_source sf)
                  else None)
                src.facts
            in
            let invs =
              List.filter_map
                (fun (inv : Wire_keeper_memory.keeper_source_invalidation) ->
                  if
                    matches_text inv.source_path
                    || matches_text
                         (Wire_keeper_memory.source_invalidation_reason_to_string
                            inv.reason)
                  then Some (Knowledge_state.Fact_source_invalidation inv)
                  else None)
                src.invalidations
            in
            fs @ invs
        | Wire_keeper_memory.Memory_store_absent
        | Wire_keeper_memory.Memory_store_read_error _ ->
            []
      in
      ord_rows @ src_rows
  | None -> []

let selected_memory_fact_row ?captures ~keeper t =
  let rows = filtered_memory_fact_rows ?captures ~keeper t in
  List.nth_opt rows (Text_util.clamp_index (List.length rows) t.Knowledge_state.selected_fact_index)

let retain_memory_fact_selection ~keeper ~previous ~previous_captures ~captures t =
  if t.Knowledge_state.memory_diff_keeper <> Some keeper || not (Knowledge_state.equal_memory_view_mode t.Knowledge_state.memory_view_mode Knowledge_state.View_facts) then t
  else
    match selected_memory_fact_row ?captures:previous_captures ~keeper previous with
    | None -> t
    | Some selected ->
        let same_row row = match selected, row with
          | Knowledge_state.Fact_ordinary a, Knowledge_state.Fact_ordinary b -> String.equal a.fact.memory_id b.fact.memory_id
          | Knowledge_state.Fact_source a, Knowledge_state.Fact_source b -> a = b
          | Knowledge_state.Fact_source_invalidation a, Knowledge_state.Fact_source_invalidation b -> a = b
          | (Knowledge_state.Fact_ordinary _ | Knowledge_state.Fact_source _ | Knowledge_state.Fact_source_invalidation _), _ -> false
        in
        let rows = filtered_memory_fact_rows ?captures ~keeper t in
        let selected_fact_index = match List.find_index same_row rows with
          | Some index -> index
          | None -> Text_util.clamp_index (List.length rows) previous.Knowledge_state.selected_fact_index
        in
        { t with Knowledge_state.selected_fact_index }

let move_memory_activity ~keeper ?viewport_rows ~delta t =
  let len = List.length (filtered_memory_activity_events ~keeper t) in
  let selected_activity_index =
    Text_util.clamp_index len (t.Knowledge_state.selected_activity_index + delta)
  in
  let activity_scroll_offset =
    Store_scroll.adjust_scroll ?viewport_rows ~scroll:t.Knowledge_state.activity_scroll_offset
      selected_activity_index
  in
  { t with Knowledge_state.selected_activity_index; activity_scroll_offset }

let move_memory_facts ~keeper ?viewport_rows ~delta t =
  let len = List.length (filtered_memory_fact_rows ~keeper t) in
  let selected_fact_index = Text_util.clamp_index len (t.Knowledge_state.selected_fact_index + delta) in
  let facts_scroll_offset =
    Store_scroll.adjust_scroll ?viewport_rows ~scroll:t.Knowledge_state.facts_scroll_offset
      selected_fact_index
  in
  { t with Knowledge_state.selected_fact_index; facts_scroll_offset }

let world_stories t =
  let record map item claim_id fact_id seq recorded_at body summary actor =
    let id = Option.value ~default:fact_id claim_id in
    let claim = Option.value ~default:summary body in
    Knowledge_state.String_map.update id (fun previous ->
      let authors = match previous with None -> Knowledge_state.String_set.empty | Some s -> s.Knowledge_state.authors in
      let authors = match actor with Some name -> Knowledge_state.String_set.add name authors | None -> authors in
      let changes = match previous with None -> 1 | Some s -> s.Knowledge_state.changes + 1 in
      match previous with
      | Some {Knowledge_state.seq = Some old; _} as prev when old > seq ->
          Option.map (fun s -> {s with Knowledge_state.changes; authors}) prev
      | None | Some _ ->
          Some {Knowledge_state.current_claim = None; latest = item; seq = Some seq; claim; recorded_at = Some recorded_at; changes; authors}) map in
  let change to_item map (e : Wire_memory_diff.world_change_entry) =
    let item = to_item e in
    let unsupported_addition = match t.Knowledge_state.world_order with
      | Knowledge_state.World_recent | Knowledge_state.World_contributors -> false
      | Knowledge_state.World_changes ->
          (match item with
           | Knowledge_state.World_added _ -> Option.is_none (Knowledge_memory_reading.world_support_change item)
           | Knowledge_state.Keeper_added _ | Knowledge_state.Keeper_updated _ | Knowledge_state.Keeper_retracted _ | Knowledge_state.Keeper_invalidated _
           | Knowledge_state.World_current _ | Knowledge_state.World_updated _ | Knowledge_state.World_retracted _ -> false) in
    if unsupported_addition then map
    else record map item e.claim_id e.fact_id e.seq e.recorded_at e.claim_text e.summary e.author_keeper in
  let changes = match Observed.to_option (memory_diff_for ~keeper:None ~window:t.Knowledge_state.memory_diff_window t) with
    | None -> Knowledge_state.String_map.empty
    | Some {scope; body; _} ->
        (match scope, body with
         | Wire_memory_diff.Scope_world, Wire_memory_diff.World_diff {added; updated; retracted; _} ->
             let map = List.fold_left (change (fun e -> Knowledge_state.World_added e)) Knowledge_state.String_map.empty added in
             let map = List.fold_left (fun map (e : Wire_memory_diff.world_updated_entry) ->
               record map (Knowledge_state.World_updated e) e.claim_id e.fact_id e.seq e.recorded_at e.claim_text e.summary e.author_keeper)
               map updated in
             List.fold_left (change (fun e -> Knowledge_state.World_retracted e)) map retracted
         | Wire_memory_diff.Scope_world, Wire_memory_diff.Keeper_diff _
         | Wire_memory_diff.Scope_keeper _, (Wire_memory_diff.World_diff _ | Wire_memory_diff.Keeper_diff _) ->
             Knowledge_state.String_map.empty) in
  let map = match Observed.to_option t.Knowledge_state.world_memory with
    | None -> changes
    | Some world ->
        List.fold_left (fun map (c : Wire_world_memory.world_claim) ->
          let c = {c with supporting_keepers = List.sort_uniq String.compare c.supporting_keepers} in
          Knowledge_state.String_map.update c.claim_id (function
            | Some story -> Some {story with Knowledge_state.current_claim = Some c}
            | None -> Some {Knowledge_state.current_claim = Some c; latest = Knowledge_state.World_current c; seq = None; claim = c.claim;
                            recorded_at = None; changes = 0; authors = Knowledge_state.String_set.empty}) map)
          changes world.claims in
  let participants story =
    Option.fold ~none:[] ~some:(fun (c : Wire_world_memory.world_claim) ->
      c.supporting_keepers) story.Knowledge_state.current_claim in
  Knowledge_state.String_map.bindings map |> List.filter_map (fun (id, story) ->
    let shown = match t.Knowledge_state.world_order, story.Knowledge_state.current_claim with
      | Knowledge_state.World_contributors, Some c -> Some {story with Knowledge_state.claim = c.claim; latest = Knowledge_state.World_current c}
      | Knowledge_state.World_contributors, None -> None
      | Knowledge_state.World_changes, _ when story.Knowledge_state.changes = 0 -> None
      | (Knowledge_state.World_recent | Knowledge_state.World_changes), _ -> Some story in
    Option.bind shown (fun s ->
      let names = participants s @ Knowledge_state.String_set.elements s.Knowledge_state.authors in
      if memory_diff_matches_filter t (String.concat " " (id :: s.Knowledge_state.claim :: names)) then Some s else None))
  |> List.stable_sort (fun a b ->
       let first = match t.Knowledge_state.world_order with
         | Knowledge_state.World_recent -> 0
         | Knowledge_state.World_changes -> Int.compare b.Knowledge_state.changes a.Knowledge_state.changes
         | Knowledge_state.World_contributors -> Int.compare (List.length (participants b)) (List.length (participants a)) in
       if first = 0 then Option.compare Int.compare b.Knowledge_state.seq a.Knowledge_state.seq else first)

let filtered_memory_diff_items_for ~keeper_opt t =
  if Option.is_none keeper_opt && Option.is_none t.Knowledge_state.world_chart then
    List.map (fun s -> s.Knowledge_state.latest) (world_stories t)
  else
  match
    ( keeper_opt,
      Observed.to_option
        (memory_diff_for ~keeper:keeper_opt ~window:t.Knowledge_state.memory_diff_window t) )
  with
  | _, None -> []
  | ( Some kp
    , Some
        {
          scope = Wire_memory_diff.Scope_keeper k;
          body =
            Wire_memory_diff.Keeper_diff
              { added; updated; retracted; invalidated; _ };
          _;
        } )
    when String.equal kp k ->
      let a =
        List.filter_map
          (fun (f : Wire_memory_diff.memory_fact_entry) ->
            if
              memory_diff_matches_filter t
                (f.category ^ " " ^ f.origin ^ " " ^ f.text)
            then Some (Knowledge_state.Keeper_added f)
            else None)
          added
      in
      let u =
        List.filter_map
          (fun (uf : Wire_memory_diff.memory_updated_fact) ->
            if
              memory_diff_matches_filter t
                (uf.after.category ^ " " ^ uf.before.text ^ " " ^ uf.after.text)
            then Some (Knowledge_state.Keeper_updated uf)
            else None)
          updated
      in
      let r =
        List.filter_map
          (fun (rf : Wire_memory_diff.memory_retracted_fact) ->
            if
              memory_diff_matches_filter t
                (rf.category ^ " " ^ Option.value ~default:"" rf.removed_by ^ " " ^ rf.text)
            then Some (Knowledge_state.Keeper_retracted rf)
            else None)
          retracted
      in
      let inv =
        List.filter_map
          (fun (iv : Wire_memory_diff.memory_invalidated_fact) ->
            if
              memory_diff_matches_filter t
                (iv.text ^ " " ^ String.concat " " iv.missing_premise_ids)
            then Some (Knowledge_state.Keeper_invalidated iv)
            else None)
          invalidated
      in
      let order = function
        | Knowledge_state.Keeper_added x -> x.Wire_memory_diff.event_order
        | Knowledge_state.Keeper_updated x -> x.event_order | Knowledge_state.Keeper_retracted x -> x.event_order
        | Knowledge_state.Keeper_invalidated x -> x.event_order
        | Knowledge_state.World_current _ | Knowledge_state.World_added _ | Knowledge_state.World_updated _ | Knowledge_state.World_retracted _ -> None in
      List.stable_sort (fun x y -> Option.compare Int.compare (order x) (order y)) (a @ u @ r @ inv)
  | ( None
    , Some
        {
          scope = Wire_memory_diff.Scope_world;
          body = Wire_memory_diff.World_diff { added; updated; retracted; _ };
          _;
        } ) ->
      let a =
        List.filter_map
          (fun (e : Wire_memory_diff.world_change_entry) ->
            if memory_diff_matches_filter t (e.fact_id ^ " " ^ e.summary) then
              Some (Knowledge_state.World_added e)
            else None)
          added
      in
      let u =
        List.filter_map
          (fun (ue : Wire_memory_diff.world_updated_entry) ->
            if memory_diff_matches_filter t (ue.fact_id ^ " " ^ ue.summary) then
              Some (Knowledge_state.World_updated ue)
            else None)
          updated
      in
      let r =
        List.filter_map
          (fun (e : Wire_memory_diff.world_change_entry) ->
            if memory_diff_matches_filter t (e.fact_id ^ " " ^ e.summary) then
              Some (Knowledge_state.World_retracted e)
            else None)
          retracted
      in
      a @ u @ r
  | ( (Some _ | None)
    , Some
        {
          scope = Wire_memory_diff.Scope_world | Wire_memory_diff.Scope_keeper _;
          body = Wire_memory_diff.Keeper_diff _ | Wire_memory_diff.World_diff _;
          _;
        } ) ->
      []

let filtered_memory_diff_items t =
  filtered_memory_diff_items_for ~keeper_opt:t.Knowledge_state.memory_diff_keeper t

let memory_diff_entry_count t = List.length (filtered_memory_diff_items t)

let selected_memory_diff_item_for ~keeper_opt t =
  let items = filtered_memory_diff_items_for ~keeper_opt t in
  List.nth_opt items (Text_util.clamp_index (List.length items) t.Knowledge_state.selected_diff_index)

let move_memory_diff_cursor ~delta t =
  let len = memory_diff_entry_count t in
  let selected_diff_index = Text_util.clamp_index len (t.Knowledge_state.selected_diff_index + delta) in
  { t with Knowledge_state.selected_diff_index }

let pin_memory_diff_revs ?keeper ~from_rev ~to_rev t =
  let base =
    match keeper with
    | Some k -> set_memory_diff_keeper k t
    | None -> t
  in
  let prev_window_before_pin =
    match base.Knowledge_state.prev_window_before_pin, base.Knowledge_state.memory_diff_window with
    | (Some _ as prev), _ -> prev
    | None, (Knowledge_state.Window_24h | Knowledge_state.Window_7d | Knowledge_state.Window_30d as w) -> Some w
    | None, Knowledge_state.Window_revs _ -> Some Knowledge_state.Window_24h
  in
  {
    base with
    Knowledge_state.memory_diff_window = Knowledge_state.Window_revs { from_rev; to_rev };
    prev_window_before_pin;
    memory_view_mode = Knowledge_state.View_diff;
    selected_diff_index = 0;
    diff_scroll_offset = 0;
    memory_reading = None;
    memory_reading_scroll = 0;
    memory_diagram = None;
  }

let memory_diff_line_count t =
  List.fold_left
    (fun acc it -> acc + Knowledge_memory_reading.memory_diff_item_lines it)
    0
    (filtered_memory_diff_items t)

let keeper_memory_diff_line_count ~name t =
  match
    Observed.to_option
      (memory_diff_for ~keeper:(Some name) ~window:t.Knowledge_state.memory_diff_window t)
  with
  | Some
      {
        scope = Wire_memory_diff.Scope_keeper k;
        body =
          Wire_memory_diff.Keeper_diff
            { added; updated; retracted; invalidated; _ };
        _;
      }
    when String.equal k name ->
      let total =
        (List.length added * 2)
        + (List.length updated * 3)
        + (List.length retracted * 2)
        + (List.length invalidated * 2)
      in
      if total = 0 then 1 else total
  | Some
      {
        scope = Wire_memory_diff.Scope_world | Wire_memory_diff.Scope_keeper _;
        body = Wire_memory_diff.Keeper_diff _ | Wire_memory_diff.World_diff _;
        _;
      }
  | None ->
      0

let set_memory_subview memory_subview t =
  { t with memory_subview; Knowledge_state.memory_subview_scroll = 0; Knowledge_state.diff_scroll_offset = 0 }

let cycle_memory_subview t =
  let next =
    match t.Knowledge_state.memory_subview with
    | Knowledge_state.Mem_diff_flow -> Knowledge_state.Mem_health_ledger
    | Knowledge_state.Mem_health_ledger -> Knowledge_state.Mem_context
    | Knowledge_state.Mem_context -> Knowledge_state.Mem_diff_flow
  in
  set_memory_subview next t

let set_keeper_memory_subview keeper_memory_subview t =
  {
    t with
    keeper_memory_subview;
    Knowledge_state.memory_subview_scroll = 0;
    Knowledge_state.facts_selected_index = 0;
  }

let cycle_keeper_memory_subview t =
  let next =
    match t.Knowledge_state.keeper_memory_subview with
    | Knowledge_state.Kmem_diff_flow -> Knowledge_state.Kmem_health
    | Knowledge_state.Kmem_health -> Knowledge_state.Kmem_facts_tree
    | Knowledge_state.Kmem_facts_tree -> Knowledge_state.Kmem_journal
    | Knowledge_state.Kmem_journal -> Knowledge_state.Kmem_diff_flow
  in
  set_keeper_memory_subview next t

let keeper_matches_slot ~active_keeper ~keeper slot t =
  let expected =
    match active_keeper with
    | Some active -> Some active
    | None -> (
        match t.Knowledge_state.memory_diff_keeper with
        | Some _ as k -> k
        | None -> (
            match Observed.to_option slot with
            | Some (k, _) -> Some k
            | None -> None))
  in
  match expected with
  | None -> true
  | Some exp -> String.equal exp keeper

let apply_memory_health_keeper ~observed_at ~keeper row t =
  {
    t with
    Knowledge_state.memory_health_keeper =
      Observed.settle (Observed.answer ~observed_at (keeper, row)) t.Knowledge_state.memory_health_keeper;
  }

let mark_memory_health_keeper_failed ~at ?active_keeper ~keeper ~reason
    ~retryable t =
  if not (keeper_matches_slot ~active_keeper ~keeper t.Knowledge_state.memory_health_keeper t)
  then t
  else
    {
      t with
      Knowledge_state.memory_health_keeper = Knowledge_state.settle_failed ~reason ~retryable ~at t.Knowledge_state.memory_health_keeper;
    }

let apply_workspace_memory_ledger ~observed_at ledger t =
  {
    t with
    Knowledge_state.workspace_memory_ledger =
      Observed.settle (Observed.answer ~observed_at ledger) t.Knowledge_state.workspace_memory_ledger;
    workspace_memory_ledger_auth_denied = false;
  }

let mark_workspace_memory_ledger_failed ~at ~reason ~retryable ~auth_denied t =
  {
    t with
    Knowledge_state.workspace_memory_ledger =
      (if auth_denied then Observed.failed ~reason ~retryable ~at
       else Knowledge_state.settle_failed ~reason ~retryable ~at t.Knowledge_state.workspace_memory_ledger);
    workspace_memory_ledger_auth_denied =
      t.Knowledge_state.workspace_memory_ledger_auth_denied || auth_denied;
  }

let apply_workspace_memory_context ~observed_at ctx t =
  {
    t with
    Knowledge_state.workspace_memory_context =
      Observed.settle (Observed.answer ~observed_at ctx) t.Knowledge_state.workspace_memory_context;
    workspace_memory_context_auth_denied = false;
  }

let mark_workspace_memory_context_failed ~at ~reason ~retryable ~auth_denied t =
  {
    t with
    Knowledge_state.workspace_memory_context =
      (if auth_denied then Observed.failed ~reason ~retryable ~at
       else Knowledge_state.settle_failed ~reason ~retryable ~at t.Knowledge_state.workspace_memory_context);
    workspace_memory_context_auth_denied =
      t.Knowledge_state.workspace_memory_context_auth_denied || auth_denied;
  }

let mark_keeper_memory_facts_failed ~at ?active_keeper ~keeper ~reason
    ~retryable ~auth_denied t =
  let _ = active_keeper in
  let t = if auth_denied then match t.Knowledge_state.memory_reading with
    | Some entry when Knowledge_memory_reading.memory_reading_matches_scope ~keeper_opt:(Some keeper) entry -> close_memory_reading t
    | Some _ | None -> t
    else t in
  let keeper_memory_facts_auth_denied =
    if auth_denied then Knowledge_state.String_set.add keeper t.Knowledge_state.keeper_memory_facts_auth_denied
    else t.Knowledge_state.keeper_memory_facts_auth_denied
  in
  {
    t with
    Knowledge_state.keeper_memory_facts =
      Knowledge_state.String_map.add keeper
        (if auth_denied then Observed.failed ~reason ~retryable ~at
         else
           Knowledge_state.settle_failed ~reason ~retryable ~at
             (Option.value ~default:Observed.unreported
                (Knowledge_state.String_map.find_opt keeper t.Knowledge_state.keeper_memory_facts)))
        t.Knowledge_state.keeper_memory_facts;
    keeper_memory_facts_auth_denied;
  }

let apply_keeper_memory_journal ~observed_at ~keeper journal t =
  {
    t with
    Knowledge_state.keeper_memory_journal =
      Observed.settle
        (Observed.answer ~observed_at (keeper, journal))
        t.Knowledge_state.keeper_memory_journal;
    keeper_memory_journal_auth_denied =
      Knowledge_state.String_set.remove keeper t.Knowledge_state.keeper_memory_journal_auth_denied;
  }

let mark_keeper_memory_journal_failed ~at ?active_keeper ~keeper ~reason
    ~retryable ~auth_denied t =
  let keeper_memory_journal_auth_denied =
    if auth_denied then
      Knowledge_state.String_set.add keeper t.Knowledge_state.keeper_memory_journal_auth_denied
    else t.Knowledge_state.keeper_memory_journal_auth_denied
  in
  if not (keeper_matches_slot ~active_keeper ~keeper t.Knowledge_state.keeper_memory_journal t)
  then { t with Knowledge_state.keeper_memory_journal_auth_denied }
  else
    {
      t with
      Knowledge_state.keeper_memory_journal =
        (if auth_denied then Observed.failed ~reason ~retryable ~at
         else Knowledge_state.settle_failed ~reason ~retryable ~at t.Knowledge_state.keeper_memory_journal);
      keeper_memory_journal_auth_denied;
    }

let memory_health_for_keeper ~keeper t =
  match Observed.to_option t.Knowledge_state.memory_health_keeper with
  | Some (k, Some row) when String.equal k keeper -> Some row
  | Some (_, None) | Some _ | None -> health_row_for_keeper ~keeper t

let memory_facts_for_keeper ~keeper t =
  match Observed.to_option (keeper_memory_facts_for ~keeper t) with
  | Some facts when String.equal facts.keeper keeper -> Some facts
  | Some _ | None -> None

let memory_journal_for_keeper ~keeper t =
  match Observed.to_option t.Knowledge_state.keeper_memory_journal with
  | Some (k, j) when String.equal k keeper -> Some j
  | Some _ | None -> None

let toggle_fact_category cat t =
  let collapsed_fact_categories =
    if Knowledge_state.String_set.mem cat t.Knowledge_state.collapsed_fact_categories then
      Knowledge_state.String_set.remove cat t.Knowledge_state.collapsed_fact_categories
    else Knowledge_state.String_set.add cat t.Knowledge_state.collapsed_fact_categories
  in
  { t with Knowledge_state.collapsed_fact_categories }

let move_memory_subview_scroll ?(max_scroll = 0) ~delta t =
  let memory_subview_scroll =
    Store_scroll.clamp_scroll ~max_scroll:(max 0 max_scroll)
      (t.Knowledge_state.memory_subview_scroll + delta)
  in
  { t with Knowledge_state.memory_subview_scroll }

let move_facts_selection ~count ~delta t =
  { t with Knowledge_state.facts_selected_index = Text_util.clamp_index count (t.Knowledge_state.facts_selected_index + delta) }
