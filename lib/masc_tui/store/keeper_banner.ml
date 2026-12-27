open Masc_tui_core
open Masc_tui_protocol

type keeper_banner_row = {
  tone : Theme.status_token;
  glyph : Glyph.t;
  text : string;
}

let format_signed_due ~lang ~now_unix ts =
  if (not (Float.is_finite ts)) || ts <= 0.0 then
    Glyph.to_utf8 Glyph.Missing_absent
  else
    let delta = ts -. now_unix in
    if delta >= 0.0 then
      let dur = Format_val.format_duration_s delta in
      Say.resolve lang (Say.make ~ko:(dur ^ " 뒤") ~en:("in " ^ dur))
    else
      let dur = Format_val.format_duration_s (-.delta) in
      Say.resolve lang (Say.make ~ko:(dur ^ " 늦음") ~en:(dur ^ " late"))

let format_elapsed_age ~lang ~now_unix ts =
  if (not (Float.is_finite ts)) || ts <= 0.0 then
    Glyph.to_utf8 Glyph.Missing_absent
  else
    let dur = Format_val.format_duration_s (Float.max 0.0 (now_unix -. ts)) in
    Say.resolve lang (Say.make ~ko:(dur ^ " 전") ~en:(dur ^ " ago"))

(* The diagnostics of a keeper the roster says is failing. The server sends
   [failing_since] and [turn_failure_streak] only while a Running keeper has
   a failure observation, which is when its health reads failing. The roster
   health decides as the banner's "최근 실패" does, so a reading left over
   from a keeper that is paused or healthy again names nothing. *)
let failing_keeper_diagnostics ~name (m : Model.t) =
  match Fleet_state.find_keeper ~name m.Model.fleet with
  | None -> None
  | Some k -> (
      match (k.paused, k.health) with
      | ( false,
          ( Wire_keepers_roster.Keeper_failing | Wire_keepers_roster.Keeper_degraded
          | Wire_keepers_roster.Keeper_recovering ) ) ->
          Fleet_roster.diagnostics_for ~keeper:name m.Model.fleet
      | ( true,
          ( Wire_keepers_roster.Keeper_failing | Wire_keepers_roster.Keeper_degraded
          | Wire_keepers_roster.Keeper_recovering ) )
      | ( (true | false),
          ( Wire_keepers_roster.Keeper_healthy | Wire_keepers_roster.Keeper_working
          | Wire_keepers_roster.Keeper_idle | Wire_keepers_roster.Keeper_paused
          | Wire_keepers_roster.Keeper_offline | Wire_keepers_roster.Keeper_booting ) ) ->
          None)

let keeper_failing_since ~name (m : Model.t) =
  Option.bind (failing_keeper_diagnostics ~name m)
    (fun (d : Wire_keeper_diagnostics.keeper_diagnostics) -> d.failing_since_unix)

(* The run of failed turns, read under the rule of [keeper_failing_since]. *)
let keeper_turn_failure_streak ~name (m : Model.t) =
  Option.bind (failing_keeper_diagnostics ~name m)
    (fun (d : Wire_keeper_diagnostics.keeper_diagnostics) -> d.turn_failure_streak)

let keeper_diagnostic_banner ~name (m : Model.t) : keeper_banner_row list =
  let lang = m.Model.lang in
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let now_unix = m.Model.freshness.Model.last_wall_unix in
  let keeper_opt = Fleet_state.find_keeper ~name m.Model.fleet in
  let is_runnable, is_unhealthy =
    match keeper_opt with
    | None -> (true, false)
    | Some k ->
        let runnable =
          (not k.paused)
          &&
          match k.health with
          | Wire_keepers_roster.Keeper_paused | Wire_keepers_roster.Keeper_offline -> false
          | Wire_keepers_roster.Keeper_healthy
          | Wire_keepers_roster.Keeper_working
          | Wire_keepers_roster.Keeper_idle
          | Wire_keepers_roster.Keeper_degraded
          | Wire_keepers_roster.Keeper_recovering
          | Wire_keepers_roster.Keeper_failing
          | Wire_keepers_roster.Keeper_booting ->
              true
        in
        let unhealthy =
          runnable
          &&
          match k.health with
          | Wire_keepers_roster.Keeper_failing
          | Wire_keepers_roster.Keeper_degraded
          | Wire_keepers_roster.Keeper_recovering ->
              true
          | Wire_keepers_roster.Keeper_healthy
          | Wire_keepers_roster.Keeper_working
          | Wire_keepers_roster.Keeper_idle
          | Wire_keepers_roster.Keeper_paused
          | Wire_keepers_roster.Keeper_offline
          | Wire_keepers_roster.Keeper_booting ->
              false
        in
        (runnable, unhealthy)
  in
  let diag = Fleet_roster.diagnostics_for ~keeper:name m.Model.fleet in
  let path_rest =
    Option.bind keeper_opt (fun k -> Fleet_roster.path_rest_for ~keeper:k m.Model.fleet)
  in
  let waiting_inv =
    Runtime_tools_store.keeper_waiting_inventory_for ~keeper:name m.Model.runtime
  in
  let line1_opt =
    match diag with
    | Some d when is_runnable -> (
        let blocker_parts =
          List.filter_map Fun.id
            [
              (* How long and how many times come first: the line is cut at
                 the pane's width, and the blocker summary after them can
                 carry a whole provider error message. *)
              Option.map
                (fun (streak : Wire_keeper_diagnostics.turn_failure_streak) ->
                  let turns =
                    say
                      ~ko:(Printf.sprintf "연속 실패 %d회" streak.count)
                      ~en:(Printf.sprintf "failed turns in a row: %d" streak.count)
                  in
                  match streak.since_unix with
                  | Some _ -> turns
                  (* A streak restored when the keeper was registered again:
                     the times beside it are not how long it has been
                     failing. *)
                  | None ->
                      turns ^ say ~ko:" (시작 시각 모름)" ~en:" (start not known)")
                (keeper_turn_failure_streak ~name m);
              Option.map
                (fun ts ->
                  say ~ko:"실패 시작 " ~en:"failing since "
                  ^ format_elapsed_age ~lang ~now_unix ts)
                (keeper_failing_since ~name m);
              Option.map
                (fun s ->
                  let sig_part =
                    match d.runtime_blocker_signature with
                    | Some sg -> " [" ^ sg ^ "]"
                    | None -> ""
                  in
                  say ~ko:"차단: " ~en:"Blocker: " ^ s ^ sig_part)
                d.runtime_blocker_summary;
              (if is_unhealthy then
                 Option.map
                   (fun c ->
                     let ago =
                       match d.last_failure_at_unix with
                       | Some ts ->
                           " (" ^ format_elapsed_age ~lang ~now_unix ts ^ ")"
                       | None -> ""
                     in
                     say ~ko:"최근 실패: " ~en:"Last fault: " ^ c ^ ago)
                   d.last_failure_cause
               else None);
              (if is_unhealthy then
                 match d.lane_failures with
                 | [] -> None
                 | first :: _ as xs ->
                     Some
                       (Printf.sprintf "%s %d (%s: %s)"
                          (say ~ko:"실행 실패" ~en:"Walk failures")
                          (List.length xs) first.runtime_id first.summary)
               else None);
            ]
        in
        match blocker_parts with
        | _ :: _ ->
            Some
              {
                tone = Theme.Status_critical;
                glyph = Glyph.Live_failing;
                text = String.concat " · " blocker_parts;
              }
        | [] -> None)
    (* The server names a refusal only for a keeper that is down. *)
    | Some d ->
        Option.map
          (fun reason ->
            {
              tone = Theme.Status_critical;
              glyph = Glyph.Live_failing;
              text = say ~ko:"시작 안 함: " ~en:"Not started: " ^ reason;
            })
          d.boot_refusal
    | None -> None
  in
  let line2_opt =
    let rest_part =
      match path_rest with
      | Some r ->
          let eta =
            match r.release_at_unix with
            | Some ts -> " (" ^ format_signed_due ~lang ~now_unix ts ^ ")"
            | None -> ""
          in
          Some
            (Printf.sprintf "%s %s%s"
               (say ~ko:"경로 휴식:" ~en:"Path rest:")
               r.runtime_id eta)
      | None -> None
    in
    let disp_part =
      match diag with
      | Some d when is_runnable -> (
          let actionable_disp =
            match d.operator_disposition with
            | Some (Wire_keeper_diagnostics.Disp_pass | Wire_keeper_diagnostics.Disp_skipped | Wire_keeper_diagnostics.Disp_user_cancelled)
            | None ->
                None
            | Some (Wire_keeper_diagnostics.Disp_actionable disp) ->
                let reason =
                  match d.operator_disposition_reason with
                  | Some r -> ": " ^ r
                  | None -> ""
                in
                Some (disp ^ reason)
          in
          match actionable_disp with
          | Some _ as a -> a
          | None -> (
              match d.next_action with
              | Some (Wire_keeper_diagnostics.Action_none | Wire_keeper_diagnostics.Action_direct_message)
              | None ->
                  None
              | Some (Wire_keeper_diagnostics.Action_other act) -> Some act))
      | Some _ | None -> None
    in
    let wait_part =
      match waiting_inv with
      | Some inv when inv.row_count > 0 ->
          let head =
            match inv.rows with
            | r :: _ ->
                let due =
                  match r.due_at with
                  | Some ts -> " " ^ format_signed_due ~lang ~now_unix ts
                  | None -> ""
                in
                Printf.sprintf " (%s: %s%s)" r.waiting_on r.what due
            | [] -> ""
          in
          Some
            (Printf.sprintf "%s %d%s" (say ~ko:"대기열" ~en:"Waiting")
               inv.row_count head)
      | Some _ | None -> None
    in
    let hitl_part =
      let keeper_attn =
        List.filter
          (fun (e : Attention.entry) ->
            Option.equal String.equal e.keeper (Some name))
          m.Model.attention.items
      in
      match keeper_attn with
      | [] -> None
      | first :: _ as xs ->
          let short_title =
            Masc_tui_term.Grapheme.truncate_to_width ~max_width:24 first.title
          in
          Some
            (Printf.sprintf "%s %d (%s)"
               (say ~ko:"운영자 승인 대기" ~en:"HITL pending")
               (List.length xs) short_title)
    in
    let verif_part =
      let active_tasks =
        List.filter
          (fun (tk : Wire_tasks.task) ->
            match tk.status with
            | Wire_tasks.Claimed { assignee; _ }
            | Wire_tasks.InProgress { assignee; _ }
            | Wire_tasks.AwaitingVerification { assignee; _ } ->
                String.equal assignee name
            | Wire_tasks.Todo | Wire_tasks.Done _ | Wire_tasks.Cancelled _ -> false)
          (Work_store.tasks m.Model.work)
      in
      let awaiting_n =
        List.fold_left
          (fun acc (tk : Wire_tasks.task) ->
            match tk.status with
            | Wire_tasks.AwaitingVerification _ -> acc + 1
            | Wire_tasks.Todo | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
            | Wire_tasks.Done _ | Wire_tasks.Cancelled _ ->
                acc)
          0 active_tasks
      in
      let closed_task_ids =
        List.filter_map
          (fun (tk : Wire_tasks.task) ->
            match tk.status with
            | Wire_tasks.Done _ | Wire_tasks.Cancelled _ -> Some tk.id
            | Wire_tasks.Todo | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
            | Wire_tasks.AwaitingVerification _ ->
                None)
          (Work_store.tasks m.Model.work)
      in
      let active_task_ids =
        List.map (fun (tk : Wire_tasks.task) -> tk.id) active_tasks
      in
      let rejected_n =
        List.fold_left
          (fun acc (v : Wire_verification.verification_request) ->
            let relevant =
              (not (List.exists (String.equal v.task_id) closed_task_ids))
              && (List.exists (String.equal v.task_id) active_task_ids
                  || String.equal v.submitted_by name)
            in
            if relevant && Wire_verification.verification_outcome v = Verification_rejected
            then acc + 1 else acc)
          0 (match m.Model.work.verifications with
             | Observed.Value { freshness = Observed.Fresh; data = { requests; coverage = { backlog_issue = None; _ } }; _ } ->
                 requests
             | Observed.Value { freshness = Observed.Fresh | Observed.Stale; _ } | Observed.Loading _ | Observed.Absent
             | Observed.Unreported | Observed.Failed _ -> [])
      in
      match (rejected_n, awaiting_n) with
      | r, a when r > 0 && a > 0 ->
          Some
            (say
               ~ko:(Printf.sprintf "검증 반려 %d · 대기 %d" r a)
               ~en:(Printf.sprintf "%d verify rejected · %d awaiting" r a))
      | r, _ when r > 0 ->
          Some
            (say ~ko:(Printf.sprintf "검증 반려 %d" r)
               ~en:(Printf.sprintf "%d verify rejected" r))
      | _, a when a > 0 ->
          Some
            (say ~ko:(Printf.sprintf "검증 대기 %d" a)
               ~en:(Printf.sprintf "%d awaiting verify" a))
      | _ -> None
    in
    let parts =
      List.filter_map Fun.id
        [ hitl_part; verif_part; rest_part; wait_part; disp_part ]
    in
    match parts with
    | [] -> None
    | _ :: _ ->
        Some
          {
            tone = Theme.Status_attention;
            glyph = Glyph.Live_paused;
            text = String.concat " · " parts;
          }
  in
  List.filter_map Fun.id [ line1_opt; line2_opt ]

type hero = No_hero | One_line | Full

let hero_of ~embedded ~tab ~has_keeper ~inner_h =
  if not has_keeper then No_hero
  else
    match tab with
    | Nav.Keeper_chat | Nav.Keeper_memory -> No_hero
    | Nav.Keeper_trace
    | Nav.Keeper_work_sandbox
    | Nav.Keeper_config
    | Nav.Keeper_identity ->
        if embedded && inner_h >= 10 then One_line
        else if (not embedded) && inner_h >= 22 then Full
        else No_hero

let hero_rows = function No_hero -> 0 | One_line -> 1 | Full -> 5

let keeper_diagnostic_banner_height ~name ~avail_h (m : Model.t) =
  if avail_h < 6 then 0
  else
    match keeper_diagnostic_banner ~name m with
    | [] -> 0
    | rows -> Int.min (List.length rows) (Int.max 1 (avail_h - 4))

type panes = {
  hero : hero;
  hero_rect : Rect.t;
  banner : Rect.t;
  content : Rect.t;
}

let panes ?name ~embedded ~tab ~has_keeper (m : Model.t) (inner : Rect.t) =
  let hero = hero_of ~embedded ~tab ~has_keeper ~inner_h:inner.h in
  let hero_rect, below = Rect.split_v inner ~top_h:(hero_rows hero) in
  let banner_rows =
    match name with
    | None -> 0
    | Some name -> keeper_diagnostic_banner_height ~name ~avail_h:below.h m
  in
  let banner, content = Rect.split_v below ~top_h:banner_rows in
  { hero; hero_rect; banner; content }
