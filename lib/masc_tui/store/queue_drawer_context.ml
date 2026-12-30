open Masc_tui_core
open Masc_tui_protocol
module Chart = Masc_tui_ui.Chart
module Typography = Masc_tui_ui.Typography
module Page = Queue_drawer_page
module Cache = Keeper_cache_outcome_reading

let say (m : Model.t) ~ko ~en = Say.resolve m.lang (Say.make ~ko ~en)
let count n = Format_val.format_value Format_val.Count (float_of_int n)

(* ------------------------------------------------------------------ *)
(* The chosen turn *)

let turn_heading m (st : Keeper_context_store.keeper_state) =
  match Observed.to_option st.turn_records, Keeper_context_store.selected_turn_entry st with
  | Some page, Some { record; _ } ->
      [
        Page.Turn
          {
            title =
              Printf.sprintf "Turn #%d (%d/%d) · %s · %s" record.absolute_turn
                (st.selected_turn_idx + 1)
                (List.length page.entries)
                (Ids.Turn_ref.to_string record.turn_ref)
                record.runtime_profile;
            keys = say m ~ko:"< / > 턴 · [Enter] 상세" ~en:"< / > Turn · [Enter] Dive";
          };
      ]
  | (Some _ | None), (Some _ | None) -> []

(* What the roster last heard: a measured fill, the server's estimate, or no
   fill. The hint is then the measured tokens, or why there are none. *)
let roster_gauge (keeper : Wire_keepers_roster.keeper_summary) :
    Keeper_context_usage.gauge =
  let limit = Observed.known ~observed_at:Clock.Mono.zero 100.0 in
  match keeper.context with
  | Observed.Value { data; _ } ->
      let used, estimated =
        match Fleet_live_state.context_display data with
        | Fleet_live_state.Context_fill { ratio; estimated } ->
            (Observed.map (fun _ -> ratio *. 100.0) keeper.context, estimated)
        | Fleet_live_state.Context_tokens_only _
        | Fleet_live_state.Context_unavailable _ ->
            (Observed.absent, false)
      in
      let hint =
        match data with
        | Wire_keepers_roster.Context_not_measured { reason; _ } ->
            Fleet_live_state.context_unavailable_label reason
        | Wire_keepers_roster.Context_measured { tokens; window; absolute_turn; _ } -> (
            let turn =
              Option.fold ~none:"" ~some:(Printf.sprintf " · #%d") absolute_turn
            in
            match window with
            | Some window ->
                Say.literal
                  (Printf.sprintf "%s / %s tok%s" (count tokens) (count window) turn)
            | None ->
                Say.make
                  ~ko:(Printf.sprintf "%s tok · 컨텍스트 크기 미보고%s" (count tokens) turn)
                  ~en:
                    (Printf.sprintf "%s tok · context size unreported%s" (count tokens)
                       turn))
      in
      { used; limit; hint = Some hint; estimated }
  | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
      (* No answer yet: the gauge shows the state of the roster's slot. *)
      let used = Observed.bind keeper.context (fun _ -> Observed.absent) in
      { used; limit; hint = None; estimated = false }

let fill_gauge (gauge : Keeper_context_usage.gauge) unit =
  let title =
    if gauge.estimated then
      Say.make ~ko:"컨텍스트 윈도우 점유율 (추정)" ~en:"Context Window Fill (estimate)"
    else Say.make ~ko:"컨텍스트 윈도우 점유율" ~en:"Context Window Fill"
  in
  let kind =
    Chart.Spec.Ratio_gauge
      {
        used = gauge.used;
        limit = gauge.limit;
        unit;
        gradient = Chart.Gradient.Thermal;
        reset_hint = gauge.hint;
      }
  in
  Page.Chart { rows = 2; spec = { title; kind; hotkey_hint = None } }

let fill turn summary =
  match turn, summary with
  | Some (turn : Wire_turn_records.turn_record_entry), _ ->
      fill_gauge (Keeper_context_usage.gauge turn.record) Format_val.Tokens
  | None, Some keeper -> fill_gauge (roster_gauge keeper) Format_val.Percent
  | None, None ->
      let limit = Observed.known ~observed_at:Clock.Mono.zero 100.0 in
      fill_gauge
        { used = Observed.unreported; limit; hint = None; estimated = false }
        Format_val.Percent

let stacked_bar ~title ~total_label ~unit segments =
  let kind = Chart.Spec.Stacked_bar { segments; total_label; unit } in
  Page.Chart { rows = 3; spec = { title; kind; hotkey_hint = None } }

let composition (turn : Wire_turn_records.turn_record_entry) =
  let input = Keeper_context_usage.input_bytes turn.record in
  match Keeper_context_usage.input_bytes_total input with
  | 0 -> []
  | total ->
      let total_label =
        Say.literal (Format_val.format_value Format_val.Bytes (float_of_int total))
      in
      [
        stacked_bar
          ~title:(Say.make ~ko:"턴 입력 구성 (바이트)" ~en:"Turn Input Composition")
          ~total_label ~unit:Format_val.Bytes
          (Keeper_context_usage.input_bytes_segments input);
      ]

(* ------------------------------------------------------------------ *)
(* The Keeper's month *)

type month = { name : string; usage : Wire_keeper_efficiency.keeper_efficiency_row }

let month (m : Model.t) ~keeper =
  Option.bind (Observed.to_option m.runtime.efficiency)
    (fun (all : Wire_keeper_efficiency.efficiency_month) ->
      List.find_opt
        (fun (row : Wire_keeper_efficiency.keeper_efficiency_row) ->
          String.equal row.keeper keeper)
        all.keepers
      |> Option.map (fun usage -> { name = all.month; usage }))

(* Some requests of the month did not report their cache. Only the input of
   those that did can be split into what was read from it and the rest. *)
let input_by_cache (usage : Wire_keeper_efficiency.keeper_efficiency_row) =
  let part words n status = (words, float_of_int n, status) in
  let unknown n =
    part (Say.make ~ko:"읽기 미상" ~en:"Read unknown") n Theme.Status_attention
  in
  match
    Keeper_context_usage.coverage ~total:usage.input_tokens
      ~paired_input:usage.cache_paired_input_tokens
      ~paired_read:usage.cache_paired_read_tokens
  with
  | None -> ([ unknown usage.input_tokens ], Observed.unreported)
  | Some { reads; other; unknown = rest } ->
      ( [
          part (Say.make ~ko:"캐시 읽기" ~en:"Cache read") reads Theme.Status_ok;
          part (Say.make ~ko:"그 외 입력" ~en:"Other input") other Theme.Status_active;
        ]
        @ (if rest = 0 then [] else [ unknown rest ]),
        usage.cache_hit_pct )

let month_bar (m : Model.t) { name; usage } =
  let inputs, hit = input_by_cache usage in
  let output =
    ( Say.make ~ko:"출력" ~en:"Output",
      float_of_int usage.output_tokens,
      Theme.Status_historical )
  in
  let hit = Format_val.format_observed Format_val.Share_percent hit ~lang:m.lang in
  let writes =
    Format_val.format_observed Format_val.Tokens
      (Observed.map float_of_int usage.cache_creation_tokens)
      ~lang:m.lang
  in
  stacked_bar
    ~title:(Say.make ~ko:"Keeper 누적 사용량" ~en:"Keeper usage")
    ~total_label:
      (Say.make
         ~ko:(Printf.sprintf "%s 월간 집계 · 관측 적중률 %s · 쓰기 %s" name hit writes)
         ~en:(Printf.sprintf "%s monthly · reported hit %s · writes %s" name hit writes))
    ~unit:Format_val.Tokens (inputs @ [ output ])

(* ------------------------------------------------------------------ *)
(* One line each *)

let notes m (st : Keeper_context_store.keeper_state) =
  let checkpoint =
    match Observed.to_option st.checkpoints with
    | None -> None
    | Some { current_status; history; _ } ->
        let kept = List.length history in
        Some
          (say m
             ~ko:(Printf.sprintf "체크포인트 %s (%d)" current_status kept)
             ~en:(Printf.sprintf "Checkpoint %s (%d)" current_status kept))
  in
  let note =
    match Observed.to_option st.operator_note with
    | Some { delivery = Pending; _ } -> Some (say m ~ko:"운영 메모 대기" ~en:"Note pending")
    | Some { delivery = Consumed _; _ } | None -> None
  in
  let memory =
    match Observed.to_option st.turn_records with
    | Some { memory_os = Some { facts_current; _ }; _ } ->
        Some
          (say m
             ~ko:(Printf.sprintf "기억 %d건" facts_current)
             ~en:(Printf.sprintf "Memory %d facts" facts_current))
    | Some { memory_os = None; _ } | None -> None
  in
  match List.filter_map Fun.id [ checkpoint; note; memory ] with
  | [] -> []
  | parts -> [ Page.Text (Quiet, String.concat Typography.sep_dot parts) ]

let runtime (m : Model.t) (keeper : Wire_keepers_roster.keeper_summary) =
  let cost_name =
    match Runtime_spend_store.keeper_costs_window_label m.runtime with
    | Some window -> say m ~ko:("비용 " ^ window) ~en:("Cost " ^ window)
    | None -> say m ~ko:"비용" ~en:"Cost"
  in
  let cost =
    Format_val.format_observed Format_val.Usd
      (Runtime_spend_store.keeper_cost_usd ~keeper:keeper.name m.runtime)
      ~lang:m.lang
  in
  let turns =
    Format_val.format_observed Format_val.Count
      (Observed.map float_of_int keeper.total_turns)
      ~lang:m.lang
  in
  let runtime = Say.resolve m.lang (Fleet_roster.runtime_say keeper.runtime) in
  Page.Text
    ( Label,
      say m
        ~ko:(Printf.sprintf "런타임: %s · 턴: %s · %s: %s" runtime turns cost_name cost)
        ~en:(Printf.sprintf "Runtime: %s · Turns: %s · %s: %s" runtime turns cost_name cost)
    )

let cache_lifetime m = function
  | Cache.Idle { lifetime = Cache.Lifetime_declared { check; _ }; _ } -> (
      match check with
      | Cache.Within -> say m ~ko:"TTL 내" ~en:"TTL Within"
      | Cache.Outlived -> say m ~ko:"TTL 만료" ~en:"TTL Outlived"
      | Cache.Undecided -> say m ~ko:"TTL 미정" ~en:"TTL Undecided")
  | Cache.Idle
      { lifetime = Cache.Lifetime_unrecorded | Cache.Provider_default_unknown _; _ }
  | Cache.Start_unrecorded ->
      "TTL ?"

let cache_prefix m = function
  | Cache.Not_compared _ -> say m ~ko:"미비교" ~en:"uncompared"
  | Cache.Compared { system_changed; tools_changed; messages } ->
      let messages =
        match messages with
        | Message_list_change.Appended { kept; added } ->
            say m
              ~ko:(Printf.sprintf "유지 %d · +%d" kept added)
              ~en:(Printf.sprintf "kept %d · +%d" kept added)
        | Message_list_change.Tail_removed _ -> say m ~ko:"끝부분 제거" ~en:"tail trimmed"
        | Message_list_change.Block_dropped _ -> say m ~ko:"블록 제외" ~en:"block dropped"
        | Message_list_change.Rewritten_in_place _ ->
            say m ~ko:"내용 재작성" ~en:"rewritten"
        | Message_list_change.Diverged_at { index; _ } ->
            say m
              ~ko:(Printf.sprintf "분기 #%d" index)
              ~en:(Printf.sprintf "diverged #%d" index)
      in
      let when_changed changed ~ko ~en = if changed then [ say m ~ko ~en ] else [] in
      String.concat Typography.sep_dot
        (when_changed system_changed ~ko:"시스템 변경" ~en:"system changed"
         @ when_changed tools_changed ~ko:"도구 변경" ~en:"tools changed"
         @ [ messages ])

let cache m (reading : Cache.reading) =
  let words =
    match reading.outcome with
    | Cache.Turn_not_in_ledger ->
        say m ~ko:"캐시: 원장에 이 턴 기록 없음" ~en:"Cache: turn not in ledger"
    | Cache.Ledger_row_unreadable error ->
        say m ~ko:("캐시: 원장 오류 " ^ error) ~en:("Cache: ledger err " ^ error)
    | Cache.Not_per_request { scope; runtime_id; _ } ->
        let scope = Say.resolve m.lang (Keeper_context_usage.scope_label scope) in
        say m
          ~ko:(Printf.sprintf "캐시: %s (%s)" scope runtime_id)
          ~en:(Printf.sprintf "Cache: %s (%s)" scope runtime_id)
    | Cache.First_request { request; earlier = Cache.No_earlier_request { horizon_s }; _ }
      ->
        (* What wrote the cache can be older than the seconds looked back. *)
        let read =
          match request.cache_read_tokens with
          | Some n -> Format_val.format_value Format_val.Tokens (float_of_int n)
          | None -> say m ~ko:"미보고" ~en:"unreported"
        in
        say m
          ~ko:(Printf.sprintf "캐시 읽기 %s · %.0f초 내 이전 요청 없음" read horizon_s)
          ~en:(Printf.sprintf "Cache read %s · no prior request in %.0fs" read horizon_s)
    | Cache.First_request { earlier = Cache.Earlier { idle; prefix; _ }; _ } ->
        let lifetime = cache_lifetime m idle and prefix = cache_prefix m prefix in
        say m
          ~ko:(Printf.sprintf "캐시: %s · %s" lifetime prefix)
          ~en:(Printf.sprintf "Cache: %s · %s" lifetime prefix)
  in
  Page.Text (Accent, words)

let next_request m (forecast : Wire_turn_forecast.next_request_forecast) =
  let words =
    match forecast.walk, forecast.candidates with
    | Wire_turn_forecast.Walk_order _, { runtime_id; _ } :: _ ->
        say m
          ~ko:(Printf.sprintf "다음 요청: %s" runtime_id)
          ~en:(Printf.sprintf "Next: %s" runtime_id)
    | Wire_turn_forecast.Walk_order { lane_id; _ }, [] ->
        say m
          ~ko:(Printf.sprintf "다음 요청: %s (후보 없음)" lane_id)
          ~en:(Printf.sprintf "Next: %s (no candidates)" lane_id)
    | Wire_turn_forecast.Walk_refused reason, (_ :: _ | []) ->
        say m ~ko:("다음 요청 거절: " ^ reason) ~en:("Next refused: " ^ reason)
  in
  Page.Text (Label, words)

(* ------------------------------------------------------------------ *)
(* The last turns *)

(* A turn the server did not measure stays blank. *)
let fill_sample = function
  | Some ratio when ratio > 0.0 -> Chart.Series.Value (ratio *. 100.0)
  | Some _ -> Chart.Series.Zero
  | None -> Chart.Series.Absent

let fill_range m first rest =
  let percent ratio = Printf.sprintf "%.0f%%" (ratio *. 100.0) in
  let latest = percent (List.fold_left (fun _ ratio -> ratio) first rest) in
  let low = percent (List.fold_left Float.min first rest) in
  let high = percent (List.fold_left Float.max first rest) in
  say m
    ~ko:(Printf.sprintf "최근 %s · 최저 %s · 최고 %s" latest low high)
    ~en:(Printf.sprintf "Latest %s · Low %s · High %s" latest low high)

let measured_turns m (records : Wire_turn_context_fill.keeper_turn_records) =
  let fills = List.map Wire_turn_context_fill.turn_record_context_fill records.rows in
  let measured = List.filter_map Fun.id fills in
  let all = List.length fills and known = List.length measured in
  let heading =
    say m
      ~ko:(Printf.sprintf "턴별 컨텍스트 · 최근 %d턴 중 측정 %d턴" all known)
      ~en:(Printf.sprintf "Context per turn · %d of the last %d turns measured" known all)
  in
  let drawn =
    match measured with
    | [] ->
        let none = say m ~ko:"측정된 턴이 없습니다" ~en:"No measured turn in this window" in
        [ Page.Text (Quiet, none) ]
    | first :: rest ->
        [
          Page.Fills (Array.of_list (List.map fill_sample fills));
          Page.Text (Label, fill_range m first rest);
        ]
  in
  let unreadable =
    match records.skipped_rows with
    | n when n > 0 ->
        let words =
          say m
            ~ko:(Printf.sprintf "읽지 못한 턴 기록 %d행" n)
            ~en:(Printf.sprintf "%d unreadable turn record rows" n)
        in
        [ Page.Text (Status Theme.Status_attention, words) ]
    | _ -> []
  in
  (Page.Text (Body, heading) :: drawn) @ unreadable

let last_turns (m : Model.t) ~keeper =
  match Fleet_transcript_view.turn_records_for ~keeper m.fleet with
  | Observed.Value { data; _ } -> measured_turns m data
  | Observed.Loading _ ->
      [ Page.Text (Quiet, say m ~ko:"턴 기록 불러오는 중…" ~en:"Loading turn records…") ]
  | Observed.Failed { reason; _ } ->
      let words =
        say m ~ko:("턴 기록 조회 실패: " ^ reason)
          ~en:("Turn records fetch failed: " ^ reason)
      in
      [ Page.Text (Status Theme.Status_critical, words) ]
  | Observed.Absent | Observed.Unreported ->
      [ Page.Text (Quiet, say m ~ko:"턴 기록 대기 중" ~en:"Awaiting turn records") ]

(* ------------------------------------------------------------------ *)
(* What was stored *)

(* A client that compacts its own conversation leaves no record here, so an
   empty store does not say that nothing was ever compacted. *)
let compactions m (stored : Wire_keeper_memory_journal.compaction_internals) =
  match stored.read_error with
  | Some (_ : string) -> say m ~ko:"압축 기록 미확인" ~en:"Compaction records unread"
  | None when stored.present ->
      let through =
        Option.fold ~none:"" ~some:(fun turn -> " → " ^ turn) stored.covers_through_turn
      in
      say m
        ~ko:(Printf.sprintf "저장된 압축 기록 %d건%s" stored.epoch_count through)
        ~en:(Printf.sprintf "Stored compaction records: %d%s" stored.epoch_count through)
  | None -> say m ~ko:"저장된 압축 기록 없음" ~en:"No stored compaction record"

let resets (m : Model.t) (stored : Wire_keeper_memory_journal.canonical_turns_internals) =
  match stored.read_error with
  | Some (_ : string) -> say m ~ko:"이력 초기화 미확인" ~en:"History resets unread"
  | None ->
      let age =
        Option.bind stored.latest_reset_at_unix (fun at_unix ->
            Format_val.format_relative_age ~now_unix:m.freshness.last_wall_unix ~at_unix)
        |> Option.fold ~none:"" ~some:(fun age ->
               say m ~ko:(" · 최근 " ^ age ^ " 전") ~en:(" · last " ^ age ^ " ago"))
      in
      say m
        ~ko:(Printf.sprintf "이력 초기화 %d회%s" stored.history_resets_count age)
        ~en:(Printf.sprintf "History resets %d%s" stored.history_resets_count age)

let stored (m : Model.t) ~keeper =
  match Knowledge_memory_store.memory_os_internals_for ~keeper m.knowledge with
  | Observed.Value { data; _ } ->
      let compactions = compactions m data.compaction in
      Page.Text (Label, compactions ^ Typography.sep_dot ^ resets m data.canonical_turns)
  | Observed.Failed { reason; _ } ->
      Page.Text
        ( Status Theme.Status_critical,
          say m ~ko:("압축 기록 조회 실패: " ^ reason)
            ~en:("Compaction facts fetch failed: " ^ reason) )
  | Observed.Loading _ ->
      Page.Text (Quiet, say m ~ko:"압축 기록 불러오는 중…" ~en:"Loading compaction facts…")
  | Observed.Absent | Observed.Unreported ->
      Page.Text (Quiet, say m ~ko:"압축 기록 미보고" ~en:"Compaction facts unreported")

(* ------------------------------------------------------------------ *)

let rows (m : Model.t) ~keeper =
  let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
  let turn = Keeper_context_store.selected_turn_entry st in
  let summary = Fleet_state.find_keeper ~name:keeper m.fleet in
  let month = month m ~keeper in
  let made_of = Option.fold ~none:[] ~some:composition turn in
  let line show value = Option.to_list (Option.map show value) in
  List.concat
    [
      turn_heading m st;
      [ fill turn summary; Page.Blank ];
      (match month, turn with
       | Some month, (Some _ | None) -> [ month_bar m month; Page.Blank ]
       | None, Some _ -> made_of
       | None, None ->
           let words =
             say m ~ko:"토큰·캐시 효율 스냅샷 대기 중"
               ~en:"Awaiting token & cache breakdown snapshot"
           in
           [ Page.Text (Quiet, words) ]);
      notes m st;
      line (runtime m) summary;
      (if Option.is_some month then made_of else []);
      line (cache m) (Keeper_context_store.cache_outcome_for_selected_turn st);
      line (next_request m) (Observed.to_option st.next_request);
      [ Page.Blank ];
      last_turns m ~keeper;
      [ Page.Blank; stored m ~keeper ];
    ]
