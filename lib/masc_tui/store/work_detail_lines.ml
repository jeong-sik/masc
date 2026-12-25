open Masc_tui_core
open Masc_tui_protocol

let harness_verdict_detail_lines ~width (m : Model.t) : Detail_text.styled_line list =
  let w = max 20 width in
  let lines = ref [] in
  let push ?(tone = Detail_text.Line_plain) s = lines := Detail_text.styled_line ~tone s :: !lines in
  let push_all ?(tone = Detail_text.Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let say ~ko ~en = Say.resolve m.lang (Say.make ~ko ~en) in
  (match m.work.harness_read with
  | Observed.Failed { reason; _ } ->
      let reason = Chat_secrets.scrub_secrets_in_text reason in
      push_all
        (Detail_text.wrap_lines ~width:w
           (say ~ko:("조회 실패 · [r] 다시 불러오기 · " ^ reason)
              ~en:("Read failed · [r] retry · " ^ reason)))
  | Observed.Loading _ | Observed.Value _ | Observed.Absent
  | Observed.Unreported -> ());
  let sample = Observed.to_option m.work.harness_health in
  Option.iter
    (fun (hh : Wire_verification.harness_health) ->
      let old = Observed.is_stale m.work.harness_health in
      let label =
        if old then say ~ko:"이전 표본" ~en:"Last sample"
        else say ~ko:"최근 표본" ~en:"Recent sample"
      in
      let age =
        if hh.generated_at <= 0. || m.freshness.last_wall_unix <= 0. then
          say ~ko:"수집 시각 미보고" ~en:"sample time unavailable"
        else
          let elapsed =
            Float.max 0. (m.freshness.last_wall_unix -. hh.generated_at)
            |> Format_val.format_duration_s
          in
          say ~ko:(elapsed ^ " 전 수집") ~en:("collected " ^ elapsed ^ " ago")
      in
      let n = List.length hh.recent_verdicts in
      let unreadable = hh.unreadable_verdicts_count in
      let counts =
        say
          ~ko:(Printf.sprintf "%d건 수신 · %d건 읽기 실패" n unreadable)
          ~en:(Printf.sprintf "%d received · %d unreadable" n unreadable)
      in
      push_all (Detail_text.wrap_lines ~width:w (label ^ " · " ^ age ^ " · " ^ counts)))
    sample;
  (match Work_store.selected_harness_verdict m.work with
  | None -> push "No harness verdict selected."
  | Some v ->
      push (Printf.sprintf "Task: %s (%s)" v.task_title v.task_id);
      push (Printf.sprintf "Keeper: %s · Gate: %s" v.agent_name v.gate);
      push
        (Printf.sprintf "Verdict: %s · Evaluator: %s"
           (Wire_verification.harness_verdict_label v)
           v.evaluator_runtime);
      (match v.fallback_reason with
      | Some r ->
          push_all
            (Detail_text.wrap_lines ~width:w
               ("Fallback reason: " ^ Chat_secrets.scrub_secrets_in_text r))
      | None -> push "Fallback reason: none");
      let hash_valid = Wire_verification.is_valid_notes_hash v.notes_hash in
      push ~tone:(if hash_valid then Detail_text.Line_ok else Detail_text.Line_warn)
        (Printf.sprintf "notes_hash (%s): %s"
           (if hash_valid then "valid 64-hex" else "invalid/missing")
           (if String.equal v.notes_hash "" then "-" else v.notes_hash)));
  (match sample with
  | Some hh ->
      let c = hh.calibration in
      push ~tone:Detail_text.Line_section "Evaluator Calibration";
      let fallback_text =
        match hh.fallback_ratio with
        | Some ratio -> Printf.sprintf "%.1f%%" (ratio *. 100.0)
        | None -> "n/a"
      in
      let agreement_text =
        match c.agreement_rate with
        | Some rate -> Printf.sprintf "%.1f%%" (rate *. 100.0)
        | None -> "n/a"
      in
      push
        (Printf.sprintf "Evaluator at sample: %s · Fallback ratio: %s"
           hh.evaluator_status fallback_text);
      push
        (Printf.sprintf
           "Verdicts: %d (approve=%d reject=%d labeled=%d) · Agreement: %s"
           c.total_verdicts c.approve_count c.reject_count c.labeled_count
           agreement_text);
      push
        (Printf.sprintf "FP=%d · FN=%d · Fallbacks=%d · Calibration unreadable=%d"
           c.false_positive_count c.false_negative_count c.fallback_count
           c.unreadable_record_count);
      (match c.distinct_runtime_rate with
      | Some rate ->
          push
            (Printf.sprintf "Distinct runtime rate: %.1f%% (%d/%d)"
               (rate *. 100.0) c.distinct_runtime_count
               c.verdicts_with_generator_runtime)
      | None -> ());
      if c.recent_fallback_reasons <> [] then (
        push "Recent fallback reasons:";
        List.iter
          (fun r -> push ("  · " ^ Chat_secrets.scrub_secrets_in_text r))
          c.recent_fallback_reasons);
      if not (String.equal (String.trim hh.scope_note) "") then
        push_all
          (Detail_text.wrap_lines ~width:w
             ("Scope: " ^ Chat_secrets.scrub_secrets_in_text hh.scope_note))
  | None -> ());
  List.rev !lines

let verification_dive_tab_lines ~width (m : Model.t)
    (v : Wire_verification.verification_request) : Detail_text.styled_line list =
  let w = max 1 width in
  let lines = ref [] in
  let push ?(tone = Detail_text.Line_plain) s = lines := Detail_text.styled_line ~tone s :: !lines in
  let push_all ?(tone = Detail_text.Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let push_wrap ?(tone = Detail_text.Line_plain) s =
    push_all ~tone (Detail_text.wrap_lines ~width:w s)
  in
  let push_kv ?(tone = Detail_text.Line_plain) ~prefix s =
    push_all ~tone (Detail_text.wrap_prefixed_lines ~width:w ~prefix s)
  in
  match m.work.verification_dive_tab with
  | Work_store.Verif_tab_evidence -> (
      match
        Rbac_policy.decide_get m.auth_session
          (Cmd.Get_verification_evidence
             { task_id = v.task_id; verification_id = v.request_id })
      with
      | Rbac.Denied reason ->
          push_kv ~tone:Detail_text.Line_warn ~prefix:"[Access denied] "
            (Say.resolve m.lang (Rbac.deny_reason_say reason));
          push_wrap "Switch tabs with [v] for Summary / Rocq.";
          List.rev !lines
      | Rbac.Allowed ->
          if m.work.verification_evidence_auth_denied then (
            push_wrap ~tone:Detail_text.Line_warn
              "[CanAdmin required] verification evidence read returned 401/403";
            push_wrap
              "Configure an admin token or switch tabs with [v] for Summary / Rocq.")
          else (
            match m.work.verification_evidence with
            | Observed.Failed { reason; _ } ->
                push_kv ~tone:Detail_text.Line_error
                  ~prefix:"Error loading verification evidence: " reason
            | Observed.Absent ->
                push_wrap ~tone:Detail_text.Line_warn
                  "(verification evidence endpoint absent / 404)"
            | Observed.Unreported ->
                push_wrap
                  "(verification evidence not yet loaded — press [r] to refresh)"
            | Observed.Loading _ ->
                push_wrap "(loading verification evidence...)"
            | Observed.Value { data = vid, _; _ }
              when not (String.equal vid v.request_id) ->
                push_wrap "(loading verification evidence...)"
            | Observed.Value { data = _, bundle; _ } ->
                push_wrap
                  (Printf.sprintf
                     "Authority: %s (%s) · Producer: %s · Available: %s"
                     bundle.authority_kind bundle.authority_actor
                     (Option.value ~default:"-" bundle.producer)
                     (if bundle.available then "yes" else "no"));
                Option.iter
                  (fun r -> push_kv ~prefix:"Unavailable reason: " r)
                  bundle.unavailable_reason;
                if bundle.items = [] then push "(no evidence items recorded)"
                else
                  List.iter
                    (function
                      | Wire_verification.Verif_ev_note txt -> (
                          match
                            Detail_text.wrap_prefixed_lines ~width:w ~prefix:"[note] " txt
                          with
                          | [] -> ()
                          | first :: rest ->
                              push ~tone:Detail_text.Line_accent first;
                              push_all rest)
                      | Wire_verification.Verif_ev_artifact { reference; content; bytes } ->
                          push_kv ~tone:Detail_text.Line_accent ~prefix:"[artifact] "
                            (Printf.sprintf "%s (%dB)" reference bytes);
                          push_all (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"  " content)
                      | Wire_verification.Verif_ev_stored_body { reference; bytes; sha256 } ->
                          push_kv ~tone:Detail_text.Line_accent ~prefix:"[stored whole] "
                            (Printf.sprintf "%s (%dB sha=%s)" reference bytes
                               sha256)
                      | Wire_verification.Verif_ev_binary
                          { reference; bytes; sha256; format; body } ->
                          push_kv ~tone:Detail_text.Line_accent
                            ~prefix:(Printf.sprintf "[binary:%s] " format)
                            (Printf.sprintf "%s (%dB sha=%s)" reference bytes
                               sha256);
                          Option.iter
                            (fun b ->
                              push_all (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"  " b))
                            body
                      | Wire_verification.Verif_ev_check { reference; run; files } ->
                          push_kv ~tone:Detail_text.Line_accent ~prefix:"[check] "
                            (Printf.sprintf "%s · %s" reference files);
                          push_all (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"  " run)
                      | Wire_verification.Verif_ev_collab { reference; content; sha256 } ->
                          push_kv ~tone:Detail_text.Line_accent ~prefix:"[collab] "
                            (Printf.sprintf "%s (sha=%s)" reference sha256);
                          push_all (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"  " content)
                      | Wire_verification.Verif_ev_unreadable { reference; code; detail } ->
                          push_kv ~tone:Detail_text.Line_error
                            ~prefix:(Printf.sprintf "[unreadable:%s] " code)
                            (Printf.sprintf "%s%s"
                               (Option.value ~default:"-" reference)
                               (match detail with
                               | Some d -> " · " ^ d
                               | None -> "")))
                    bundle.items);
          List.rev !lines)
  | Work_store.Verif_tab_summary ->
      (match m.work.verification_summary with
      | Observed.Loading _ -> push_wrap "(loading verification summary...)"
      | Observed.Failed { reason; _ } ->
          push_kv ~tone:Detail_text.Line_error
            ~prefix:"Error loading verification summary: " reason
      | Observed.Absent ->
          push_wrap ~tone:Detail_text.Line_warn
            "(verification summary endpoint absent / 404)"
      | Observed.Unreported ->
          push_wrap
            "(verification summary not yet reported — press [r] to refresh)"
      | Observed.Value { data = s; _ } ->
          push_wrap
            (String.concat " · "
               [ "Updated: " ^ s.updated_at; Printf.sprintf "Total=%d" s.total ]);
          push_kv ~prefix:"unreadable_total: "
            (Int.to_string (List.length s.unreadable));
          List.iter
            (fun (u : Wire_verification.verification_unreadable) ->
              push_kv ~tone:Detail_text.Line_warn ~prefix:"  unreadable: "
                (Printf.sprintf "%s · %s" u.unreadable_path u.unreadable_detail))
            s.unreadable;
          let fd = s.fd_observation in
          let seconds = function
            | Some t -> Printf.sprintf "%.3f" t
            | None -> "-"
          in
          push_wrap "fd_observation (observation only)";
          List.iter
            (fun (key, value) -> push_kv ~prefix:("  " ^ key ^ ": ") value)
            [ ( "process_exhaustion_total"
              , Int.to_string fd.process_exhaustion_total )
            ; ( "system_exhaustion_total"
              , Int.to_string fd.system_exhaustion_total )
            ; ("last_exhaustion_at", seconds fd.last_exhaustion_at)
            ; ("external_warn_total", Int.to_string fd.external_warn_total)
            ; ("external_crit_total", Int.to_string fd.external_crit_total)
            ; ("last_external_signal_at", seconds fd.last_external_signal_at)
            ; ( "last_external_signal_reason"
              , Option.value ~default:"-" fd.last_external_signal_reason )
            ]);
      List.rev !lines
  | Work_store.Verif_tab_rocq ->
      let say ~ko ~en = Say.resolve m.lang (Say.make ~ko ~en) in
      (match m.work.verification_rocq with
      | Observed.Loading _ ->
          push_wrap (say ~ko:"Rocq 결과를 확인하는 중입니다." ~en:"Checking Rocq evidence…")
      | Observed.Unreported ->
          push_wrap (say ~ko:"조회 결과가 없습니다. [r]로 다시 확인하세요."
                       ~en:"No observation yet. Press [r] to refresh.")
      | Observed.Failed { reason; _ } ->
          push_kv ~tone:Detail_text.Line_error ~prefix:"Rocq · " reason
      | Observed.Absent ->
          push_wrap ~tone:Detail_text.Line_warn
            (say ~ko:"서버에 검증 정보가 없습니다." ~en:"Verification data is unavailable.")
      | Observed.Value { data; freshness; _ } ->
          push_wrap (say ~ko:"조회 " ~en:"Observed " ^ data.updated_at);
          (match freshness with
           | Observed.Stale ->
             push_wrap ~tone:Detail_text.Line_warn
               (say ~ko:"이전 조회 결과입니다. [r]로 다시 확인하세요."
                  ~en:"Earlier observation. Press [r] to refresh.")
           | Fresh ->
             let line tone text =
               let tone = match tone with
                 | `Normal -> Detail_text.Line_plain | `Ok -> Detail_text.Line_ok
                 | `Title -> Detail_text.Line_section | `Warn -> Detail_text.Line_warn in
               push_wrap ~tone text
             in
             Rocq_inspector.show ~lang:m.lang ~line data.rocq));
      List.rev !lines
