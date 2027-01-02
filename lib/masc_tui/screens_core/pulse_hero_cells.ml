open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

type word = {
  text : string;
  style : Style.t;
}

type row =
  | Ends of word * word
  | Alert of word * word
  | Bar of float option * word
  | Trend of word * Chart.Series.sample array

type t = {
  model : Model.t;
  theme : Theme.t;
  groups : Keeper_companies.company_group list;
  hero : Pulse_scorecard.pulse_hero_metrics;
}

let read ~model ~theme ~groups =
  { model; theme; groups; hero = Pulse_scorecard.pulse_hero_metrics model }

(* {1 Words} *)

let anchor t text = { text; style = Typography.anchor t.theme }
let primary t text = { text; style = Typography.primary t.theme }
let title t text = { text; style = Typography.structure t.theme }
let whisper t text = { text; style = Typography.whisper t.theme }

let status t token text =
  { text; style = Typography.status ~bold:true t.theme token }

let say t ~ko ~en = Say.resolve t.model.lang (Say.make ~ko ~en)
let counted t n ~ko ~en = Render_util.int_s n ^ say t ~ko ~en
let compact_count n = Format_val.format_value Format_val.Count (float_of_int n)
let marked glyph text = Glyph.to_utf8 glyph ^ " " ^ text

(* For a reading that has no value: that it is on its way, missing or failed. *)
let unread t reading =
  Format_val.format_observed Format_val.Count ~lang:t.model.lang
    (Observed.map (fun _ -> Float.nan) reading)

(* A reading in the words {!Format_val} has for it. *)
let measured t unit_kind reading ~value =
  let text = Format_val.format_observed unit_kind reading ~lang:t.model.lang in
  match reading with
  | Observed.Value { data; _ } -> value data text
  | Observed.Failed _ -> status t Theme.Status_critical text
  | Observed.Loading _ | Observed.Absent | Observed.Unreported -> whisper t text

(* {1 Fleet} *)

let companies t = List.length t.groups

let keepers t =
  let fleet = t.model.fleet in
  if Observed.is_value fleet.keepers || Observed.is_value fleet.fleet_reading
  then
    Render_util.int_s t.hero.running_keepers
    ^ "/"
    ^ Render_util.int_s t.hero.total_keepers
  else unread t fleet.keepers

(* Where the Keepers run, or how many companies they are when no sandbox is
   known. *)
let infra t =
  match (t.hero.microvm_count, t.hero.ssh_count, t.hero.docker_count) with
  | 0, 0, 0 ->
      if Observed.is_value t.model.fleet.keepers then
        Some (counted t (companies t) ~ko:" 조직" ~en:" cos")
      else None
  | vm, ssh, 0 -> Some (Printf.sprintf "%dvm · %dssh" vm ssh)
  | vm, ssh, docker -> Some (Printf.sprintf "%dvm · %dssh · %ddk" vm ssh docker)

let turns t =
  let value =
    Render_util.turn_count ~lang:t.model.lang ~total:t.hero.turns_24h
      ~coverage:t.hero.turns_coverage
  in
  let has_subtotal =
    match Observed.to_option t.hero.turns_coverage with
    | Some c -> Option.is_some c.observed_turns
    | None -> false
  in
  if Observed.is_value t.hero.turns_24h || has_subtotal
  then value ^ say t ~ko:" 턴" ~en:" turns"
  else value

let fleet_badge t =
  if t.hero.failing_keepers > 0 then
    status t Theme.Status_critical
      (marked Glyph.Live_failing (Render_util.int_s t.hero.failing_keepers))
  else
    let companies = counted t (companies t) ~ko:"조직" ~en:" cos" in
    match t.model.fleet.keepers with
    | Observed.Value _ as keepers ->
        if Observed.is_stale keepers then
          whisper t (marked Glyph.Transport_stale companies)
        else status t Theme.Status_ok (marked Glyph.Live_healthy companies)
    | Observed.Failed _ ->
        status t Theme.Status_critical
          (say t ~ko:"Keeper 조회 실패" ~en:"Keeper lookup failed")
    | (Observed.Loading _ | Observed.Absent | Observed.Unreported) as keepers ->
        whisper t (unread t keepers)

let disk_alert t =
  match
    Option.bind
      (Infra_store.sandbox_snapshot t.model.infra)
      Wire_infra.host_storage_of_snapshot
  with
  | Some disk when Wire_infra.host_storage_is_alert disk ->
      let name =
        match disk.capacity_percent with
        | _ when Wire_infra.host_storage_has_recent_enospc disk ->
            say t ~ko:"디스크 부족" ~en:"Disk full"
        | Some _ -> "Disk"
        | None -> say t ~ko:"디스크 주의" ~en:"Disk alert"
      in
      let used =
        match disk.capacity_percent with
        | Some percent -> Printf.sprintf " %.0f%%" percent
        | None -> ""
      in
      let token =
        if Wire_infra.host_storage_is_critical disk then Theme.Status_critical
        else Theme.Status_attention
      in
      Some (status t token (marked Glyph.Warning_triangle (name ^ used)))
  | Some _ | None -> None

(* The server derives the score and its 48 slots from one pulse map.
   A roster fetched later can already include another turn. *)
let fleet_trend t =
  match Observed.to_option t.hero.turns_coverage with
  | Some { slot_turns = Some slots; _ }
    when not (Observed.is_stale t.hero.turns_coverage) && Observed.is_value t.hero.turns_24h ->
      Array.of_list (List.map
        (fun n -> if n > 0 then Chart.Series.Value (Float.of_int n) else Chart.Series.Zero)
        slots)
  | Some _ | None -> [||]

let heap t =
  match t.model.server_identity.health with
  | Some { gc = Some { live_words = Some live; heap_words = Some heap; _ }; _ }
    when heap > 0 ->
      let bytes words =
        Format_val.format_value Format_val.Bytes (float_of_int words *. 8.0)
      in
      bytes live ^ "/" ^ bytes heap
  | Some _ | None -> ""

let fleet_activity t =
  let turns = whisper t (turns t) in
  match disk_alert t with
  | Some alert -> Ends (turns, alert)
  | None -> (
      match fleet_trend t with
      | [||] -> Ends (turns, whisper t (heap t))
      | trend -> Trend (turns, trend))

(* {1 Cache and cost} *)

let cache t =
  measured t Format_val.Share_percent t.hero.cache_hit_pct ~value:(fun percent text ->
      if percent >= 80.0 then status t Theme.Status_ok text else anchor t text)

let spend t =
  measured t Format_val.Usd t.hero.spend_24h_usd ~value:(fun _ text ->
      status t Theme.Status_active text)

let calls t =
  let p95 ms = "p95 " ^ Format_val.format_value Format_val.Milliseconds ms in
  match
    ( Observed.to_option t.hero.tool_calls_24h,
      Observed.to_option t.hero.p95_latency_ms )
  with
  | Some calls, Some ms -> title t (compact_count calls ^ " · " ^ p95 ms)
  | Some calls, None ->
      title t (compact_count calls ^ say t ~ko:" 호출" ~en:" calls")
  | None, Some ms -> title t (p95 ms)
  | None, None -> whisper t (unread t t.hero.tool_calls_24h)

(* Keeper measurements beside a model or runtime total cover their own turns. *)
let cost_note t =
  let cost = Runtime_spend_store.spend_24h_breakdown t.model.runtime in
  match cost.source, Observed.to_option cost.keeper_attributed_usd with
  | (Runtime_spend_store.Spend_models_24h | Runtime_spend_store.Spend_runtimes_24h), Some usd ->
      say t ~ko:"Keeper " ~en:"Kp " ^ Format_val.format_value Format_val.Usd usd
  | (Runtime_spend_store.Spend_keeper_turns_24h | Runtime_spend_store.Spend_unreported), _
  | (Runtime_spend_store.Spend_models_24h | Runtime_spend_store.Spend_runtimes_24h), None -> (
      match Observed.to_option t.hero.tool_error_rate_pct with
      | Some percent -> Printf.sprintf "%.1f%% err" percent
      | None -> "24h")

let cache_share t =
  Option.map
    (fun percent -> percent /. 100.0)
    (Observed.to_option t.hero.cache_hit_pct)

(* {1 Tasks and verdicts} *)

let done_tasks t =
  match
    ( Observed.to_option t.hero.tasks_done_24h,
      Observed.to_option t.hero.tasks_done_total )
  with
  | Some n, _ -> anchor t (counted t n ~ko:" 완료" ~en:" done")
  | None, Some n ->
      anchor t (say t ~ko:"누적 " ~en:"Total " ^ Render_util.int_s n)
  | None, None -> whisper t (unread t t.hero.tasks_done_24h)

let goals t ~ko ~en =
  let reading = t.hero.active_goals_count in
  let count = Format_val.format_observed Format_val.Count
      (Observed.map Float.of_int reading) ~lang:t.model.lang in
  let age =
    if Observed.is_stale reading then
      match Render_util.snapshot_age_str ~model:t.model (Observed.observed_at reading) with
      | Some text -> " " ^ text ^ say t ~ko:" 전" ~en:" ago"
      | None -> ""
    else ""
  in
  count ^ say t ~ko ~en ^ age

(* The same without the spaces that the half of a narrow row has no room for. *)
let tasks_in_short t =
  let finished =
    match
      ( Observed.to_option t.hero.tasks_done_24h,
        Observed.to_option t.hero.tasks_done_total )
    with
    | Some n, _ -> counted t n ~ko:"완료" ~en:" done"
    | None, Some n -> say t ~ko:"누적 " ~en:"Tot " ^ Render_util.int_s n
    | None, None -> unread t t.hero.tasks_done_24h
  in
  let going =
    Option.map
      (counted t ~ko:"진행" ~en:" wip")
      (Observed.to_option t.hero.tasks_in_progress)
  in
  let goals = goals t ~ko:"목표" ~en:"g" in
  say t ~ko:"작업 " ~en:"Tasks "
  ^ String.concat Typography.sep_dot
      ((finished :: Option.to_list going) @ [ goals ])

let passed_share t =
  match Observed.to_option t.hero.verdicts_24h with
  | None | Some (0, 0) -> None
  | Some (passed, rejected) ->
      Some (float_of_int passed /. float_of_int (passed + rejected))

let verdicts t =
  match passed_share t with
  | Some share ->
      status t
        (if share >= 0.8 then Theme.Status_ok else Theme.Status_attention)
        (Printf.sprintf "%s %.0f%%"
           (say t ~ko:"24h 검증" ~en:"24h verify")
           (Float.round (share *. 100.0)))
  | None ->
      whisper t
        (if Observed.is_value t.hero.verdicts_24h then
           say t ~ko:"24h 판정 0건" ~en:"0 verdicts in 24h"
         else unread t t.hero.verdicts_24h)

let task_note t =
  let going =
    Option.map
      (counted t ~ko:" 진행" ~en:" wip")
      (Observed.to_option t.hero.tasks_in_progress)
  in
  let checked =
    Option.map
      (fun (passed, rejected) ->
        counted t (passed + rejected) ~ko:" 검증" ~en:" chk")
      (Observed.to_option t.hero.verdicts_24h)
  in
  String.concat Typography.sep_dot
    (Option.to_list going @ Option.to_list checked)

(* {1 Memory and Candle} *)

let candle t =
  match t.hero.candle_circulating_milli with
  | Some milli ->
      {
        text = marked Glyph.Ai_spark (Render_util.format_milli_candles milli);
        style = Typography.ai ~bold:true t.theme;
      }
  | None ->
      let ledger = t.model.work.candle_ledger in
      let text = marked Glyph.Ai_spark (unread t ledger) in
      if Observed.is_failed ledger then status t Theme.Status_critical text
      else whisper t text

let unattributed_candles t =
  match Observed.to_option t.model.work.candle_ledger with
  | Some { diagnostics = { unattributed_count = n; _ }; _ } when n > 0 ->
      Some
        (Glyph.to_utf8 Glyph.Warning_triangle
        ^ counted t n ~ko:" 미귀속" ~en:" unattributed")
  | Some _ | None -> None

let conflicts t n =
  marked Glyph.Action_required (counted t n ~ko:" 충돌" ~en:" conflicts")

let wiki_pages t =
  Option.map
    (fun (wiki : Wire_wiki.wiki_index) ->
      Printf.sprintf "Wiki %dp" wiki.pages_total)
    (Observed.to_option t.model.knowledge.wiki_index)

let memory t =
  match t.model.knowledge.world_memory with
  | Observed.Value { data; _ } ->
      anchor t
        (counted t (List.length data.claims) ~ko:" 주장" ~en:" claims")
  | Observed.Failed _ ->
      status t Theme.Status_critical
        (marked Glyph.Live_failing
           (say t ~ko:"기억 조회 실패" ~en:"Memory failed"))
  | Observed.Loading _ ->
      anchor t
        (match wiki_pages t with
        | Some pages -> pages
        | None ->
            marked Glyph.Transport_reconnecting
              (say t ~ko:"기억 동기화" ~en:"Memory sync"))
  | Observed.Unreported | Observed.Absent ->
      whisper t
        (match wiki_pages t with
        | Some pages -> pages
        | None -> say t ~ko:"기억 미보고" ~en:"Memory unreported")

let memory_note t =
  match t.model.knowledge.world_memory with
  | Observed.Value { data = { conflicts = []; _ }; _ } ->
      status t Theme.Status_ok
        (marked Glyph.Live_healthy (counted t 0 ~ko:" 충돌" ~en:" conflicts"))
  | Observed.Value { data; _ } ->
      status t Theme.Status_attention (conflicts t (List.length data.conflicts))
  | Observed.Failed { reason; _ } -> status t Theme.Status_critical reason
  | Observed.Loading _ | Observed.Unreported | Observed.Absent -> whisper t ""

let memory_detail t =
  match unattributed_candles t with
  | Some alert ->
      Alert (memory_note t, status t Theme.Status_attention alert)
  | None ->
      Ends (memory_note t, whisper t (Option.value ~default:"" (wiki_pages t)))

let memory_in_short t =
  let memory = memory t in
  let memory, conflicting =
    match t.model.knowledge.world_memory with
    | Observed.Failed { reason; _ } -> (
        match String.trim (Text_util.sanitize_single_line reason) with
        | "" -> (memory, None)
        | reason -> ({ memory with text = memory.text ^ ": " ^ reason }, None))
    | Observed.Value { data = { conflicts = (_ :: _ as found); _ }; _ } ->
        (memory, Some (conflicts t (List.length found)))
    | Observed.Value { data = { conflicts = []; _ }; _ }
    | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
        (memory, None)
  in
  match Option.to_list conflicting @ Option.to_list (unattributed_candles t) with
  | [] -> Ends (memory, candle t)
  | alerts ->
      Alert
        ( memory,
          status t Theme.Status_attention
            (String.concat Typography.sep_dot alerts) )

(* {1 The band} *)

let four t =
  [
    [
      Ends
        (title t (say t ~ko:"플릿 · 인프라" ~en:"Fleet & Infra"), fleet_badge t);
      Ends
        ( anchor t (keepers t),
          status t Theme.Status_active (Option.value ~default:"" (infra t)) );
      fleet_activity t;
    ];
    [
      Ends
        (title t (say t ~ko:"24h 캐시 · 비용" ~en:"24h Cache & Cost"), spend t);
      Ends (cache t, calls t);
      Bar (cache_share t, whisper t (cost_note t));
    ];
    [
      Ends
        ( title t (say t ~ko:"작업 · 검증" ~en:"Tasks & Verify"),
          status t Theme.Status_active
            (goals t ~ko:" 목표" ~en:" goals") );
      Ends (done_tasks t, verdicts t);
      Bar (passed_share t, whisper t (task_note t));
    ];
    [
      Ends
        ( title t (say t ~ko:"공유 기억 · Candle" ~en:"Memory & Candle"),
          candle t );
      Ends (memory t, whisper t "");
      memory_detail t;
    ];
  ]

let tier_safety_violations = function
  | Pulse_scorecard.Tier_absent _ -> 0
  | Pulse_scorecard.Tier_present summary -> summary.safety_violations

(* Surface reliability safety violations in the compact/micro hero band so
   critical violations remain visible even at 40x12 where the full scorecard
   card cannot fit. Keeps official-external and internal-smoke counts strictly
   separate without ever summing across tiers. *)
let reliability_safety_alert t =
  match Pulse_scorecard.reliability_scorecard_view t.model with
  | Pulse_scorecard.Reliability_available { view; _ }
    when view.has_any_safety_violation ->
      let ext_v = tier_safety_violations view.official_external in
      let smk_v = tier_safety_violations view.internal_smoke in
      let label =
        if ext_v > 0 && smk_v > 0 then
          Printf.sprintf "%s ext:%d smk:%d"
            (Glyph.to_utf8 Glyph.Warning_triangle) ext_v smk_v
        else if ext_v > 0 then
          say t
            ~ko:
              (Printf.sprintf "%s 안전위반 %d"
                 (Glyph.to_utf8 Glyph.Warning_triangle) ext_v)
            ~en:
              (Printf.sprintf "%s safety %d"
                 (Glyph.to_utf8 Glyph.Warning_triangle) ext_v)
        else
          say t
            ~ko:
              (Printf.sprintf "%s 스모크위반 %d"
                 (Glyph.to_utf8 Glyph.Warning_triangle) smk_v)
            ~en:
              (Printf.sprintf "%s smoke-saf %d"
                 (Glyph.to_utf8 Glyph.Warning_triangle) smk_v)
      in
      Some (status t Theme.Status_critical label)
  | Pulse_scorecard.Reliability_available _
  | Pulse_scorecard.Reliability_loading
  | Pulse_scorecard.Reliability_unreported
  | Pulse_scorecard.Reliability_failed _
  | Pulse_scorecard.Reliability_unavailable ->
      None

let two t =
  let fleet =
    String.concat Typography.sep_dot (keepers t :: Option.to_list (infra t))
  in
  let cache = cache t in
  let tasks_row =
    match reliability_safety_alert t with
    | Some alert -> Alert (primary t (tasks_in_short t), alert)
    | None -> Ends (primary t (tasks_in_short t), verdicts t)
  in
  [
    [
      Ends
        (anchor t (say t ~ko:"플릿 " ~en:"Fleet " ^ fleet), title t (turns t));
      tasks_row;
    ];
    [
      Ends
        ( {
            cache with
            text =
              say t ~ko:"캐시 " ~en:"Cache "
              ^ cache.text ^ Typography.sep_dot ^ (spend t).text;
          },
          whisper t (calls t).text );
      memory_in_short t;
    ];
  ]
