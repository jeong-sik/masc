open Masc_tui_core
open Masc_tui_protocol

let knowledge_memory_subview_lines ~width (k : Knowledge_state.t) :
    Detail_text.styled_line list =
  let w = max 20 width in
  let lines = ref [] in
  let push ?(tone = Detail_text.Line_plain) s = lines := Detail_text.styled_line ~tone s :: !lines in
  let push_all ?(tone = Detail_text.Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let alert_tone = function
    | Wire_keeper_memory_health.Alert_error -> Detail_text.Line_error
    | Wire_keeper_memory_health.Alert_warn -> Detail_text.Line_warn
  in
  match k.memory_subview with
  | Knowledge_state.Mem_diff_flow -> []
  | Knowledge_state.Mem_health_ledger ->
      push ~tone:Detail_text.Line_section "Memory Health of Keepers You Can Read";
      (match k.keeper_memory_health with
      | Observed.Failed { reason; _ } ->
          push ~tone:Detail_text.Line_error ("  [error] " ^ reason)
      | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          push "  (loading keeper memory health...)"
      | Observed.Value { data = fleet; _ } ->
          let total_facts, total_invalidations, total_alerts, warn_alerts, error_alerts =
            Wire_keeper_memory_health.memory_health_fleet_totals fleet
          in
          (* A row with an error and no snapshot adds no facts and no
             invalidations. One that has its snapshot lacks only its commit
             log. *)
          let unread =
            List.length
              (List.filter
                 (fun (row : Wire_keeper_memory_health.keeper_memory_health_row) ->
                   Option.is_some row.read_error && not row.snapshot_present)
                 fleet)
          in
          push_all
            (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"  "
               (Printf.sprintf
                  "Keepers: %d%s · Facts: %d · Invalidations: %d · Alerts: %d \
                   (warn=%d err=%d)"
                  (List.length fleet)
                  (if unread > 0 then Printf.sprintf " (%d not read)" unread
                   else "")
                  total_facts total_invalidations total_alerts warn_alerts
                  error_alerts));
          List.iter
            (fun (row : Wire_keeper_memory_health.keeper_memory_health_row) ->
              push
                (Printf.sprintf
                   "  %s r%d · facts=%d (obs=%d der=%d src=%d) inv=%d \
                    alerts=%d"
                   row.keeper_id row.revision row.facts row.observed_facts
                   row.derived_facts row.source_facts row.support_invalidations
                   (List.length row.alerts));
              List.iter
                (fun (al : Wire_keeper_memory_health.memory_health_alert) ->
                  push_all ~tone:(alert_tone al.severity)
                    (Detail_text.wrap_lines ~width:w
                       (Printf.sprintf "    [%s/%s] %s"
                          (Wire_keeper_memory_health.memory_health_alert_severity_to_string
                             al.severity)
                          (Wire_keeper_memory_health.memory_health_alert_code_to_string
                             al.code)
                          al.message)))
                row.alerts)
            fleet);
      push ~tone:Detail_text.Line_section "Workspace Memory Ledger";
      (match k.workspace_memory_ledger with
      | Observed.Failed { reason; _ } ->
          push ~tone:Detail_text.Line_error
            ("  [auth/error] " ^ reason
            ^ (if k.workspace_memory_ledger_auth_denied then
                 " (requires CanReadState — press [r] to retry)"
               else ""))
      | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          push "  (loading workspace memory ledger...)"
      | Observed.Value { data = led; _ } ->
          push
            (Printf.sprintf "  Status: %s · Claims: %d · Conflicts: %d · Facts: %d"
               led.status (List.length led.claims) (List.length led.conflicts)
               (List.length led.facts));
          Option.iter (fun sha -> push ("  SHA-256: " ^ sha)) led.ledger_sha256;
          List.iter
            (fun (cid, text) ->
              push_all
                (Detail_text.wrap_lines ~width:w (Printf.sprintf "  [claim %s] %s" cid text)))
            led.claims;
          List.iter
            (fun (cid, desc) ->
              push_all ~tone:Detail_text.Line_error
                (Detail_text.wrap_lines ~width:w
                   (Printf.sprintf "  [conflict %s] %s" cid desc)))
            led.conflicts;
          List.iter
            (fun (f : Wire_workspace_memory.workspace_ledger_fact) ->
              let txt = Option.value ~default:"-" f.claim_text in
              push_all
                (Detail_text.wrap_lines ~width:w
                   (Printf.sprintf "  [%s/%s] %s" f.disposition_kind
                      f.source_state txt)))
            led.facts);
      List.rev !lines
  | Knowledge_state.Mem_context ->
      push ~tone:Detail_text.Line_section "Workspace Memory Context";
      (match k.workspace_memory_context with
      | Observed.Failed { reason; _ } ->
          push ~tone:Detail_text.Line_error
            ("  [auth/error] " ^ reason
            ^ (if k.workspace_memory_context_auth_denied then
                 " (requires CanReadState — press [r] to retry)"
               else ""))
      | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          push "  (loading workspace memory context...)"
      | Observed.Value { data = ctx; _ } ->
          let obs_str = function
            | Wire_workspace_memory.Ctx_missing -> "missing"
            | Wire_workspace_memory.Ctx_unavailable r -> "unavailable(" ^ r ^ ")"
            | Wire_workspace_memory.Ctx_available { revision; fact_count } ->
                Printf.sprintf "r%d %d facts" revision fact_count
          in
          (match ctx.discovery with
          | Wire_workspace_memory.Discovery_available keepers ->
              push
                (Printf.sprintf "  Discovery: available (%d keepers)"
                   (List.length keepers));
              List.iter
                (fun (kp : Wire_workspace_memory.workspace_context_keeper) ->
                  push
                    (Printf.sprintf "  %-20s ordinary: %-18s source: %s"
                       kp.keeper_id (obs_str kp.ordinary)
                       (obs_str kp.source_bound)))
                keepers
          | Wire_workspace_memory.Discovery_unavailable detail ->
              push "  Discovery: unavailable (0 keepers)";
              push ("  Detail: " ^ detail)));
      List.rev !lines

let detail_width width = max 20 width

let facts_category_rows ~w ~selected ~collapsed (cat, items) =
  let mark = if selected then ">" else " " in
  let arrow = if collapsed then "▸" else "▾" in
  let tone =
    if selected then Detail_text.Line_selected else Detail_text.Line_plain
  in
  Detail_text.styled_line ~tone
    (Printf.sprintf "%s %s %s (%d)" mark arrow cat (List.length items))
  ::
  (if collapsed then []
   else
     List.concat_map
       (fun (f : Wire_keeper_memory.keeper_ordinary_fact) ->
         List.map
           (fun s -> Detail_text.styled_line s)
           (Detail_text.wrap_lines ~width:w
              (Printf.sprintf "    · [%s] %s"
                 (Wire_keeper_memory.memory_fact_origin_to_string f.origin)
                 f.claim)))
       items)

let keeper_memory_subview_lines ~width ~name (k : Knowledge_state.t) :
    Detail_text.styled_line list =
  let w = detail_width width in
  let lines = ref [] in
  let push ?(tone = Detail_text.Line_plain) s = lines := Detail_text.styled_line ~tone s :: !lines in
  let push_all ?(tone = Detail_text.Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let alert_tone = function
    | Wire_keeper_memory_health.Alert_error -> Detail_text.Line_error
    | Wire_keeper_memory_health.Alert_warn -> Detail_text.Line_warn
  in
  match k.keeper_memory_subview with
  | Knowledge_state.Kmem_diff_flow -> []
  | Knowledge_state.Kmem_health ->
      push ~tone:Detail_text.Line_section ("Memory Health: " ^ name);
      (match Knowledge_memory_store.memory_health_for_keeper ~keeper:name k with
      | None -> (
          match k.memory_health_keeper with
          | Observed.Failed { reason; _ } ->
              push ~tone:Detail_text.Line_error ("  [auth/error] " ^ reason)
          | Observed.Loading _ | Observed.Unreported | Observed.Absent
          | Observed.Value _ ->
              push "  (no health observation for this keeper yet)")
      | Some row ->
          push
            (Printf.sprintf
               "  Revision: r%d · Snapshot: %s (%d B)"
               row.revision
               (if row.snapshot_present then "present" else "absent")
               row.snapshot_bytes);
          push
            (Printf.sprintf
               "  Facts: %d (observed=%d · derived=%d · source=%d)"
               row.facts row.observed_facts row.derived_facts row.source_facts);
          push
            (Printf.sprintf
               "  Delta: +%d/-%d · Invalidations: %d (source=%d) · Failures: \
                lib=%d vis=%d"
               row.added row.removed row.support_invalidations
               row.source_invalidations row.librarian_failures
               row.vision_ingest_errors);
          Option.iter (fun e -> push ("  Read error: " ^ e)) row.read_error;
          Option.iter
            (fun e -> push ("  Source read error: " ^ e))
            row.source_read_error;
          if row.alerts = [] then push "  Alerts: none"
          else (
            push (Printf.sprintf "  Alerts (%d):" (List.length row.alerts));
            List.iter
              (fun (al : Wire_keeper_memory_health.memory_health_alert) ->
                push_all ~tone:(alert_tone al.severity)
                  (Detail_text.wrap_lines ~width:w
                     (Printf.sprintf "    [%s/%s] %s: %s"
                        (Wire_keeper_memory_health.memory_health_alert_severity_to_string
                           al.severity)
                        (Wire_keeper_memory_health.memory_health_alert_code_to_string
                           al.code)
                        al.label al.message)))
              row.alerts));
      (match Knowledge_memory_store.memory_os_internals_for ~keeper:name k with
      | Observed.Value { data = internals; _ } when String.equal internals.keeper name ->
          let compaction = internals.compaction in
          let compaction_summary =
            match compaction.read_error with
            | Some reason -> "cmp:read error: " ^ reason
            | None when compaction.present ->
                Printf.sprintf "cmp:%dep/%dt/%dB" compaction.epoch_count
                  compaction.archived_turns_count compaction.anchor_bytes
            | None -> "cmp:none"
          in
          let turns = internals.canonical_turns in
          let turns_summary =
            match turns.read_error with
            | Some reason -> "turns:read error: " ^ reason
            | None when turns.present ->
                Printf.sprintf "turns:%d(%s,rst:%d)" turns.turn_count
                  (Option.value turns.latest_runtime_kind ~default:"?")
                  turns.history_resets_count
            | None -> "turns:none"
          in
          let digest = internals.memory_digest in
          let digest_summary =
            if digest.present then
              let revision =
                match digest.revision with Some r -> Printf.sprintf "r%d" r | None -> "r?"
              in
              Printf.sprintf "dig:%s/%df/%dB" revision digest.fact_count digest.bytes
            else "dig:none"
          in
          let molt = internals.librarian_molt in
          let molt_summary =
            match molt.pending_molt_kind with
            | None -> "molt:clear"
            | Some kind ->
                let categories =
                  match molt.pending_molt_categories with
                  | [] -> ""
                  | categories -> "(" ^ String.concat "," categories ^ ")"
                in
                "molt:" ^ kind ^ categories
          in
          push_all
            (Detail_text.wrap_lines ~width:w
               (Printf.sprintf "  OS %s · %s · %s · %s"
                  compaction_summary turns_summary digest_summary molt_summary))
      | Observed.Failed { reason; _ } ->
          push_all (Detail_text.wrap_lines ~width:w ("  OS read error: " ^ reason))
      | Observed.Value _ | Observed.Unreported | Observed.Absent | Observed.Loading _ -> ());
      List.rev !lines
  | Knowledge_state.Kmem_facts_tree ->
      push ~tone:Detail_text.Line_section
        ("Facts Tree: " ^ name ^ " ([Space/Enter] fold/expand)");
      (match Knowledge_memory_store.memory_facts_for_keeper ~keeper:name k with
      | None -> (
          match Knowledge_memory_store.keeper_memory_facts_for ~keeper:name k with
          | Observed.Failed { reason; _ } ->
              push ~tone:Detail_text.Line_error
                ("  [auth/error] " ^ reason
                ^ (if
                     Knowledge_state.String_set.mem name
                       k.keeper_memory_facts_auth_denied
                   then " (requires CanAdmin — press [r] to retry)"
                   else ""))
          | Observed.Loading _ | Observed.Unreported | Observed.Absent
          | Observed.Value _ ->
              push "  (loading /api/v1/keepers/:name/memory-facts...)")
      | Some facts ->
          let ord_rev, ord_facts, ord_invs, ord_err =
            match facts.ordinary with
            | Wire_keeper_memory.Memory_store_present om ->
                ( Some om.revision
                , om.facts
                , List.length om.support_invalidations
                , None )
            | Wire_keeper_memory.Memory_store_absent -> (None, [], 0, None)
            | Wire_keeper_memory.Memory_store_read_error e -> (None, [], 0, Some e)
          in
          let src_facts, src_invs, src_err =
            match facts.source_bound with
            | Wire_keeper_memory.Memory_store_present sm ->
                (sm.facts, List.length sm.invalidations, None)
            | Wire_keeper_memory.Memory_store_absent -> ([], 0, None)
            | Wire_keeper_memory.Memory_store_read_error e -> ([], 0, Some e)
          in
          let rev_s =
            match ord_rev with Some r -> Printf.sprintf "r%d" r | None -> "-"
          in
          push
            (Printf.sprintf
               "  Ordinary (%s): %d · Source-bound: %d · Invalidations: %d+%d"
               rev_s (List.length ord_facts) (List.length src_facts) ord_invs
               src_invs);
          Option.iter (fun e -> push ("  Ordinary error: " ^ e)) ord_err;
          Option.iter (fun e -> push ("  Source error: " ^ e)) src_err;
          let cats = Memory_diagram_open.keeper_facts_categories facts in
          let sel =
            Text_util.clamp_index (List.length cats) k.facts_selected_index
          in
          List.iteri
            (fun idx (cat, items) ->
              let collapsed =
                Knowledge_state.String_set.mem cat k.collapsed_fact_categories
              in
              List.iter
                (fun row -> lines := row :: !lines)
                (facts_category_rows ~w ~selected:(idx = sel) ~collapsed
                   (cat, items)))
            cats;
          if src_facts <> [] then (
            push ~tone:Detail_text.Line_section
              (Printf.sprintf "Source-Bound Facts (%d)"
                 (List.length src_facts));
            List.iter
              (fun (sf : Wire_keeper_memory.keeper_source_fact) ->
                push_all
                  (Detail_text.wrap_lines ~width:w
                     (Printf.sprintf "  · %s (%s)" sf.claim sf.path)))
              src_facts));
      List.rev !lines
  | Knowledge_state.Kmem_journal ->
      push ~tone:Detail_text.Line_section ("Memory Journal & Activity: " ^ name);
      (match Knowledge_memory_store.memory_journal_for_keeper ~keeper:name k with
      | None -> (
          match k.keeper_memory_journal with
          | Observed.Failed { reason; _ } ->
              push ~tone:Detail_text.Line_error
                ("  [auth/error] " ^ reason
                ^ (if
                     Knowledge_state.String_set.mem name
                       k.keeper_memory_journal_auth_denied
                   then " (requires CanAdmin — press [r] to retry)"
                   else ""))
          | Observed.Loading _ | Observed.Unreported | Observed.Absent
          | Observed.Value _ ->
              push "  (loading /api/v1/keepers/:name/memory-journal...)")
      | Some j ->
          if Observed.is_stale k.keeper_memory_journal then
            push ~tone:Detail_text.Line_warn "  Last known journal (stale)";
          let activity_count, activity =
            match j.activity with
            | Wire_keeper_memory_journal.Activity_unreported -> "unreported", None
            | Activity_read a -> string_of_int (List.length a.events), Some a
            | Activity_unreadable reason ->
                push ~tone:Detail_text.Line_warn
                  ("  Activity unavailable · " ^ Chat_secrets.scrub_secrets_in_text reason);
                "unavailable", None
          in
          push
            (Printf.sprintf "  Entries: %d · Activity: %s · Undecodable: %d"
               j.returned activity_count j.undecodable_lines);
          List.iter
            (function
              | Wire_keeper_memory_journal.Undecodable { structural_id; error } ->
                  push ~tone:Detail_text.Line_error
                    (Printf.sprintf "  [ERR] %s %s" structural_id error)
              | Wire_keeper_memory_journal.Committed e ->
                  let retained = Option.fold ~none:"?" ~some:string_of_int e.retained in
                  push ~tone:Detail_text.Line_ok
                    (Printf.sprintf "  [OK] r%d committed (+%d/-%d ret=%s inv=%d) %s"
                       e.revision e.added e.removed retained e.invalidated e.structural_id))
            j.entries;
          Option.iter
            (fun (a : Wire_keeper_memory.keeper_memory_activity) ->
              if a.events <> [] then push ~tone:Detail_text.Line_section "Activity Stream";
              List.iter
                (fun (ev : Wire_keeper_memory.memory_activity_event) ->
                  push
                    (Printf.sprintf "  r%d [%s] %s (before=%d after=%d)"
                       ev.revision (Wire_keeper_memory.memory_activity_kind_to_string ev.kind)
                       ev.identity (List.length ev.before) (List.length ev.after));
                  Option.iter (fun r -> push ("    reason: " ^ r)) ev.reason)
                a.events;
              List.iter (fun note -> push ("  note: " ^ note)) a.notes)
            activity);
      List.rev !lines

let facts_category_lines ~width ~name (k : Knowledge_state.t) =
  match Knowledge_memory_store.memory_facts_for_keeper ~keeper:name k with
  | None -> []
  | Some facts -> (
      let is_selected (row : Detail_text.styled_line) =
        match row.tone with
        | Detail_text.Line_selected -> true
        | Detail_text.Line_plain | Detail_text.Line_section
        | Detail_text.Line_ok | Detail_text.Line_warn | Detail_text.Line_error
        | Detail_text.Line_accent ->
            false
      in
      let cats = Memory_diagram_open.keeper_facts_categories facts in
      let sel = Text_util.clamp_index (List.length cats) k.facts_selected_index in
      let from_first_category, _ =
        List.fold_left
          (fun (starts, next) (cat, items) ->
            let rows =
              facts_category_rows ~w:(detail_width width) ~selected:false
                ~collapsed:
                  (Knowledge_state.String_set.mem cat k.collapsed_fact_categories)
                (cat, items)
            in
            (next :: starts, next + List.length rows))
          ([], 0) cats
      in
      let from_first_category = List.rev from_first_category in
      match
        ( List.find_index is_selected (keeper_memory_subview_lines ~width ~name k)
        , List.nth_opt from_first_category sel )
      with
      | Some selected_line, Some selected_start ->
          List.map
            (fun start -> selected_line - selected_start + start)
            from_first_category
      | Some _, None | None, _ -> [])
