open Masc_tui_core
open Masc_tui_protocol

let asks_read (m : Model.t) = Cmd.Get_asks m.attention.ask_reads.generation
let tool_approvals_read (m : Model.t) = Cmd.Get_tool_approvals m.attention.tool_reads.generation

(* Every read of the personal rows goes through these two. A session that may
   not read them gets a view that says why, instead of a GET the RBAC filter
   would drop and leave the view reading forever. *)
let personal_memory_read_of ~keeper ~generation (m : Model.t) personal_memory =
  ( { m with personal_memory }
  , [ Cmd.Http_get
        { epoch = m.epoch
        ; req = Cmd.Get_keeper_personal_memory { keeper; generation }
        }
    ] )

let personal_memory_refused ~keeper reason (m : Model.t) =
  ( { m with
      personal_memory =
        Personal_memory_store.open_not_sent ~keeper reason m.personal_memory
    }
  , [] )

let read_memory_transcript (m : Model.t) =
  match Option.bind m.knowledge.memory_reading Knowledge_memory_reading.reading_turn with
  | None -> m, []
  | Some (keeper, turn) ->
      let req = Cmd.Get_keeper_turn_transcript { keeper; turn_ref = turn.turn_ref } in
      if Rbac_policy.can_fetch_get m.auth_session req then
        m, [Cmd.Http_get { epoch = m.epoch; req }]
      else
        let reason = Say.resolve m.lang (Say.make ~ko:"원문 읽기 권한이 없습니다." ~en:"Transcript access denied.") in
        let knowledge = Knowledge_memory_reading.settle_reading_turn ~keeper ~turn_ref:turn.turn_ref
          (Knowledge_state.Turn_failed reason) m.knowledge in
        {m with knowledge}, []

let refresh_memory_reading ~keeper ~(previous : Model.t) (m : Model.t) =
  let captures model = Observed.to_option (Pane_focus.memory_prompt_captures ~keeper model) in
  let knowledge = Knowledge_memory_store.retain_memory_fact_selection ~keeper
      ~previous:previous.knowledge ~previous_captures:(captures previous) ~captures:(captures m) m.knowledge in
  let m = { m with knowledge } in
  match m.knowledge.memory_reading with
  | Some (Knowledge_state.Reading_ordinary_fact row)
    when String.equal keeper row.keeper && Pane_layout.has_active_memory_reading m ->
    (match Knowledge_memory_store.memory_facts_for_keeper ~keeper m.knowledge with
     | None -> m, []
     | Some facts ->
      let current = match facts.ordinary with
        | Wire_keeper_memory.Memory_store_present store ->
            List.find_map (fun (fact : Wire_keeper_memory.keeper_ordinary_fact) ->
              if String.equal row.fact.memory_id fact.memory_id then Some (store.revision, fact) else None)
              store.facts
        | Memory_store_absent | Memory_store_read_error _ -> None in
      (match current with
       | None -> {m with knowledge = Knowledge_memory_store.close_memory_reading m.knowledge}, []
       | Some (revision, fact) ->
           let captures = Observed.to_option (Pane_focus.memory_prompt_captures ~keeper m) in
           let turns = Memory_turns.of_fact
             (Memory_turns.index ~keeper m.knowledge.memory_turn_window captures) fact in
           let previous = List.nth_opt row.turns row.turn_index in
           let preserved = Option.bind previous (fun selected ->
             List.find_index (fun (turn : Memory_turns.t) -> String.equal turn.turn_ref selected.turn_ref) turns) in
           let entry = Knowledge_state.Reading_ordinary_fact {row with fact; revision; turns;
             turn_index = Option.value ~default:0 preserved;
             transcript = if Option.is_some preserved then row.transcript else Turn_loading} in
           let next = {m with knowledge = {m.knowledge with memory_reading = Some entry}} in
           if Option.is_some preserved || turns = [] then next, [] else read_memory_transcript next))
  | Some (Knowledge_state.Reading_ordinary_fact _ | Knowledge_state.Reading_activity _
          | Knowledge_state.Reading_source_fact _ | Knowledge_state.Reading_source_invalidation _
          | Knowledge_state.Reading_diff_item _)
  | None -> m, []

let open_personal_memory ~keeper (m : Model.t) =
  (* The view takes the tab's body, and a diagram left open would be drawn
     over it. *)
  let m =
    { m with knowledge = Knowledge_memory_store.close_memory_diagram m.knowledge }
  in
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied reason -> personal_memory_refused ~keeper reason m
  | Rbac.Allowed ->
      let personal_memory, generation =
        Personal_memory_store.open_reading ~keeper m.personal_memory
      in
      personal_memory_read_of ~keeper ~generation m personal_memory

let reread_personal_memory (m : Model.t) =
  match Personal_memory_store.view m.personal_memory with
  | None -> (m, [])
  | Some view -> (
      match Rbac.decide m.auth_session Rbac.Admin_only with
      | Rbac.Denied reason ->
          personal_memory_refused ~keeper:view.keeper reason m
      | Rbac.Allowed -> (
          match Personal_memory_store.read_again m.personal_memory with
          | Some (personal_memory, keeper, generation) ->
              personal_memory_read_of ~keeper ~generation m personal_memory
          | None -> (m, [])))

let needs_fetch ~force obs =
  if force then true
  else
    match obs with
    | Observed.Value { freshness = Observed.Fresh; _ } -> false
    | Observed.Failed { retryable = false; _ } -> false
    | Observed.Loading _
    | Observed.Value { freshness = Observed.Stale; _ }
    | Observed.Absent
    | Observed.Unreported
    | Observed.Failed { retryable = true; _ } ->
        true

let needs_read ~force (m : Model.t) = function
  | Observed.Loading read | Observed.Value { reading = Observed.Reading read; _ } ->
      force || read.invalidated
      || not (Observed.read_is_current ~epoch:m.epoch ~now:m.freshness.last_mono read)
  | (Observed.Value { reading = (Observed.Idle | Observed.Read_failed _); _ }
    | Observed.Absent | Observed.Unreported | Observed.Failed _) as slot ->
      needs_fetch ~force slot

let needs_planning ~force (m : Model.t) =
  (* One request supplies both slots. Goals can already be visible while
     the executor is reading Tasks. *)
  let goals = Work_store.goals_read m.work in
  let needs_slot slot = needs_read ~force m slot in
  match goals with
  | Observed.Failed { retryable = false; _ } -> force
  | Observed.Failed _ | Observed.Value _ | Observed.Loading _
  | Observed.Unreported | Observed.Absent ->
      needs_slot goals || needs_slot m.work.planning

let verification_requests_read (work : Work_store.t) =
  Cmd.Get_verifications
    { view = work.verification_view;
      generation = work.verification_generation + 1;
      limit = 50;
      offset = 0;
    }

let verification_rocq_read (work : Work_store.t) =
  Cmd.Get_verification_rocq { generation = work.verification_rocq_generation + 1 }

let add_if cond req acc = if cond then req :: acc else acc

(* The person's own provider accounts and integrations: a session that may
   manage them reads them, and after the server refused it, only a forced
   read asks again. *)
let may_read_own_providers ~force (m : Model.t) =
  Rbac.is_allowed m.auth_session Rbac.Manage_own_provider
  && (force || Option.is_none m.account.own_provider_forbidden)

(* The list of the Keepers a person made, by the same rule. *)
let personal_keepers_reads ~force (m : Model.t) =
  let pk = m.personal_keepers in
  if
    Rbac.is_allowed m.auth_session Rbac.Manage_own_keeper
    && (force || Option.is_none pk.own_keeper_forbidden)
    && needs_fetch ~force pk.keepers
  then [ Cmd.Get_auth_keepers ]
  else []

(* The operator's account usage, current and history, is admin only. A
   session that may not read it asks for nothing, so no view waits on a GET
   the RBAC filter would drop; the view says why instead. *)
let add_runtime_accounts ~force (m : Model.t) acc =
  add_if
    (Rbac_policy.can_fetch_get m.auth_session Cmd.Get_runtime_accounts
     && needs_fetch ~force m.runtime.usage_windows)
    Cmd.Get_runtime_accounts acc

let exact_lane_runs_read = Cmd.Get_exact_lane_runs { limit = 30 }
let wiki_search_read query = Cmd.Get_wiki_search { query; limit = 30 }

let exact_run_detail_due ~force ~run_id (rt : Runtime_state.t) =
  match rt.exact_run_detail with
  | Observed.Value { data = rid, _; freshness = Observed.Fresh; _ } ->
      force || not (String.equal rid run_id)
  | Observed.Loading _
  | Observed.Value { freshness = Observed.Stale; _ }
  | Observed.Absent
  | Observed.Unreported
  | Observed.Failed _ ->
      needs_fetch ~force rt.exact_run_detail

(* The runs of the internal jobs tab. The tab planner and the run-registry
   push both ask through this, so the two cannot name different slots. *)
let add_job_run_reads ~force (rt : Runtime_state.t) acc =
  add_if (needs_fetch ~force rt.exact_lane_runs) exact_lane_runs_read acc

let internal_agent_run_fetches (m : Model.t) =
  let force = false in
  let rt = m.runtime in
  let tab_reqs =
    match m.nav.workspace with
    | Nav.Runtime -> (
        match rt.active_tab with
        | Nav.Runtime_job_runs -> add_job_run_reads ~force rt []
        | Nav.Runtime_models
        | Nav.Runtime_efficiency_spend
        | Nav.Runtime_tools_usage
        | Nav.Runtime_connectors
        | Nav.Runtime_addons_browser ->
            [])
    | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Infra -> []
  in
  let detail_reqs =
    match Model.active_inspector m with
    | Some (Nav.Exact_run_inspector run_id) ->
        []
        |> add_if
             (exact_run_detail_due ~force ~run_id rt)
             (Cmd.Get_exact_lane_run_detail { run_id })
    | Some
        ( Nav.Verification_inspector _
        | Nav.Tool_inspector _
        | Nav.Skill_inspector _
        | Nav.File_inspector _ )
    | None ->
        []
  in
  List.map
    (fun req -> Cmd.Http_get { epoch = m.epoch; req })
    (tab_reqs @ detail_reqs)
  |> Rbac_policy.filter_cmds m.auth_session

let patchbay_runs_fetches (m : Model.t) =
  match Model.active_inspector m with
  | Some _ -> []
  | None ->
      if
        Nav.equal_workspace m.nav.workspace Nav.Runtime
        && Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_job_runs
        && needs_read ~force:false m m.runtime.patchbay_runs
      then
        Rbac_policy.filter_cmds m.auth_session
          [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_patchbay_runs } ]
      else []

let keeper_files_reqs ~force ~name (m : Model.t) =
  let kc = m.keeper_changes in
  let checkouts_needed =
    needs_read ~force m (Keeper_changes_store.checkouts_for ~keeper:name kc)
  in
  let folder_reqs =
    Keeper_changes_store.opened_folders_for ~keeper:name kc
    |> List.filter_map (fun folder ->
        if
          needs_read ~force m
            (Keeper_changes_store.changes_for ~keeper:name ~folder kc)
        then
          Some
            (Cmd.Get_keeper_git_changes
               {
                 keeper = name;
                 folder;
                 generation =
                   Keeper_changes_store.next_changes_generation ~keeper:name
                     ~folder kc;
               })
        else None)
  in
  folder_reqs
  |> add_if checkouts_needed
       (Cmd.Get_keeper_git_checkouts
          {
            keeper = name;
            generation =
              Keeper_changes_store.next_checkouts_generation ~keeper:name kc;
          })

let keeper_files_fetches ?(force = false) (m : Model.t) =
  match Model.active_inspector m with
  | Some _ -> []
  | None -> (
      if
        Nav.equal_workspace m.nav.workspace Nav.Keepers
        && not (Model.is_personal_keepers_mode m)
        && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_files
      then
        match Model.selected_keeper_name m with
        | Some name ->
            List.map
              (fun req -> Cmd.Http_get { epoch = m.epoch; req })
              (keeper_files_reqs ~force ~name m)
            |> Rbac_policy.filter_cmds m.auth_session
        | None -> []
      else [])

let needs_sandbox_fleet ~force (m : Model.t) =
  match m.infra.sandboxes with
  | Observed.Absent -> force
  | (Observed.Unreported | Observed.Loading _ | Observed.Failed _
    | Observed.Value _) as read -> needs_fetch ~force read

let sandbox_needs_roster (m : Model.t) =
  match m.infra.sandboxes with
  | Observed.Absent -> needs_read ~force:false m m.fleet.keepers
  | Observed.Unreported | Observed.Loading _ | Observed.Failed _ | Observed.Value _ -> false

let sandbox_selection_changed ~before (m : Model.t) =
  Nav.equal_workspace m.nav.workspace Nav.Infra
  && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_sandboxes
  && Epoch.equal before.Model.epoch m.epoch
  && not (Option.equal String.equal (Model.selected_sandbox_keeper before)
            (Model.selected_sandbox_keeper m))

let sandbox_detail_fetch ?keeper (m : Model.t) =
  let target =
    match Model.active_inspector m with
    | Some _ -> None
    | None -> (
        match m.nav.workspace with
        | Nav.Keepers
          when (not (Model.is_personal_keepers_mode m))
               && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                    Nav.Keeper_work_sandbox ->
            Option.map
              (fun (k : Wire_keepers_roster.keeper_summary) -> k.name)
              (Fleet_roster.selected_keeper_summary m.fleet)
        | Nav.Infra when Nav.equal_infra_tab m.infra.active_tab Nav.Infra_sandboxes ->
            Model.selected_sandbox_keeper m
        | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra ->
            None)
  in
  match target with
  | Some target
    when Option.fold ~none:true ~some:(String.equal target) keeper
         && Infra_store.keeper_sandbox_needed ~force:false ~keeper:target m.infra ->
      Rbac_policy.filter_cmds m.auth_session
        [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_sandbox { keeper = target } } ]
  | None when Option.is_none keeper && Option.is_none (Model.active_inspector m)
              && Nav.equal_workspace m.nav.workspace Nav.Infra
              && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_sandboxes
              && sandbox_needs_roster m ->
      Rbac_policy.filter_cmds m.auth_session
        [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keepers_roster } ]
  | Some _ | None -> []

let needs_keeper_turn ~force ~keeper (m : Model.t) =
  needs_fetch ~force m.fleet.turns
  || Option.exists
       (fun rows ->
         not (List.exists (fun (row : Wire_keeper_turns.keeper_turn_row) ->
                  String.equal row.keeper_name keeper) rows))
       (Observed.to_option m.fleet.turns)

let candle_ledger_reqs ~force (m : Model.t) acc =
  let due =
    match m.work.candle_ledger with
    | Observed.Value { reading = Observed.Read_failed { retryable = false; _ }; _ } ->
        force
    | (Observed.Value
         { reading = (Observed.Idle | Observed.Reading _
                     | Observed.Read_failed { retryable = true; _ }); _ }
      | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _) as slot ->
        needs_fetch ~force slot
  in
  add_if due (Cmd.Get_candle_ledger { limit = Some 50 }) acc

let shop_receipt_reqs ~force ~name (m : Model.t) requests =
  match m.work.receipt_book with
  | Some book when Model.wardrobe_target ~keeper:name m = Some book.buyer ->
      let due = match book.receipts with
        | Observed.Loading _ | Value { reading = Reading _; _ } -> false
        | Value { reading = Read_failed { retryable = false; _ }; _ } -> force
        | (Value { reading = (Idle | Read_failed { retryable = true; _ }); _ }
          | Absent | Failed _ | Unreported) as receipts -> needs_fetch ~force receipts
      in
      add_if due (Cmd.Get_shop_receipts
        { target = book.buyer; generation = m.work.receipt_generation + 1; before_seq = None }) requests
  | None | Some _ -> requests

let wardrobe_reqs ~force ~name (m : Model.t) requests =
  match Model.wardrobe_target ~keeper:name m with
  | None -> requests
  | Some target ->
      let obs = Work_store.wardrobe_for target m.work in
      add_if (needs_fetch ~force obs && not (Observed.is_loading obs))
        (Cmd.Get_keeper_items { target; generation = m.work.wardrobe_generation + 1 }) requests

let visible_wardrobe_fetches reqs (m : Model.t) =
  match Model.selected_keeper_name m with
  | Some name when Nav.equal_workspace m.nav.workspace Nav.Keepers
                   && not (Model.is_personal_keepers_mode m)
                   && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_work_sandbox ->
      List.map (fun req -> Cmd.Http_get { epoch = m.epoch; req }) (reqs ~name m [])
  | Some _ | None -> []

let candle_account_fetches = visible_wardrobe_fetches (fun ~name m requests ->
  requests |> wardrobe_reqs ~force:false ~name m |> candle_ledger_reqs ~force:false m)

let shop_receipt_fetches = visible_wardrobe_fetches (shop_receipt_reqs ~force:false)

(* The keeper-costs window every view asks for: the server's maximum
   (Dashboard_http_keeper_feeds.keeper_costs_max_window_minutes), so one
   response serves the Keepers table, the keeper dive and Runtime. *)
let keeper_costs_window_minutes = 1440

let add_keeper_costs ~force (m : Model.t) acc =
  add_if
    (needs_fetch ~force m.runtime.keeper_costs)
    (Cmd.Get_keeper_costs { window_minutes = keeper_costs_window_minutes })
    acc

(* Turns the Ctrl+T Context tab plots, newest last. *)
let context_history_turns = 60

let fetches_for_context_drawer ~force (m : Model.t) =
  match Model.target_keeper m with
  | None -> []
  | Some keeper ->
      let records_needed =
        needs_fetch ~force (Fleet_transcript_view.turn_records_for ~keeper m.fleet)
      in
      let internals_needed =
        needs_fetch ~force
          (Knowledge_memory_store.memory_os_internals_for ~keeper m.knowledge)
      in
      []
      |> add_keeper_costs ~force m
      |> add_if
           (needs_fetch ~force m.runtime.efficiency)
           (Cmd.Get_efficiency)
      |> add_if records_needed
           (Cmd.Get_keeper_turn_records
              { keeper; limit = context_history_turns })
      |> add_if internals_needed
           (Cmd.Get_keeper_memory_os_internals { keeper })

let dedup_reqs reqs =
  let rec loop seen acc = function
    | [] -> List.rev acc
    | req :: rest ->
        let key = Cmd.get_request_path req in
        if List.exists (String.equal key) seen then loop seen acc rest
        else loop (key :: seen) (req :: acc) rest
  in
  loop [] [] reqs

let prompt_index_request ~keeper ks =
  Cmd.Get_keeper_prompt_captures
    { keeper; limit = Memory_turns.limit Memory_turns.Hundred;
      generation = Keeper_context_store.next_prompt_generation ks Prompt_index }

let memory_capture_requests ~force ~keeper (m : Model.t) =
  let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
  if (force || not (ks.prompt_capture_auth_denied || ks.prompt_captures_absent)) && needs_read ~force m ks.prompt_captures
  then [prompt_index_request ~keeper ks]
  else []

let turn_records_request name =
  Cmd.Get_keeper_context_turn_records { keeper = name; limit = Some 50; turn_ref = None }

let fetches_for_keeper_context ?(include_cache_outcome = false) ~force ~name
    (m : Model.t) =
  let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
  let needs_next_request =
    include_cache_outcome
    || Keeper_context_store.equal_context_subtab ks.subtab
         Keeper_context_store.Ctx_composition
  in
  let base =
    []
    |> add_if
         (needs_fetch ~force ks.turn_records)
         (turn_records_request name)
    |> add_if
         (needs_next_request
          && (force || not ks.next_request_absent)
          && needs_fetch ~force ks.next_request)
         (Cmd.Get_keeper_next_request { keeper = name })
    |> add_if
         ((not include_cache_outcome)
          && Keeper_context_store.equal_context_subtab ks.subtab
               Keeper_context_store.Ctx_prompt_blocks
          && (force
              || (not ks.prompt_capture_auth_denied
                  && not ks.prompt_captures_absent))
          && needs_read ~force m ks.prompt_captures)
         (prompt_index_request ~keeper:name ks)
    |> add_if
         ((force || (not ks.checkpoints_auth_denied && not ks.checkpoints_absent))
          && needs_fetch ~force ks.checkpoints)
         (Cmd.Get_keeper_checkpoints { keeper = name })
    |> add_if
         ((force || not ks.operator_note_absent)
          && needs_fetch ~force ks.operator_note)
         (Cmd.Get_keeper_operator_note { keeper = name; modal_prefill_id = None })
  in
  match Keeper_context_store.selected_turn_entry ks with
  | None -> base
  | Some entry ->
      let turn_ref = Ids.Turn_ref.to_string entry.record.turn_ref in
      let is_absent_ref opt =
        (not force)
        &&
        match opt with
        | Some r -> String.equal r turn_ref
        | None -> false
      in
      let matches_ref obs =
        match obs with
        | Observed.Value { data = r, _; freshness = Observed.Fresh; _ } ->
            String.equal r turn_ref && not force
        | Observed.Loading _
        | Observed.Value { freshness = Observed.Stale; _ }
        | Observed.Absent
        | Observed.Unreported
        | Observed.Failed _ ->
            false
      in
      let blocked_by_failure obs =
        (not force)
        &&
        match obs with
        | Observed.Failed { retryable = false; _ } -> true
        | Observed.Failed { retryable = true; _ }
        | Observed.Loading _
        | Observed.Value _
        | Observed.Absent
        | Observed.Unreported ->
            false
      in
      let flow_blocked_by_failure = blocked_by_failure ks.turn_flow in
      let want_prompt_blocks =
        (not include_cache_outcome)
        && Keeper_context_store.equal_context_subtab ks.subtab
             Keeper_context_store.Ctx_prompt_blocks
      in
      let is_absent_pair pair opt =
        (not force)
        &&
        match (pair, opt) with
        | (f, t), Some (af, at) -> String.equal f af && String.equal t at
        | (_, _), None -> false
      in
      let exec_ids =
        List.map Ids.Execution_id.to_string entry.record.execution_ids
      in
      let want_provider_input, want_cache_outcome, want_transcript, want_calls =
        if include_cache_outcome then (false, true, false, false)
        else
          match ks.subtab with
          | Keeper_context_store.Ctx_composition -> (false, false, false, false)
          | Keeper_context_store.Ctx_flow -> (false, true, false, true)
          | Keeper_context_store.Ctx_exact_input -> (true, true, false, false)
          | Keeper_context_store.Ctx_input_map -> (true, false, false, false)
          | Keeper_context_store.Ctx_response -> (false, false, true, true)
          | Keeper_context_store.Ctx_prompt_blocks -> (false, false, false, false)
      in
      base
      |> add_if
           (Keeper_context_store.equal_context_subtab ks.subtab
              Keeper_context_store.Ctx_flow
            && (not flow_blocked_by_failure)
            && (not (is_absent_ref ks.absent_turn_flow_ref))
            && not (matches_ref ks.turn_flow))
           (Cmd.Get_keeper_turn_flow
              {
                cursor = ks.flow_cursor;
                generation = ks.flow_generation;
                keeper = name;
                trace_id = entry.record.trace_id;
                turn_id = entry.record.absolute_turn;
                turn_ref;
              })
      |> add_if
           (want_provider_input
            && (force || not ks.provider_input_auth_denied)
            && (not (is_absent_ref ks.absent_provider_input_ref))
            && not (matches_ref ks.provider_input))
           (Cmd.Get_keeper_provider_input { keeper = name; turn_ref })
      |> add_if
           (want_cache_outcome
            && (not (is_absent_ref ks.absent_cache_outcome_ref))
            && not (matches_ref ks.cache_outcome))
           (Cmd.Get_keeper_cache_outcome { keeper = name; turn_ref })
      |> add_if
           (want_transcript
            && (not (is_absent_ref ks.absent_transcript_ref))
            && not (matches_ref ks.turn_transcript))
           (Cmd.Get_keeper_turn_transcript { keeper = name; turn_ref })
      |> add_if
           (want_calls
            && (force || not ks.call_evidence_auth_denied)
            && not (blocked_by_failure ks.call_evidence)
            && (not (is_absent_ref ks.absent_call_evidence_ref))
            && exec_ids <> []
            && not (matches_ref ks.call_evidence))
           (Cmd.Get_keeper_tool_calls
              {
                keeper = name;
                limit = None;
                execution_ids = Some exec_ids;
                turn_ref = Some turn_ref;
              })
      |> add_if
           (want_prompt_blocks
            && (force || not ks.prompt_capture_auth_denied)
            && not (is_absent_ref ks.absent_prompt_capture_ref)
            && needs_read ~force m ks.prompt_capture)
           (Cmd.Get_keeper_prompt_capture
              { keeper = name; turn_ref;
                generation = Keeper_context_store.next_prompt_generation ks
                    (Prompt_detail turn_ref) })
      |> fun acc ->
      if
        want_prompt_blocks
        && Keeper_context_store.equal_prompt_blocks_mode ks.prompt_blocks_mode
             Keeper_context_store.Prompt_mode_block_diff
        && (force || not ks.prompt_capture_auth_denied)
        && needs_read ~force m ks.prompt_diff
      then
        match Keeper_context_store.effective_compare_turn_ref ks with
        | Some from_ref
          when not (is_absent_pair (from_ref, turn_ref) ks.absent_prompt_diff_pair) ->
            Cmd.Get_keeper_prompt_diff
              { keeper = name; from_ref; to_ref = turn_ref;
                generation = Keeper_context_store.next_prompt_generation ks
                    (Prompt_comparison (from_ref, turn_ref)) }
            :: acc
        | Some _ | None -> acc
      else acc

let chat_status_requests ~queue_view ~keeper (m : Model.t) =
  let has_stream request_id =
    match Fleet_state.String_map.find_opt keeper m.fleet.chat_streams with
    | Some stream ->
        (not stream.from_observer)
        && stream.active
        && String.equal stream.request_id request_id
    | None -> false
  in
  Drafts.pending_txs_for_keeper ~keeper m.drafts
  |> List.filter_map (fun (tx : Drafts.pending_message) ->
       match tx.state with
       | Drafts.Delivered | Drafts.No_operation_record | Drafts.Failed_retryable _ -> None
       | Drafts.Sending | Drafts.Queued | Drafts.Pending_processing | Drafts.Interrupting
       | Drafts.Confirming_delivery ->
           let operation_id =
             if queue_view then tx.operation_id
             else if has_stream tx.request_id then None
             else Some (Option.value tx.operation_id ~default:tx.request_id)
           in
           Option.map (fun operation_id -> Cmd.Get_chat_status { keeper; operation_id })
             operation_id)

(* How each message stands that was sent and has no stream of its own to say. *)
let unsettled_message_reads (m : Model.t) =
  m.drafts.pending_txs
  |> List.map (fun (tx : Drafts.pending_message) -> tx.keeper)
  |> List.sort_uniq String.compare
  |> List.concat_map (fun keeper ->
         chat_status_requests ~queue_view:false ~keeper m)

(* How each of the messages stands whose stream ended before it said so. The
   server is at work on the other unsettled ones, and the chat asks this each
   time it is planned. *)
let confirming_message_reads messages =
  List.filter_map
    (fun (tx : Drafts.pending_message) ->
      if Drafts.equal_tx_state tx.state Drafts.Confirming_delivery then
        let operation_id = Option.value tx.operation_id ~default:tx.request_id in
        Some (Cmd.Get_chat_status { keeper = tx.keeper; operation_id })
      else None)
    messages

let confirming_message_fetches (m : Model.t) =
  confirming_message_reads m.drafts.pending_txs
  |> List.map (fun req -> Cmd.Http_get { epoch = m.epoch; req })
  |> Rbac_policy.filter_cmds m.auth_session

let chat_status_fetches ~keeper (m : Model.t) =
  chat_status_requests ~queue_view:false ~keeper m
  |> List.map (fun req -> Cmd.Http_get { epoch = m.epoch; req })

let fetches_for_overlay ~force (m : Model.t) =
  match m.nav.overlay with
  | Some (Nav.Settings _) ->
      let schema_target_mismatch =
        match Observed.to_option m.config.schema with
        | Some s -> not (Config_store.equal_config_target s.target m.config.target)
        | None -> false
      in
      []
      |> add_if
           (not (Preference_writes.busy m.config.preference_writes)
            && needs_fetch ~force m.config.preferences)
           (Cmd.Get_tui_preferences (Preference_writes.generation m.config.preference_writes))
      |> add_if
           (schema_target_mismatch || needs_fetch ~force m.config.schema)
           (Cmd.Get_config_schema m.config.target)
  | Some (Nav.Queue_context Nav.Drawer_context) ->
      let drawer_reqs = fetches_for_context_drawer ~force m in
      let ctx_reqs =
        match Model.target_keeper m with
        | Some name ->
            fetches_for_keeper_context ~include_cache_outcome:true ~force ~name m
        | None -> []
      in
      drawer_reqs @ ctx_reqs
  | Some (Nav.Queue_context Nav.Drawer_queue) ->
      (match Model.target_keeper m with
       | None -> []
       | Some keeper ->
           let read = (Fleet_chat_stream.chat_queue_for ~keeper m.fleet).read in
           let reads =
             if needs_fetch ~force read && (force || not (Observed.is_loading read))
             then Cmd.Get_chat_queue { keeper } :: chat_status_requests ~queue_view:true ~keeper m
             else []
           in
           reads
           |> add_if (needs_keeper_turn ~force ~keeper m) Cmd.Get_keeper_turns
           |> add_if (needs_planning ~force m) Cmd.Get_planning)
  | Some (Nav.Queue_context Nav.Drawer_schedules) ->
      if needs_fetch ~force m.work.schedules then
        [ Cmd.Get_schedules { cursor = None } ]
      else []
  | Some Nav.Account ->
      if may_read_own_providers ~force m then
        []
        |> add_if
             (needs_fetch ~force m.account.provider_accounts)
             (Cmd.provider_accounts_read m.account)
        |> add_if
             (needs_fetch ~force m.account.integrations)
             (Cmd.integrations_read m.account)
      else []
  | Some
      ( Nav.Palette
      | Nav.Incidents
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Help
      | Nav.System_gate _ )
  | None ->
      []

(* Each failure row that stands for a cut reply reads its operation's
   journal, one page after another, until the reply is rebuilt. *)
let cut_reply_reqs ~force ~keeper (m : Model.t) =
  List.filter_map
    (fun (_row_id, operation_id) ->
      let slot = Fleet_transcript_view.cut_reply_for ~keeper ~operation_id m.fleet in
      if needs_fetch ~force slot then
        Option.map
          (fun from ->
            Cmd.Get_chat_operation_events { keeper; operation_id; from })
          (Cut_reply.pending_page slot)
      else None)
    (Fleet_transcript_view.cut_reply_rows ~keeper m.fleet)

let keeper_tab_fetches ~force ~name ~tab (m : Model.t) =
  match tab with
  | Nav.Keeper_chat ->
      let hist_needed =
        match Fleet_state.String_map.find_opt name m.fleet.chat_histories with
        | None -> true
        | Some obs -> needs_fetch ~force obs
      in
      ([]
      |> add_if (needs_keeper_turn ~force ~keeper:name m) Cmd.Get_keeper_turns
      |> add_if hist_needed
           (Cmd.recent_chat_history ~keeper:name))
      (* A Keeper that was still starting could not say. *)
      @ confirming_message_reads (Drafts.pending_txs_for_keeper ~keeper:name m.drafts)
      @ cut_reply_reqs ~force ~keeper:name m
  | Nav.Keeper_trace -> (
      let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
      match ks.trace_section with
      | Keeper_context_store.Trace_context ->
          fetches_for_keeper_context ~force ~name m
      | Keeper_context_store.Trace_tool_calls ->
          []
          |> add_if
               ((force || not ks.tool_stats_absent)
                && needs_fetch ~force ks.tool_stats)
               (Cmd.Get_keeper_tool_stats
                  { keeper = name; window_hours = Some 24 })
          |> add_if
               ((force || not ks.tool_calls_auth_denied)
                && (force || not ks.tool_calls_absent)
                && needs_fetch ~force ks.tool_calls)
               (Cmd.Get_keeper_tool_calls
                  {
                    keeper = name;
                    limit = Some 50;
                    execution_ids = None;
                    turn_ref = None;
                  })
      | Keeper_context_store.Trace_metrics_logs ->
          []
          |> add_if
               (needs_fetch ~force ks.metrics)
               (Cmd.Get_keeper_metrics { keeper = name })
          |> add_if
               (needs_fetch ~force ks.sandbox_logs)
               (Cmd.Get_keeper_sandbox_logs { keeper = name; tail = Some 200 })
      | Keeper_context_store.Trace_runtime ->
          let trace_needed =
            match m.infra.runtime_trace with
            | Observed.Value { data = k, _; freshness = Observed.Fresh; _ } ->
                force || not (String.equal k name)
            | Observed.Loading _
            | Observed.Value { freshness = Observed.Stale; _ }
            | Observed.Absent
            | Observed.Unreported
            | Observed.Failed _ ->
                needs_fetch ~force m.infra.runtime_trace
          in
          []
          |> add_if trace_needed
               (Cmd.Get_keeper_runtime_trace { keeper = name; limit = Some 50 })
      | Keeper_context_store.Trace_causal -> (
          let turns_needed = needs_fetch ~force ks.turn_records in
          let base =
            [] |> add_if turns_needed (turn_records_request name)
          in
          let pinned = Option.is_some ks.pinned_causal_turn_ref in
          (* When viewing the latest turn (index 0) while turn_records is
             stale or loading (e.g. after SSE Keeper_turn_complete), wait for
             the turn list to settle before requesting the waterfall so we do
             not redundantly fetch the previous turn only to discard it.
             A pinned turn_ref jumps directly without waiting on turn_records. *)
          let defer_latest_waterfall =
            (not force)
            && (not pinned)
            && Int.equal ks.selected_turn_idx 0
            && (turns_needed || Observed.is_loading ks.turn_records)
          in
          if defer_latest_waterfall then base
          else
            match Keeper_context_store.active_causal_turn_ref ks with
            | None -> base
            | Some turn_ref ->
                let waterfall_needed =
                  if (not force) && ks.causal_waterfall_auth_denied then false
                  else
                    match ks.causal_waterfall with
                    | Observed.Loading read
                    | Observed.Value { reading = Observed.Reading read; _ } ->
                        force || read.invalidated
                        || not
                             (Observed.read_is_current ~epoch:m.epoch
                                ~now:m.freshness.last_mono read)
                    | Observed.Value
                        {
                          data = stored_ref, _;
                          freshness = Observed.Fresh;
                          reading = (Observed.Idle | Observed.Read_failed _);
                          _;
                        } ->
                        force || not (String.equal stored_ref turn_ref)
                    | Observed.Value
                        {
                          freshness = Observed.Stale;
                          reading = (Observed.Idle | Observed.Read_failed _);
                          _;
                        } ->
                        true
                    | Observed.Failed { retryable = false; _ } -> force
                    | Observed.Failed { retryable = true; _ }
                    | Observed.Absent
                    | Observed.Unreported ->
                        true
                in
                if waterfall_needed then
                  Cmd.Get_causal_waterfall
                    {
                      keeper = name;
                      turn_ref;
                      max_depth = Some Wire_causal_waterfall.default_max_depth;
                      max_nodes = Some Wire_causal_waterfall.default_max_nodes;
                      generation =
                        Keeper_context_store.next_causal_waterfall_generation ks;
                    }
                  :: base
                else base))
  | Nav.Keeper_memory ->
      let diff_needed =
        needs_fetch ~force
          (Knowledge_memory_store.memory_diff_for ~keeper:(Some name)
             ~window:m.knowledge.memory_diff_window m.knowledge)
      in
      let internals_needed =
        needs_fetch ~force
          (Knowledge_memory_store.memory_os_internals_for ~keeper:name m.knowledge)
      in
      let facts_needed =
        (force
         || not
              (Knowledge_state.String_set.mem name
                 m.knowledge.keeper_memory_facts_auth_denied))
        && needs_fetch ~force
             (Knowledge_memory_store.keeper_memory_facts_for ~keeper:name m.knowledge)
      in
      let activity_needed =
        needs_fetch ~force
          (Knowledge_memory_store.keeper_memory_activity_for ~keeper:name m.knowledge)
      in
      let journal_needed =
        (force
         || not
              (Knowledge_state.String_set.mem name
                 m.knowledge.keeper_memory_journal_auth_denied))
        &&
        match m.knowledge.keeper_memory_journal with
        | Observed.Value { data = k, _; freshness = Observed.Fresh; _ } ->
            force || not (String.equal k name)
        | Observed.Loading _
        | Observed.Value { freshness = Observed.Stale; _ }
        | Observed.Absent
        | Observed.Unreported
        | Observed.Failed _ ->
            needs_fetch ~force m.knowledge.keeper_memory_journal
      in
      let fleet_health_needed =
        needs_fetch ~force m.knowledge.keeper_memory_health
      in
      let keeper_health_needed =
        match m.knowledge.memory_health_keeper with
        | Observed.Value { data = k, _; freshness = Observed.Fresh; _ } ->
            force || not (String.equal k name)
        | Observed.Loading _
        | Observed.Value { freshness = Observed.Stale; _ }
        | Observed.Absent
        | Observed.Unreported
        | Observed.Failed _ ->
            needs_fetch ~force m.knowledge.memory_health_keeper
      in
      memory_capture_requests ~force ~keeper:name m
      |> add_if diff_needed
           (Cmd.Get_memory_diff
              {
                keeper = Some name;
                window = m.knowledge.memory_diff_window;
              })
      |> add_if internals_needed
           (Cmd.Get_keeper_memory_os_internals { keeper = name })
      |> add_if facts_needed (Cmd.Get_keeper_memory_facts { keeper = name })
      |> add_if activity_needed
           (Cmd.Get_keeper_memory_activity { keeper = name; limit = 50 })
      |> add_if fleet_health_needed
           (Cmd.Get_keeper_memory_health { keeper = None })
      |> add_if
           (keeper_health_needed
            && Knowledge_state.equal_keeper_memory_subview
                 m.knowledge.keeper_memory_subview Knowledge_state.Kmem_health)
           (Cmd.Get_keeper_memory_health { keeper = Some name })
      |> add_if
           (journal_needed
            && Knowledge_state.equal_keeper_memory_subview
                 m.knowledge.keeper_memory_subview Knowledge_state.Kmem_journal)
           (Cmd.Get_keeper_memory_journal { keeper = name; limit = Some 50 })
  | Nav.Keeper_work_sandbox ->
      let sandbox_needed =
        Infra_store.keeper_sandbox_needed ~force ~keeper:name m.infra
      in
      (* Each Keeper keeps its own Board-attention status slot, so one Keeper's
         fresh value or non-retryable failure never suppresses another's read. *)
      let board_attention_needed =
        needs_fetch ~force
          (Runtime_tools_store.keeper_board_attention_status_for ~keeper:name
             m.runtime)
      in
      []
      |> add_if board_attention_needed
           (Cmd.Get_keeper_board_attention_status { keeper = name })
      |> add_if (needs_planning ~force m) Cmd.Get_planning
      |> add_if
           (needs_fetch ~force m.work.schedules)
           (Cmd.Get_schedules { cursor = None })
      |> add_if
           (needs_fetch ~force m.knowledge.board)
           (Cmd.Get_board_feed
              { filter = Knowledge_board_store.board_filter m.knowledge })
      |> shop_receipt_reqs ~force ~name m
      |> wardrobe_reqs ~force ~name m
      |> add_if sandbox_needed (Cmd.Get_keeper_sandbox { keeper = name })
      |> candle_ledger_reqs ~force m
  | Nav.Keeper_files -> keeper_files_reqs ~force ~name m
  | Nav.Keeper_config ->
      let target = Wire_config.Target_keeper name in
      let schema_needed =
        force
        || not (Config_store.equal_config_target m.config.target target)
        || needs_fetch ~force m.config.schema
      in
      [] |> add_if schema_needed (Cmd.Get_config_schema target)
  | Nav.Keeper_identity ->
      let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
      []
      |> add_if
           (needs_fetch ~force m.keeper_context.oauth_providers)
           Cmd.Get_oauth_providers
      |> add_if
           ((force || not ks.oauth_auth_denied)
            && needs_fetch ~force ks.oauth_attached)
           (Cmd.Get_oauth_attached_tools { keeper = name })
      |> add_if
           ((force || not ks.github_auth_denied)
            && needs_fetch ~force ks.github_identity)
           (Cmd.Get_github_identity { keeper = name })

let add_waiting_inventory ~force ~name (m : Model.t) base =
  let waiting_needed =
    (force
    || not
         (Runtime_tools_store.is_keeper_waiting_inventory_absent ~keeper:name
            m.runtime))
    &&
    match m.runtime.keeper_waiting_inventory with
    | Observed.Value { data = prev_k, _; freshness = Observed.Fresh; _ } ->
        force || not (String.equal prev_k name)
    | Observed.Absent -> true
    | Observed.Loading _
    | Observed.Value { freshness = Observed.Stale; _ }
    | Observed.Unreported
    | Observed.Failed _ ->
        needs_fetch ~force m.runtime.keeper_waiting_inventory
  in
  if waiting_needed then Cmd.Get_keeper_waiting_inventory { keeper = name } :: base
  else base

(* Every keeper tab sits under the dive header, whose KPI strip shows the
   keeper's cost and tokens from keeper-costs. *)
let fetches_for_keeper_tab ~force ~name ~tab (m : Model.t) =
  keeper_tab_fetches ~force ~name ~tab m
  |> add_keeper_costs ~force m
  |> add_waiting_inventory ~force ~name m

let fetches_for_inspector ~force (m : Model.t) =
  match Model.active_inspector m with
  | None -> []
  | Some (Nav.Verification_inspector req_id) ->
      let extra =
        let ev_reqs =
          if (not force) && m.work.verification_evidence_auth_denied then []
          else
            let needed =
              match m.work.verification_evidence with
              | Observed.Value { data = vid, _; freshness = Observed.Fresh; _ } ->
                  force || not (String.equal vid req_id)
              | Observed.Loading _
              | Observed.Value { freshness = Observed.Stale; _ }
              | Observed.Absent
              | Observed.Unreported
              | Observed.Failed _ ->
                  needs_fetch ~force m.work.verification_evidence
            in
            if not needed then []
            else
              match
                List.find_opt
                  (fun (v : Wire_verification.verification_request) ->
                    String.equal v.request_id req_id)
                  (Work_store.verifications_list m.work)
              with
              | Some v ->
                  [
                    Cmd.Get_verification_evidence
                      { task_id = v.task_id; verification_id = v.request_id };
                  ]
              | None -> []
        in
        ev_reqs
        |> add_if
             (needs_fetch ~force m.work.verification_summary)
             Cmd.Get_verification_summary
        |> add_if
             (Work_store.equal_verification_dive_tab m.work.verification_dive_tab
                Work_store.Verif_tab_rocq && needs_read ~force m m.work.verification_rocq)
             (verification_rocq_read m.work)
      in
      ([]
      |> add_if (needs_planning ~force m) Cmd.Get_planning
      |> add_if
           (needs_fetch ~force m.work.verifications)
           (verification_requests_read m.work))
      @ extra
  | Some (Nav.Tool_inspector _) -> [] (* [tool_reads] owns both queries. *)
  | Some (Nav.Skill_inspector _) ->
      []
      |> add_if (needs_fetch ~force m.runtime.skills) Cmd.Get_skills
      |> add_if
           ((force
            || (not m.runtime.skill_editor_sources_absent)
               && not m.runtime.skill_editor_sources_auth_denied)
           && needs_fetch ~force m.runtime.skill_editor_sources)
           Cmd.Get_skill_editor_sources
  | Some (Nav.Exact_run_inspector run_id) ->
      []
      |> add_if
           (exact_run_detail_due ~force ~run_id m.runtime)
           (Cmd.Get_exact_lane_run_detail { run_id })
  | Some (Nav.File_inspector peek) ->
      let read =
        Infra_store.file_peek_state ~keeper:peek.keeper ~path:peek.path m.infra
      in
      []
      |> add_if (needs_fetch ~force read && (force || not (Observed.is_loading read)))
           (Cmd.Get_workspace_file
              { scope = Wire_infra.Ws_keeper peek.keeper; path = peek.path })

let system_logs_req level =
  Cmd.Get_system_logs { limit = Some Infra_store.max_logs; level }

let level_logs_reqs (m : Model.t) =
  List.map
    (fun level -> system_logs_req (Some level))
    (Option.to_list (Infra_store.log_level m.infra))

let level_logs_fetches (m : Model.t) =
  List.map
    (fun req -> Cmd.Http_get { epoch = m.epoch; req })
    (level_logs_reqs m)

let artifact_detail_req (a : Wire_artifacts.artifact_entry) (m : Model.t) =
  Cmd.Get_artifact_detail
    { id = a.id;
      revision = Knowledge_documents_store.artifact_revision_to_read a m.knowledge }

(* The Wiki tab shows the selected page's body, so it needs that page unless
   the slot already holds it fresh. A page that names an artifact by its title
   needs the artifact list too. An inspector covers the tab, so nothing is
   asked while one is open. *)
let selected_wiki_page_reqs ~force (m : Model.t) =
  match (Model.active_inspector m, m.knowledge.active_tab) with
  | Some _, _
  | None, (Nav.Knowledge_board | Nav.Knowledge_artifacts | Nav.Knowledge_memory) ->
      []
  | None, Nav.Knowledge_wiki -> (
      match Knowledge_documents_store.selected_wiki_slug m.knowledge with
      | None -> []
      | Some slug ->
          let page = Knowledge_documents_store.wiki_page_for ~slug m.knowledge in
          let artifact_list_req =
            match Observed.to_option page with
            | Some detail
              when Knowledge_documents_store.wiki_page_names_artifacts_by_title detail
                   && needs_fetch ~force m.knowledge.artifacts ->
                [
                  Cmd.Get_artifacts
                    { generation = m.knowledge.artifact_list_generation };
                ]
            | Some _ | None -> []
          in
          (if needs_fetch ~force page then [ Cmd.Get_wiki_page { page = slug } ]
           else [])
          @ artifact_list_req)

(* Entry, explicit refresh, bootstrap and an observation notice all name
   the same consumer. A tool inspector hides the underlying aggregate. *)
let tool_reads ~force ~daily_stream (m : Model.t) =
  let rt = m.runtime in
  let usage = rt.tool_usage in
  let series query =
    if daily_stream && query = Tool_usage.daily then []
    else
      add_if (needs_read ~force m (Tool_usage.observation query usage))
        (Cmd.Get_tool_series query) []
  in
  let catalog keeper actions =
    match keeper with
    | Some name when needs_read ~force m (Tool_dashboard.surface ~keeper:name rt.tools_dashboard) ->
        Cmd.Get_tools_catalog { keeper } :: actions
    | Some _ | None ->
        add_if (needs_read ~force m (Tool_dashboard.catalog rt.tools_dashboard))
          (Cmd.Get_tools_catalog {keeper = None}) actions
  in
  match Model.active_inspector m with
  | Some (Nav.Tool_inspector name) ->
      (match Tool_usage.for_tool usage (Runtime_tools_store.tool_backend ~name rt) with
       | None -> []
       | Some query -> catalog None (series query))
  | Some (Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _
         | Nav.Verification_inspector _) -> []
  | None ->
      match m.nav.workspace with
      | Nav.Pulse -> series Tool_usage.daily
      | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Infra -> []
      | Nav.Runtime ->
          match rt.active_tab with
          | Nav.Runtime_efficiency_spend -> series Tool_usage.daily
          | Nav.Runtime_models | Nav.Runtime_addons_browser | Nav.Runtime_connectors
          | Nav.Runtime_job_runs ->
              []
          | Nav.Runtime_tools_usage ->
              match rt.tools_subview with
              | Tools_usage_calls -> series (Tool_usage.selected usage)
              | Tools_catalog_tree -> catalog None []
              | Tools_keeper_skills -> catalog (Model.tools_surface_keeper m) []
              | Tools_quality_gate ->
                  let window_hours = Tool_usage.hours (Tool_usage.window usage) in
                  add_if ((force || not rt.tool_quality_absent) && needs_fetch ~force rt.tool_quality)
                    (Cmd.Get_tool_quality { window_hours }) []
              | Tools_prompts_presets -> []

let tools_roster_reads ~(before : Model.t) (m : Model.t) =
  if Option.is_some (Model.active_inspector m)
     || not (Nav.equal_workspace m.nav.workspace Nav.Runtime)
     || not (Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_tools_usage)
  then []
  else
    let requests =
      match m.runtime.tools_subview with
      | Tools_catalog_tree | Tools_usage_calls | Tools_prompts_presets -> []
      | Tools_keeper_skills | Tools_quality_gate as view ->
        match Model.tools_surface_keeper m with
        | None -> []
        | Some name when not (Fleet_roster.roster_refresh_required before.fleet)
                         && Option.equal String.equal (Some name) (Model.tools_surface_keeper before) -> []
        | Some name ->
          if Runtime_state.equal_tools_subview view Tools_keeper_skills then
            tool_reads ~force:false ~daily_stream:false m
          else add_waiting_inventory ~force:false ~name m []
    in
    List.map (fun req -> Cmd.Http_get {epoch = m.epoch; req}) requests

let tool_metrics_changed (m : Model.t) =
  let daily_stream =
    Option.exists Health.is_transport_live m.freshness.view_stream
    && List.exists (Subscriptions.equal_stream_kind Subscriptions.Stream_tool_metrics_series)
         (Subscriptions.plan m)
  in
  let runtime =
    { m.runtime with
      (* A live transport suppresses redundant GETs only while it is
         subscribed. Leaving before delivery still owes the next view a read. *)
      tool_usage = Tool_usage.invalidate ~now:m.freshness.last_mono m.runtime.tool_usage
    ; tool_quality = Observed.invalidate m.runtime.tool_quality
    ; tools_dashboard = Tool_dashboard.invalidate ~now:m.freshness.last_mono m.runtime.tools_dashboard
    }
  in
  let next = { m with runtime } in
  let cmds =
    tool_reads ~force:false ~daily_stream next
    |> List.map (fun req -> Cmd.Http_get { epoch = m.epoch; req })
    |> Rbac_policy.filter_cmds m.auth_session
  in
  next, cmds

let fetches_for_workspace ~force (m : Model.t) =
  match m.nav.workspace with
  | Nav.Pulse ->
      []
      |> add_if (needs_fetch ~force m.fleet.shell) Cmd.Get_dashboard_shell
      |> add_if (needs_read ~force m m.fleet.keepers) Cmd.Get_keepers_roster
      |> add_if
           (needs_fetch ~force m.runtime.runtime_resolved)
           Cmd.Get_runtime_resolved
      |> add_if
           (needs_read ~force m m.runtime.reliability_scorecard)
           Cmd.Get_reliability_scorecard
      |> add_runtime_accounts ~force m
      |> add_if
           (needs_fetch ~force m.knowledge.board)
           (Cmd.Get_board_feed
              { filter = Knowledge_board_store.board_filter m.knowledge })
      |> add_if
           (needs_fetch ~force m.knowledge.world_memory)
           Cmd.Get_world_memory
      |> add_if
           (needs_fetch ~force m.work.asks)
           (asks_read m)
      |> add_if (needs_fetch ~force m.work.tool_approvals) (tool_approvals_read m)
      |> add_if (needs_fetch ~force m.work.gate_pending) Cmd.Get_gate_pending
      |> add_if (needs_planning ~force m) Cmd.Get_planning
      |> add_if
           (needs_fetch ~force m.work.verifications)
           (verification_requests_read m.work)
      |> add_if
           (needs_fetch ~force m.work.schedules)
           (Cmd.Get_schedules { cursor = None })
      |> add_if
           (needs_fetch ~force m.runtime.lane_addon_asks)
           (Cmd.Get_lane_addon_asks { include_resolved = false })
      |> candle_ledger_reqs ~force m
      |> add_if (needs_sandbox_fleet ~force m) Cmd.Get_sandboxes
      |> add_if
           (needs_fetch ~force m.runtime.models_metrics)
           (Cmd.Get_models_metrics
                  {
                    window_minutes = Wire_model_metrics.models_chart_window_minutes;
                    bucket_minutes = Wire_model_metrics.models_chart_bucket_minutes;
                  })
      |> add_if
           (needs_fetch ~force m.runtime.runtime_metrics)
           Cmd.Get_runtime_metrics
      |> add_keeper_costs ~force m
      |> add_if
           (needs_fetch ~force m.runtime.efficiency)
           (Cmd.Get_efficiency)
  | Nav.Work -> (
      match m.work.active_tab with
      | Nav.Work_pipeline ->
          []
          |> add_if
               (needs_planning ~force m) Cmd.Get_planning
          |> add_if
               (needs_fetch ~force m.work.verifications)
               (verification_requests_read m.work)
      | Nav.Work_tasks ->
          []
          |> add_if (needs_planning ~force m) Cmd.Get_planning
          |> add_if
               (needs_fetch ~force m.work.verifications)
               (verification_requests_read m.work)
      | Nav.Work_schedules ->
          if Model.is_zoomed_active m then
            (match m.work.schedule_history with
            | Some (query, _, view) when needs_fetch ~force view ->
                [ Cmd.Get_schedule_history query ]
            | Some _ | None -> [])
          else
            []
            |> add_if (needs_fetch ~force m.work.schedule_page)
                 (Cmd.Get_schedule_page m.work.schedule_query)
      | Nav.Work_inbox ->
          []
          |> add_if
               (needs_fetch ~force m.work.asks)
               (asks_read m)
          |> add_if
               (needs_fetch ~force m.work.tool_approvals)
               (tool_approvals_read m)
          |> add_if
               (needs_fetch ~force m.work.gate_snapshot
               || needs_fetch ~force m.work.gate_pending)
               Cmd.Get_gate_pending
          |> add_if
               (needs_fetch ~force (Work_store.goals_read m.work))
               Cmd.Get_planning
          |> add_if
               ((force || not m.work.tool_approval_modes_absent)
               && needs_fetch ~force m.work.tool_approval_modes)
               Cmd.Get_tool_approval_modes
          |> add_if
               ((force
                || (not m.work.late_approval_absent)
                   && not m.work.late_approval_auth_denied)
               && needs_fetch ~force m.work.late_approval_attempts)
               Cmd.Get_late_approval_attempts
      | Nav.Work_candle_scorecard ->
          []
          |> candle_ledger_reqs ~force m
          |> add_if (needs_fetch ~force m.fleet.shell) Cmd.Get_dashboard_shell
      | Nav.Work_harness ->
          []
          |> add_if
               ((force || not (Observed.is_loading m.work.harness_read))
               && needs_fetch ~force m.work.harness_read)
               Cmd.Get_harness_health)
  | Nav.Knowledge -> (
      match m.knowledge.active_tab with
      | Nav.Knowledge_board ->
          let selected_thread_req =
            match Knowledge_board_store.board_detail_post_id m.knowledge with
            | None -> []
            | Some post_id ->
                let thread_matches =
                  match m.knowledge.active_thread with
                  | Observed.Value { data = tp, _; freshness = Observed.Fresh; _ } ->
                      String.equal tp.id post_id && not force
                  | Observed.Failed { retryable = false; _ }
                  | Observed.Loading _
                    when not force ->
                      Knowledge_state.targets_post ~post_id m.knowledge
                  | Observed.Loading _
                  | Observed.Value { freshness = Observed.Stale; _ }
                  | Observed.Absent
                  | Observed.Unreported
                  | Observed.Failed _ ->
                      false
                in
                if thread_matches then []
                else
                  [
                    Cmd.Get_board_thread { post_id };
                  ]
          in
          ([]
          |> add_if
               (needs_fetch ~force m.knowledge.board)
               (Cmd.Get_board_feed
                  { filter = Knowledge_board_store.board_filter m.knowledge })
          |> add_if
               (needs_fetch ~force m.knowledge.board_hearths)
               Cmd.Get_board_hearths)
          @ selected_thread_req
      | Nav.Knowledge_wiki ->
          let wiki_search_q = String.trim m.knowledge.filter_query in
          let needs_wiki_search =
            (not (String.equal wiki_search_q ""))
            &&
            (needs_fetch ~force m.knowledge.wiki_search
            || (Option.is_some (Observed.to_option m.knowledge.wiki_search)
                && Option.is_none
                     (Knowledge_documents_store.wiki_search_matching_query m.knowledge)))
          in
          ([]
          |> add_if
               (needs_fetch ~force m.knowledge.wiki_index)
               Cmd.Get_wiki_index
          |> add_if (needs_fetch ~force m.knowledge.wiki_lint) Cmd.Get_wiki_lint
          |> add_if
               (needs_fetch ~force m.knowledge.wiki_log)
               (Cmd.Get_wiki_log { limit = 30 })
          |> add_if needs_wiki_search
               (wiki_search_read wiki_search_q))
          @ selected_wiki_page_reqs ~force m
      | Nav.Knowledge_artifacts ->
          let selected_artifact_req =
            match Knowledge_documents_store.selected_artifact m.knowledge with
            | None -> []
            | Some a ->
                let detail_matches =
                  match Knowledge_documents_store.artifact_observation_for_entry a m.knowledge with
                  | Observed.Value { freshness = Observed.Fresh; _ }
                  | Observed.Failed { retryable = false; _ } ->
                      not force
                  | Observed.Loading _
                  | Observed.Value { freshness = Observed.Stale; _ }
                  | Observed.Absent
                  | Observed.Unreported
                  | Observed.Failed { retryable = true; _ } ->
                      false
                in
                if detail_matches then [] else [ artifact_detail_req a m ]
          in
          ([]
          |> add_if (needs_fetch ~force m.knowledge.artifacts)
               (Cmd.Get_artifacts { generation = m.knowledge.artifact_list_generation })
          |> add_if
               (needs_fetch ~force m.knowledge.artifact_checks)
               Cmd.Get_artifact_checks)
          @ selected_artifact_req
      | Nav.Knowledge_memory ->
          let keeper_scoped_reqs =
            match m.knowledge.memory_diff_keeper with
            | None -> []
            | Some keeper ->
                let internals_needed =
                  needs_fetch ~force
                    (Knowledge_memory_store.memory_os_internals_for ~keeper m.knowledge)
                in
                let facts_needed =
                  (force
                   || not
                        (Knowledge_state.String_set.mem keeper
                           m.knowledge.keeper_memory_facts_auth_denied))
                  && needs_fetch ~force
                       (Knowledge_memory_store.keeper_memory_facts_for ~keeper
                          m.knowledge)
                in
                let activity_needed =
                  needs_fetch ~force
                    (Knowledge_memory_store.keeper_memory_activity_for ~keeper
                       m.knowledge)
                in
                memory_capture_requests ~force ~keeper m
                |> add_if internals_needed
                     (Cmd.Get_keeper_memory_os_internals { keeper })
                |> add_if facts_needed
                     (Cmd.Get_keeper_memory_facts { keeper })
                |> add_if activity_needed
                     (Cmd.Get_keeper_memory_activity { keeper; limit = 50 })
          in
          let diff_needed =
            needs_fetch ~force (Knowledge_memory_store.current_memory_diff m.knowledge)
          in
          ([]
          |> add_if
               (needs_fetch ~force m.knowledge.world_memory)
               Cmd.Get_world_memory
          |> add_if
               (needs_fetch ~force m.knowledge.keeper_memory_health)
               (Cmd.Get_keeper_memory_health { keeper = None })
          |> add_if
               (Knowledge_state.equal_memory_subview m.knowledge.memory_subview
                  Knowledge_state.Mem_health_ledger
                && (force || not m.knowledge.workspace_memory_ledger_auth_denied)
                && needs_fetch ~force m.knowledge.workspace_memory_ledger)
               Cmd.Get_workspace_memory_ledger
          |> add_if
               (Knowledge_state.equal_memory_subview m.knowledge.memory_subview
                  Knowledge_state.Mem_context
                && (force || not m.knowledge.workspace_memory_context_auth_denied)
                && needs_fetch ~force m.knowledge.workspace_memory_context)
               Cmd.Get_workspace_memory_context
          |> add_if diff_needed
               (Cmd.Get_memory_diff
                  {
                    keeper = m.knowledge.memory_diff_keeper;
                    window = m.knowledge.memory_diff_window;
                  }))
          @ keeper_scoped_reqs)
  | Nav.Keepers ->
      if Model.is_personal_keepers_mode m then
        let pk = m.personal_keepers in
        let keepers_allowed =
          Rbac.is_allowed m.auth_session Rbac.Manage_own_keeper
        in
        let keepers_req = personal_keepers_reads ~force m in
        let provider_req =
          if
            may_read_own_providers ~force m
            && needs_fetch ~force m.account.provider_accounts
          then [ (Cmd.provider_accounts_read m.account) ]
          else []
        in
        let conv_req =
          if
            (not keepers_allowed)
            || ((not force)
                && (Option.is_some pk.own_keeper_forbidden
                    || Option.is_some pk.conversation_forbidden))
          then []
          else
            match Personal_keepers_store.selected_keeper_id pk with
            | None -> []
            | Some keeper_id ->
                let req_cid = pk.requested_conversation_id in
                let already_fresh =
                  (not force)
                  &&
                  match pk.conversation with
                  | Observed.Value { data = k, snap; freshness = Observed.Fresh; _ } ->
                      String.equal k keeper_id
                      &&
                      (match req_cid with
                      | None ->
                          Option.equal String.equal snap.conversation_id
                            snap.current_conversation_id
                      | Some wanted ->
                          Option.equal String.equal snap.conversation_id
                            (Some wanted))
                  | Observed.Failed { retryable = false; _ } -> true
                  | Observed.Loading _
                  | Observed.Value { freshness = Observed.Stale; _ }
                  | Observed.Absent
                  | Observed.Unreported
                  | Observed.Failed { retryable = true; _ } ->
                      false
                in
                if already_fresh then []
                else
                  [
                    Cmd.Get_auth_keeper_conversation
                      { keeper_id; conversation_id = req_cid };
                  ]
        in
        keepers_req @ provider_req @ conv_req
      else
        let embedded_dive_reqs =
          match Model.selected_keeper_name m with
          | Some name ->
              fetches_for_keeper_tab ~force ~name
                ~tab:m.fleet.keeper_dive_tab m
          | None -> []
        in
        ([]
        |> add_if (needs_read ~force m m.fleet.keepers) Cmd.Get_keepers_roster
        |> add_if (needs_fetch ~force m.fleet.turns) Cmd.Get_keeper_turns
        |> add_if (needs_sandbox_fleet ~force m) Cmd.Get_sandboxes
        |> add_keeper_costs ~force m
        (* The list's next-due column reads the active schedules. *)
        |> add_if
             (needs_fetch ~force m.work.schedules)
             (Cmd.Get_schedules { cursor = None })
        (* The dive header's runtime label, the chat and the image pills
           draw the runtime options in [Query.runtimeResolved], another Runtime
           screen read shared through the store. *)
        |> add_if
             (needs_fetch ~force m.runtime.runtime_resolved)
             Cmd.Get_runtime_resolved
        (* The runtime label names the account its provider runs on, which
           the setup inventory holds. *)
        |> add_if
             (needs_fetch ~force m.runtime.setup_inventory)
             Cmd.Get_setup_inventory)
        @ embedded_dive_reqs
  | Nav.Runtime -> (
      match m.runtime.active_tab with
      | Nav.Runtime_models ->
          let request = Cmd.Get_model_settings m.runtime.models.settings_generation in
          []
          |> add_if
               (Rbac_policy.can_fetch_get m.auth_session request
               && needs_read ~force m m.runtime.models.settings)
               request
      | Nav.Runtime_efficiency_spend ->
          []
          |> add_if
               (needs_fetch ~force m.runtime.models_metrics)
               (Cmd.Get_models_metrics
                  {
                    window_minutes = Wire_model_metrics.models_chart_window_minutes;
                    bucket_minutes = Wire_model_metrics.models_chart_bucket_minutes;
                  })
          |> add_if
               (needs_fetch ~force m.runtime.runtime_metrics)
               Cmd.Get_runtime_metrics
          |> add_if
               (needs_fetch ~force m.runtime.efficiency)
               (Cmd.Get_efficiency)
          |> add_keeper_costs ~force m
      | Nav.Runtime_job_runs ->
          add_job_run_reads ~force m.runtime []
          |> add_if
               (needs_read ~force m m.runtime.patchbay_runs)
               Cmd.Get_patchbay_runs
      | Nav.Runtime_tools_usage ->
          let quality_reqs =
            match m.runtime.tools_subview with
            | Runtime_state.Tools_quality_gate ->
                let wait_req =
                  match Model.tools_surface_keeper m with
                  | None -> []
                  | Some keeper ->
                      add_waiting_inventory ~force ~name:keeper m []
                in
                let since_hours = Tool_usage.hours (Tool_usage.window m.runtime.tool_usage) in
                let gate_win_mins = Int.min 1440 (since_hours * 60) in
                ([]
                |> add_if
                     ((force || not m.runtime.gate_tool_events_absent)
                     && needs_fetch ~force m.runtime.gate_tool_events)
                     (Cmd.Get_gate_tool_events
                        { window_minutes = Some gate_win_mins }))
                @ wait_req
            | Runtime_state.Tools_keeper_skills ->
                []
                |> add_if (needs_fetch ~force m.runtime.skills) Cmd.Get_skills
                |> add_if
                     ((force
                      || (not m.runtime.skill_editor_sources_absent)
                         && not m.runtime.skill_editor_sources_auth_denied)
                     && needs_fetch ~force m.runtime.skill_editor_sources)
                     Cmd.Get_skill_editor_sources
            | Runtime_state.Tools_prompts_presets ->
                let presets_allowed =
                  force
                  || (not m.runtime.presets_absent)
                     && not m.runtime.presets_auth_denied
                in
                let preset_detail_req =
                  if not presets_allowed then []
                  else
                    match m.runtime.pp_section with
                    | Runtime_state.Sec_presets -> (
                        match Runtime_prompts_store.selected_preset_manifest m.runtime with
                        | Some p ->
                            let needed =
                              match m.runtime.preset_detail with
                              | Observed.Value { data = n, _; freshness = Observed.Fresh; _ }
                                ->
                                  force || not (String.equal n p.name)
                              | Observed.Loading _
                              | Observed.Value { freshness = Observed.Stale; _ }
                              | Observed.Absent
                              | Observed.Unreported
                              | Observed.Failed _ ->
                                  needs_fetch ~force m.runtime.preset_detail
                            in
                            if needed then
                              [ Cmd.Get_preset_show { name = p.name } ]
                            else []
                        | None -> [])
                    | Runtime_state.Sec_prompts
                    | Runtime_state.Sec_async_requests ->
                        []
                in
                ([]
                |> add_if
                     ((force || not m.runtime.prompts_absent)
                     && needs_fetch ~force m.runtime.prompts_catalog)
                     Cmd.Get_prompts
                |> add_if
                     (presets_allowed
                     && needs_fetch ~force m.runtime.presets_listing)
                     Cmd.Get_presets
                |> add_if
                     ((force
                      || (not m.runtime.async_requests_absent)
                         && not m.runtime.async_requests_auth_denied)
                     && needs_fetch ~force m.runtime.async_requests)
                     Cmd.Get_async_requests)
                @ preset_detail_req
            | Runtime_state.Tools_usage_calls
            | Runtime_state.Tools_catalog_tree ->
                []
          in
          quality_reqs
      | Nav.Runtime_connectors ->
          let name_reqs =
            match Runtime_connectors_store.selected_connector m.runtime with
            | None -> []
            | Some c ->
                let scope = Wire_connectors.Channel_names in
                let page = Runtime_connectors_store.connector_name_page ~connector_id:c.connector_id ~scope m.runtime in
                (match page with
                | Observed.Loading current
                | Observed.Value { reading = Observed.Reading current; _ }
                  when Epoch.equal current.epoch m.epoch -> []
                | Observed.Value
                    { reading = (Observed.Idle | Observed.Reading _ | Observed.Read_failed _); _ }
                | Observed.Loading _ | Observed.Failed _ | Observed.Absent | Observed.Unreported ->
                    [] |> add_if (needs_fetch ~force page)
                            (Cmd.Get_connector_names { connector = c.connector_id; scope }))
          in
          ([]
          |> add_if (needs_fetch ~force m.runtime.connectors)
               (Cmd.Get_connectors m.runtime.connector_generation)
          |> add_if (needs_fetch ~force m.runtime.mcp_clients) Cmd.Get_mcp_clients
          |> add_if (needs_fetch ~force m.runtime.browser_lane) Cmd.Get_browser_lane)
          @ name_reqs
      | Nav.Runtime_addons_browser ->
          let catalog_reqs =
            if m.runtime.addon_view <> Catalog then []
            else
              let preview_req =
                match Runtime_addons_store.selected_addon_catalog_entry m.runtime with
                | Some (Wire_lane_addon_packages.Catalog_package { manifest_path; _ }) ->
                    let needed =
                      match m.runtime.addon_package_preview with
                      | Observed.Value { data = mp, _; freshness = Observed.Fresh; _ } ->
                          force || not (String.equal mp manifest_path)
                      | Observed.Loading _
                      | Observed.Value { freshness = Observed.Stale; _ }
                      | Observed.Absent
                      | Observed.Unreported
                      | Observed.Failed _ ->
                          needs_fetch ~force m.runtime.addon_package_preview
                    in
                    if not needed then []
                    else [ Cmd.Get_addon_package_preview { manifest_path } ]
                | Some (Wire_lane_addon_packages.Catalog_issue _)
                | None ->
                    []
              in
              ([]
              |> add_if
                   (needs_fetch ~force m.runtime.addon_package_catalog)
                   Cmd.Get_addon_package_catalog)
              @ preview_req
          in
          (match m.runtime.addon_view with
          | History ->
              [] |> add_if (needs_read ~force m m.runtime.addon_history) Cmd.Get_addon_history
          | Logs `History -> Addon_inspector_reads.requested ~force m
          | Catalog -> catalog_reqs
          | Installations | Logs `Current | Browser ->
              Addon_inspector_reads.requested ~force m
              |> add_if (needs_fetch ~force m.runtime.lane_addons) Cmd.Get_lane_addons
              |> add_if (needs_fetch ~force m.runtime.lane_addon_asks)
                   (Cmd.Get_lane_addon_asks { include_resolved = false })
              |> add_if (m.runtime.addon_view = Browser && needs_fetch ~force m.runtime.browser_lane)
                   Cmd.Get_browser_lane))
  | Nav.Infra -> (
      match m.infra.active_tab with
      | Nav.Infra_sandboxes ->
          let keeper_req =
            match Model.selected_sandbox_keeper m with
            | Some keeper
              when Infra_store.keeper_sandbox_needed ~force ~keeper m.infra ->
                [ Cmd.Get_keeper_sandbox { keeper } ]
            | Some _ | None -> []
          in
          ([]
          |> add_if (sandbox_needs_roster m) Cmd.Get_keepers_roster
          |> add_if (needs_sandbox_fleet ~force m) Cmd.Get_sandboxes)
          @ keeper_req
      | Nav.Infra_repos_changes -> (
          let base_reqs =
            []
            |> add_if
                 (needs_fetch ~force m.infra.repositories)
                 Cmd.Get_repositories
          in
          (* A slot holding another repository's answer reads as unreported
             for the selected one, so [needs_fetch] asks for it. *)
          match Infra_store.selected_repo_activity m.infra with
          | Some (repo, activity) ->
              let detail_obs =
                Infra_store.repository_detail_for ~repo_id:repo.id m.infra
              in
              base_reqs
              |> add_if
                   (needs_fetch ~force detail_obs)
                   (Cmd.Get_repository_detail { repo_id = repo.id })
              |> add_if
                   (needs_fetch ~force activity)
                   (Cmd.Get_repository_activity { repo_id = repo.id })
          | None -> base_reqs)
      | Nav.Infra_code ->
          let sc = m.infra.code.scope in
          let cur_file_opt = Infra_store.active_code_file_path m.infra in
          let git_status_reqs =
            let needed =
              match m.infra.code.git_status with
              | Observed.Value { data = s, _; freshness = Observed.Fresh; _ } ->
                  force || not (Wire_infra.equal_workspace_scope s sc)
              | Observed.Loading _
              | Observed.Value { freshness = Observed.Stale; _ }
              | Observed.Absent
              | Observed.Unreported
              | Observed.Failed _ ->
                  needs_fetch ~force m.infra.code.git_status
            in
            if not needed then [] else [ Cmd.Get_git_status { scope = sc } ]
          in
          let mode_reqs =
            match m.infra.code.right_mode with
            | Infra_store.Code_file -> (
                (* A file is first read when the person opens it. *)
                match
                  Infra_store.code_file_answer m.infra m.infra.code.open_file
                with
                | Some (path, _) when needs_read ~force m m.infra.code.open_file ->
                    [ Cmd.Get_workspace_file { scope = sc; path } ]
                | Some _ | None -> [])
            | Infra_store.Code_search_results | Infra_store.Code_lsp_results -> []
            | Infra_store.Code_git_status -> git_status_reqs
            | Infra_store.Code_git_branches ->
                let needed =
                  match m.infra.code.git_branches with
                  | Observed.Value { data = s, _; freshness = Observed.Fresh; _ } ->
                      force || not (Wire_infra.equal_workspace_scope s sc)
                  | Observed.Loading _
                  | Observed.Value { freshness = Observed.Stale; _ }
                  | Observed.Absent
                  | Observed.Unreported
                  | Observed.Failed _ ->
                      needs_fetch ~force m.infra.code.git_branches
                in
                if not needed then [] else [ Cmd.Get_git_branches { scope = sc } ]
            | Infra_store.Code_git_worktrees ->
                let needed =
                  match m.infra.code.git_worktrees with
                  | Observed.Value { data = s, _; freshness = Observed.Fresh; _ } ->
                      force || not (Wire_infra.equal_workspace_scope s sc)
                  | Observed.Loading _
                  | Observed.Value { freshness = Observed.Stale; _ }
                  | Observed.Absent
                  | Observed.Unreported
                  | Observed.Failed _ ->
                      needs_fetch ~force m.infra.code.git_worktrees
                in
                if not needed then []
                else [ Cmd.Get_git_worktrees { scope = sc } ]
            | Infra_store.Code_git_blame -> (
                match cur_file_opt with
                | None -> []
                | Some path ->
                    let needed =
                      match m.infra.code.git_blame with
                      | Observed.Value { data = s, p, _; freshness = Observed.Fresh; _ } ->
                          force
                          || not
                               (Wire_infra.equal_workspace_scope s sc
                                && String.equal p path)
                      | Observed.Loading _
                      | Observed.Value { freshness = Observed.Stale; _ }
                      | Observed.Absent
                      | Observed.Unreported
                      | Observed.Failed _ ->
                          needs_fetch ~force m.infra.code.git_blame
                    in
                    if not needed then []
                    else [ Cmd.Get_git_blame { scope = sc; path } ])
            | Infra_store.Code_git_log -> (
                match cur_file_opt with
                | None -> []
                | Some path ->
                    let needed =
                      match m.infra.code.git_log with
                      | Observed.Value { data = s, p, _; freshness = Observed.Fresh; _ } ->
                          force
                          || not
                               (Wire_infra.equal_workspace_scope s sc
                                && String.equal p path)
                      | Observed.Loading _
                      | Observed.Value { freshness = Observed.Stale; _ }
                      | Observed.Absent
                      | Observed.Unreported
                      | Observed.Failed _ ->
                          needs_fetch ~force m.infra.code.git_log
                    in
                    if not needed then []
                    else [ Cmd.Get_git_log { scope = sc; path } ])
            | Infra_store.Code_review -> (
                (* The diff follows the selected change, never the tree. *)
                let selected =
                  Option.bind (Infra_store.review_selected_index m.infra)
                    (fun i ->
                      List.nth_opt (Infra_store.review_changes m.infra) i)
                in
                git_status_reqs
                @
                match selected with
                | None -> []
                | Some { Wire_infra.path; _ } ->
                    let needed =
                      match m.infra.code.git_diff with
                      | Observed.Value { data = s, p, _; freshness = Observed.Fresh; _ } ->
                          force
                          || not
                               (Wire_infra.equal_workspace_scope s sc
                                && String.equal p path)
                      | Observed.Loading _
                      | Observed.Value { freshness = Observed.Stale; _ }
                      | Observed.Absent
                      | Observed.Unreported
                      | Observed.Failed _ ->
                          needs_fetch ~force m.infra.code.git_diff
                    in
                    if not needed then []
                    else [ Cmd.Get_git_diff { scope = sc; path } ])
          in
          ([]
          |> add_if
               (force || not m.infra.code.tree_loaded)
               (Cmd.Get_workspace_children { scope = sc; dir = "" }))
          @ mode_reqs
      | Nav.Infra_activity_logs ->
          (if force || not m.infra.logs_loaded then
             system_logs_req None :: level_logs_reqs m
           else [])
          |> add_if
               (force || not m.infra.activity_events_loaded)
               Cmd.Get_activity_events
          |> add_if (needs_fetch ~force m.fleet.turns) Cmd.Get_keeper_turns)

(* The reads the rail's attention count is built from
   ([Model.rebuild_attention]). The rail is drawn on every screen. *)
let attention_reads m =
  [
    asks_read m;
    tool_approvals_read m;
    Cmd.Get_gate_pending;
    Cmd.Get_planning;
  ]

let image_inspector_cmds (m : Model.t) =
  match m.nav.overlay with
  | Some (Nav.System_gate Nav.Media_viewer) -> (
      match m.image_inspector with
      | Some st -> (
          match st.fetched with
          | Observed.Unreported -> (
              match Image_inspector_model.current_inspected_image st with
              | Some img ->
                  [
                    Cmd.Fetch_inspector_image
                      { epoch = m.epoch; url = img.media_path; format_png = true };
                  ]
              | None -> [])
          | Observed.Loading _
          | Observed.Value _
          | Observed.Absent
          | Observed.Failed _ ->
              [])
      | None -> [])
  | Some
      ( Nav.System_gate
          (Nav.Auth_gate | Nav.Server_offline | Nav.Micro_viewport)
      | Nav.Palette
      | Nav.Account
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Help )
  | None ->
      []

let plan_view ~force ~also (m : Model.t) =
  let reqs =
    fetches_for_workspace ~force m
    @ tool_reads ~force ~daily_stream:false m
    @ fetches_for_inspector ~force m
    @ fetches_for_overlay ~force m
    @ also
    |> add_if
         (Observed.is_stale m.runtime.lane_addon_asks && needs_read ~force m m.runtime.lane_addon_asks)
         (Cmd.Get_lane_addon_asks { include_resolved = false })
    |> dedup_reqs
  in
  let get_cmds = List.map (fun req -> Cmd.Http_get { epoch = m.epoch; req }) reqs in
  let mcp_schema_cmds =
    let on_tool_surface =
      match Model.active_inspector m with
      | Some (Nav.Tool_inspector _) -> true
      | Some
          ( Nav.Verification_inspector _
          | Nav.Skill_inspector _
          | Nav.Exact_run_inspector _ | Nav.File_inspector _ ) ->
          false
      | None ->
          Nav.equal_workspace m.nav.workspace Nav.Runtime
          && Nav.equal_runtime_tab m.runtime.active_tab
               Nav.Runtime_tools_usage
    in
    let should_fetch_mcp =
      on_tool_surface
      &&
      match m.runtime.mcp_tools_list with
      | Observed.Value { freshness = Observed.Fresh; _ }
      | Observed.Loading _
      | Observed.Failed { retryable = false; _ } ->
          force
      | Observed.Value { freshness = Observed.Stale; _ }
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed { retryable = true; _ } ->
          true
    in
    if should_fetch_mcp then
      [
        Cmd.Http_post
          {
            epoch = m.epoch;
            req = Cmd.Post_mcp_tools_list { rpc_id = m.runtime.mcp_next_rpc_id };
          };
      ]
    else []
  in
  let skill_read_cmds =
    match Model.active_inspector m with
    | Some (Nav.Skill_inspector ref_s) -> (
        (* Wait for a fresh [skills] snapshot before reading SKILL.md so a
           post-Save reload never sends a stale content_revision (HTTP 409). *)
        let skills_fresh =
          match m.runtime.skills with
          | Observed.Value { freshness = Observed.Fresh; _ } -> true
          | Observed.Value { freshness = Observed.Stale; _ }
          | Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ->
              false
        in
        let need_read =
          skills_fresh
          &&
          match m.runtime.skill_editor_loaded with
          | Observed.Value { data = r, _; freshness = Observed.Fresh; _ }
            when String.equal r ref_s ->
              force
          | Observed.Loading _ | Observed.Failed { retryable = false; _ } ->
              force
          | Observed.Value { freshness = Observed.Fresh | Observed.Stale; _ }
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed { retryable = true; _ } ->
              true
        in
        if not need_read then []
        else
          match Runtime_skills_store.find_skill_surface ~reference:ref_s m.runtime with
          | Some { reference_json = Some reference_json; _ } ->
              [
                Cmd.Http_post
                  {
                    epoch = m.epoch;
                    req =
                      Cmd.Post_skill_editor_read
                        { reference = ref_s; reference_json };
                  };
              ]
          | Some { reference_json = None; _ } | None -> [])
    | Some
        ( Nav.Verification_inspector _
        | Nav.Tool_inspector _
        | Nav.Exact_run_inspector _ | Nav.File_inspector _ )
    | None ->
        []
  in
  Rbac_policy.filter_cmds m.auth_session
    (get_cmds @ mcp_schema_cmds @ skill_read_cmds @ image_inspector_cmds m)

let fetches_for_current_view ?(force = false) m = plan_view ~force ~also:[] m

let board_reads_for_new_filter ~(before : Model.t) (m : Model.t) =
  if
    Wire_board.Feed_filter.equal
      (Knowledge_board_store.board_filter before.knowledge)
      (Knowledge_board_store.board_filter m.knowledge)
  then []
  else
    List.filter
      ((function
        | Cmd.Http_get { req = Cmd.Get_board_feed _; _ } -> true
        | _ -> false) [@warning "-4"])
      (fetches_for_current_view m)

let fetches_for_whole_screen m = plan_view ~force:true ~also:(attention_reads m) m

(* The sidebar's Keepers, the rail's disk warning and the project's name are on
   every screen too. *)
let fetches_after_lost_notices m =
  plan_view ~force:true
    ~also:
      (Cmd.Get_dashboard_shell :: Cmd.Get_keepers_roster :: Cmd.Get_sandboxes
       :: (attention_reads m @ unsettled_message_reads m))
    m

let overlay_fetches (m : Model.t) =
  List.map
    (fun req -> Cmd.Http_get { epoch = m.epoch; req })
    (fetches_for_overlay ~force:false m)
  |> Rbac_policy.filter_cmds m.auth_session

let provider_accounts_fetch (m : Model.t) =
  if
    may_read_own_providers ~force:false m
    && needs_fetch ~force:false m.account.provider_accounts
  then [ Cmd.Http_get { epoch = m.epoch; req = (Cmd.provider_accounts_read m.account) } ]
  else []

let personal_keepers_fetch (m : Model.t) =
  List.map
    (fun req -> Cmd.Http_get { epoch = m.epoch; req })
    (personal_keepers_reads ~force:false m)

(* The keeper's Chat transcript is on screen on the Keepers workspace Chat tab
   with no dive open. *)
let chat_tab_shown ~keeper (m : Model.t) =
  match Model.active_inspector m with
  | Some _ -> false
  | None ->
      (not (Model.is_personal_keepers_mode m))
      && Nav.equal_workspace m.nav.workspace Nav.Keepers
      && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_chat
      && Option.equal String.equal (Model.selected_keeper_name m) (Some keeper)

let cut_reply_fetches ~keeper (m : Model.t) =
  if chat_tab_shown ~keeper m then
    List.map
      (fun req -> Cmd.Http_get { epoch = m.epoch; req })
      (cut_reply_reqs ~force:false ~keeper m)
    |> Rbac_policy.filter_cmds m.auth_session
  else []

let active_chat_keeper (m : Model.t) =
  match Model.active_inspector m with
  | Some _ -> None
  | None ->
      if
        (not (Model.is_personal_keepers_mode m))
        && Nav.equal_workspace m.nav.workspace Nav.Keepers
        && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_chat
      then Model.selected_keeper_name m
      else None

let max_chat_tool_result_fetches = 6

let hydrate_chat_tool_results ?(allow_next_page = false) ?keeper (m : Model.t) =
  let target_opt =
    match keeper with
    | Some k -> if chat_tab_shown ~keeper:k m then Some k else None
    | None -> active_chat_keeper m
  in
  match (target_opt, Chat_tool_groups.tools_mode m) with
  | None, _ | Some _, Masc_tui_keymap.Slash.Tools_compact -> (m, [])
  | Some keeper, (Masc_tui_keymap.Slash.Tools_results | Masc_tui_keymap.Slash.Tools_full)
    when not
           (Rbac_policy.can_fetch_get m.auth_session
              (Cmd.Get_keeper_tool_result
                 {
                   keeper;
                   execution_id = "";
                   offset = None;
                   max_bytes = None;
                   source_id = None;
                 })) ->
      (m, [])
  | ( Some keeper
    , (Masc_tui_keymap.Slash.Tools_results | Masc_tui_keymap.Slash.Tools_full) ) ->
      let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
      if ks.tool_result_auth_denied then (m, [])
      else
        let sections = Chat_transcript.project_transcript ~model:m ~keeper in
        let rev_eids = ref [] in
        let push_eid = function
          | Some eid when not (String.equal (String.trim eid) "") ->
              rev_eids := eid :: !rev_eids
          | Some _ | None -> ()
        in
        List.iter
          (function
            | Chat_transcript.Section_history msgs ->
                List.iter
                  (fun (msg : Wire_chat_history.chat_message) ->
                    (match msg.role with
                    | Wire_chat_history.Role_tool -> push_eid msg.execution_id
                    | Wire_chat_history.Role_user
                    | Wire_chat_history.Role_peer _
                    | Wire_chat_history.Role_assistant
                    | Wire_chat_history.Role_system
                    | Wire_chat_history.Role_approval _
                    | Wire_chat_history.Role_request_failure ->
                        ());
                    List.iter
                      (fun (step : Wire_chat_history.trace_tool_step) ->
                        push_eid step.execution_id)
                      msg.trace_tools)
                  msgs
            | Chat_transcript.Section_stream sp ->
                List.iter
                  (fun (tc : Fleet_state.active_tool_call) ->
                    push_eid tc.execution_id)
                  sp.buf.tools
            | Chat_transcript.Section_active_turn _
            | Chat_transcript.Section_pending _ ->
                ())
          sections;
        (* Deduplicate keeping most recent execution_ids first. *)
        let rec dedup seen acc = function
          | [] -> List.rev acc
          | eid :: rest ->
              if List.exists (String.equal eid) seen then dedup seen acc rest
              else dedup (eid :: seen) (eid :: acc) rest
        in
        let recent_eids = dedup [] [] !rev_eids in
        let rec plan count ks_store acc = function
          | [] -> (ks_store, List.rev acc)
          | _ when count >= max_chat_tool_result_fetches ->
              (ks_store, List.rev acc)
          | eid :: rest -> (
              let cur_ks = Keeper_context_store.get_keeper ~keeper ks_store in
              match
                Keeper_context_store.next_tool_result_params ~allow_next_page
                  ~refetch_when_eof:false ~execution_id:eid cur_ks
              with
              | None -> plan count ks_store acc rest
              | Some params ->
                  let ks_store =
                    Keeper_context_store.mark_tool_result_inflight ~keeper
                      ~execution_id:eid ks_store
                  in
                  let cmd =
                    Cmd.Http_get
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Get_keeper_tool_result
                            {
                              keeper;
                              execution_id = eid;
                              offset = Some params.offset;
                              max_bytes = Some params.max_bytes;
                              source_id = params.source_id;
                            };
                      }
                  in
                  plan (count + 1) ks_store (cmd :: acc) rest)
        in
        let keeper_context, cmds = plan 0 m.keeper_context [] recent_eids in
        ({ m with keeper_context }, cmds)

let selected_wiki_page_fetch (m : Model.t) =
  let wiki_tab_shown =
    Nav.equal_workspace m.nav.workspace Nav.Knowledge
    && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_wiki
  in
  if wiki_tab_shown then
    List.map
      (fun req -> Cmd.Http_get { epoch = m.epoch; req })
      (selected_wiki_page_reqs ~force:false m)
    |> Rbac_policy.filter_cmds m.auth_session
  else []

let bootstrap_fetches (m : Model.t) =
  let core_reqs =
    [
      Cmd.Get_tui_preferences (Preference_writes.generation m.config.preference_writes);
      Cmd.Get_dashboard_shell;
      Cmd.Get_keepers_roster;
      asks_read m;
      tool_approvals_read m;
      Cmd.Get_gate_pending;
      Cmd.Get_planning;
      Cmd.Get_schedules { cursor = None };
      Cmd.Get_lane_addon_asks { include_resolved = false };
    ]
  in
  let view_reqs =
    fetches_for_workspace ~force:true m
    @ tool_reads ~force:true ~daily_stream:false m
    @ fetches_for_inspector ~force:true m
    @ fetches_for_overlay ~force:true m
  in
  let needs_turns =
    Option.is_some m.fleet.turns_scope_since && needs_fetch ~force:false m.fleet.turns
  in
  let get_cmds =
    dedup_reqs
      (add_if needs_turns Cmd.Get_keeper_turns
         (core_reqs @ view_reqs @ confirming_message_reads m.drafts.pending_txs))
    |> List.map (fun req -> Cmd.Http_get { epoch = m.epoch; req })
  in
  Rbac_policy.filter_cmds m.auth_session
    (get_cmds @ image_inspector_cmds m)

let keeper_lifecycle_refresh_fetches ?(refresh_context = false) ~name (m : Model.t) =
  let selected =
    Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Keepers
    && Option.equal String.equal (Model.selected_keeper_name m) (Some name)
  in
  let tab_reqs =
    if selected then fetches_for_keeper_tab ~force:true ~name ~tab:m.fleet.keeper_dive_tab m
    else []
  in
  let context =
    if not refresh_context then []
    else
      let shared = [Cmd.Get_dashboard_shell; Cmd.Get_keeper_turns] in
      if not selected then shared
      else
        let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
        turn_records_request name :: shared
        |> add_if (not ks.checkpoints_auth_denied) (Cmd.Get_keeper_checkpoints { keeper = name })
  in
  dedup_reqs (Cmd.Get_keepers_roster :: tab_reqs @ context)
  |> List.map (fun req -> Cmd.Http_get { epoch = m.epoch; req })
  |> Rbac_policy.filter_cmds m.auth_session
