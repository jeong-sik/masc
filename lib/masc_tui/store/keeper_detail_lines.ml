open Masc_tui_core
open Masc_tui_protocol

let keeper_logs_lines ~width ~name (ks : Keeper_context_store.keeper_state) :
    Detail_text.styled_line list =
  let w = max 20 width in
  let lines = ref [] in
  let push ?(tone = Detail_text.Line_plain) s = lines := Detail_text.styled_line ~tone s :: !lines in
  let push_all ?(tone = Detail_text.Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  match ks.logs_subview with
  | Keeper_context_store.Logs_metrics ->
      push ~tone:Detail_text.Line_section
        ("Keeper Metrics: " ^ name ^ " ([v] Sandbox Logs)");
      (match ks.metrics with
      | Observed.Failed { reason; _ } ->
          push ~tone:Detail_text.Line_error
            ("  [error] " ^ Chat_secrets.scrub_secrets_in_text reason)
      | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          push "  (loading Query.keeperMetrics...)"
      | Observed.Value { data = snap; _ } ->
          push
            (Printf.sprintf
               "  Samples: %d (turns=%d hb=%d proactive=%d) · Tool calls: %d"
               snap.sample_points snap.turn_points snap.heartbeat_points
               snap.proactive_points snap.tool_call_count);
          push
            (Printf.sprintf "  Scanned rows: %d · Skipped: %d" snap.scanned_rows
               snap.skipped_rows);
          if snap.top_tools <> [] then (
            push ~tone:Detail_text.Line_section "Top Tools";
            List.iter
              (fun (tool, cnt) ->
                push
                  (Printf.sprintf "  %s %d calls"
                     (Masc_tui_term.Grapheme.pad_right ~width:30 tool)
                     cnt))
              snap.top_tools);
          push ~tone:Detail_text.Line_section
            (Printf.sprintf "Recent Points (%d)" (List.length snap.series));
          List.iter
            (fun (pt : Wire_keeper_metrics.keeper_metrics_point) ->
              let cost_s =
                match pt.cost_usd with
                | Some c -> Printf.sprintf "$%.4f" c
                | None -> "-"
              in
              push
                (Printf.sprintf "  [%s/%s] %dms %s tools=%d trace=%s"
                   pt.work_kind pt.channel pt.latency_ms cost_s
                   pt.tool_call_count pt.trace_id))
            snap.series);
      List.rev !lines
  | Keeper_context_store.Logs_sandbox ->
      push ~tone:Detail_text.Line_section
        ("Remote Sandbox Logs: " ^ name ^ " ([v] Metrics)");
      (match ks.sandbox_logs with
      | Observed.Failed { reason; _ } ->
          push ~tone:Detail_text.Line_error
            ("  [error] " ^ Chat_secrets.scrub_secrets_in_text reason)
      | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          push "  (loading /api/v1/gate/keeper-sandbox-logs...)"
      | Observed.Value { data = sl; _ } ->
          push
            (Printf.sprintf "  State: %s · Backend: %s · Tail: %d" sl.state
               (Option.value ~default:"-" sl.backend)
               sl.tail);
          Option.iter
            (fun r ->
              push ("  Reason: " ^ Chat_secrets.scrub_secrets_in_text r))
            sl.reason;
          if sl.instances = [] then push "  (no sandbox instances reported)"
          else
            List.iter
              (fun (inst : Wire_keeper_metrics.sandbox_log_instance) ->
                let run_s =
                  match inst.running with
                  | Some true -> "running"
                  | Some false -> "stopped"
                  | None -> "unknown"
                in
                push ~tone:Detail_text.Line_section
                  (Printf.sprintf "Instance %s (%s · %s)"
                     inst.instance_name inst.instance_id run_s);
                Option.iter
                  (fun e ->
                    push ~tone:Detail_text.Line_error
                      ("  error: " ^ Chat_secrets.scrub_secrets_in_text e))
                  inst.error;
                let stdout_clean =
                  Chat_secrets.scrub_secrets_in_text inst.stdout
                in
                if not (String.equal (String.trim stdout_clean) "") then (
                  push ~tone:Detail_text.Line_ok "  [stdout]";
                  List.iter
                    (fun ln -> push_all (Detail_text.wrap_lines ~width:w ("  " ^ ln)))
                    (String.split_on_char '\n' stdout_clean));
                let stderr_clean =
                  Chat_secrets.scrub_secrets_in_text inst.stderr
                in
                if not (String.equal (String.trim stderr_clean) "") then (
                  push ~tone:Detail_text.Line_warn "  [stderr]";
                  List.iter
                    (fun ln -> push_all (Detail_text.wrap_lines ~width:w ("  " ^ ln)))
                    (String.split_on_char '\n' stderr_clean)))
              sl.instances);
      List.rev !lines
