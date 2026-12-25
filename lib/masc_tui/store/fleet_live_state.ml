open Masc_tui_core
open Masc_tui_protocol

(* RFC turn-activity-is-open-work D5. What the server saw start and did not
   see end names the turn. A server that does not report it leaves the field
   out, and the wording in use before stays. A failed attempt and a turn that
   is still preparing say so before any open work. *)
type open_work_kind =
  | Open_tool_running
  | Open_tool_called
  | Open_prefill
  | Open_reasoning
  | Open_answer
  | Open_nothing_yet
  | Open_nothing

type open_work = {
  kind : open_work_kind;
  phrase : Say.t;
  since_unix : float option;
    (** When the open state began. [None] when nothing is open. *)
}

let open_activity_kind = function
  | Wire_keeper_turns.Open_response { channel = Wire_keeper_turns.Channel_prefill _; _ } -> Open_prefill
  | Wire_keeper_turns.Open_tool { stage = Wire_keeper_turns.Tool_executing; _ } -> Open_tool_running
  | Wire_keeper_turns.Open_tool { stage = Wire_keeper_turns.Tool_requested; _ } -> Open_tool_called
  | Wire_keeper_turns.Open_response { channel = Wire_keeper_turns.Channel_thinking; _ } ->
      Open_reasoning
  | Wire_keeper_turns.Open_response { channel = Wire_keeper_turns.Channel_text; _ } -> Open_answer
  | Wire_keeper_turns.Open_response { channel = Wire_keeper_turns.Channel_none; _ } ->
      Open_nothing_yet

let open_activity_phrase = function
  | Wire_keeper_turns.Open_response
      { channel = Wire_keeper_turns.Channel_prefill { processed_tokens; total_tokens }; _ } ->
      if Int.equal processed_tokens total_tokens then
        Say.make ~ko:"프롬프트 처리 완료 · 첫 출력 대기" ~en:"Prefill complete · Waiting for output"
      else
        Say.make
          ~ko:(Printf.sprintf "프롬프트 처리 중 · %d/%d 토큰" processed_tokens total_tokens)
          ~en:(Printf.sprintf "Prompt prefill · %d/%d tokens" processed_tokens total_tokens)
  | Wire_keeper_turns.Open_tool { name; stage = Wire_keeper_turns.Tool_executing; _ } ->
      Say.make ~ko:("도구 실행 중 · " ^ name) ~en:("Running " ^ name)
  | Wire_keeper_turns.Open_tool { name; stage = Wire_keeper_turns.Tool_requested; _ } ->
      Say.make ~ko:("도구 호출 중 · " ^ name) ~en:("Calling " ^ name)
  | Wire_keeper_turns.Open_response { channel = Wire_keeper_turns.Channel_thinking; _ } ->
      Say.make ~ko:"추론 중" ~en:"Thinking"
  | Wire_keeper_turns.Open_response { channel = Wire_keeper_turns.Channel_text; _ } ->
      Say.make ~ko:"답변 중" ~en:"Answering"
  | Wire_keeper_turns.Open_response { channel = Wire_keeper_turns.Channel_none; _ } ->
      Say.make ~ko:"모델 응답 대기" ~en:"Waiting for model"

let open_activity_since = function
  | Wire_keeper_turns.Open_response { since_unix; _ }
  | Wire_keeper_turns.Open_tool { since_unix; _ } ->
      since_unix

let is_tool_call = function
  | Wire_keeper_turns.Open_tool _ -> true
  | Wire_keeper_turns.Open_response _ -> false

let is_running = function
  | Wire_keeper_turns.Open_tool { stage = Wire_keeper_turns.Tool_executing; _ } -> true
  | Wire_keeper_turns.Open_tool { stage = Wire_keeper_turns.Tool_requested; _ }
  | Wire_keeper_turns.Open_response _ ->
      false

(* The place of the first open call that runs, and 0 when none does. The
   named call is left out of the count by its place, never by its value: two
   open calls can look the same and are still two. *)
let running_index tools =
  let rec look index = function
    | [] -> 0
    | activity :: _ when is_running activity -> index
    | _ :: rest -> look (index + 1) rest
  in
  look 0 tools

let open_work_of_preview (p : Wire_keeper_turns.turn_preview) =
  let reported =
    match p.activity with
    | Wire_keeper_turns.Preview_failed | Wire_keeper_turns.Preview_preparing -> None
    | Wire_keeper_turns.Preview_waiting
    | Wire_keeper_turns.Preview_streaming
    | Wire_keeper_turns.Preview_tool_observed ->
        p.open_activities
  in
  match reported with
  | None -> None
  | Some [] ->
      Some
        { kind = Open_nothing
        ; phrase = Say.make ~ko:"진행 중인 작업 없음" ~en:"No active work"
        ; since_unix = None
        }
  | Some (first :: more) -> (
      (* A tool says more than the response that asked for it. Of the open
         calls the one that runs is named, and the others are counted behind
         it: a call that never ran, or a run whose end never came, sits first
         in the list and must not hide it. *)
      match List.filter is_tool_call (first :: more) with
      | [] ->
          (* The server keeps one response open at a time. *)
          Some
            { kind = open_activity_kind first
            ; phrase = open_activity_phrase first
            ; since_unix = Some (open_activity_since first)
            }
      | _ :: _ as tools ->
          let at = running_index tools in
          let named = List.nth tools at in
          let others = List.filteri (fun index _ -> index <> at) tools in
          let phrase =
            match others with
            | [] -> open_activity_phrase named
            | _ :: _ ->
                Say.concat ~sep:" "
                  [ open_activity_phrase named
                  ; Say.make
                      ~ko:(Printf.sprintf "외 %d건" (List.length others))
                      ~en:(Printf.sprintf "+%d more" (List.length others))
                  ]
          in
          Some
            { kind = open_activity_kind named
            ; phrase
            ; since_unix = Some (open_activity_since named)
            })

let working_detail_of_active_turn (turn_opt : Wire_keeper_turns.active_turn option) =
  match turn_opt with
  | None -> Say.make ~ko:"턴 실행 중" ~en:"In turn"
  | Some turn -> (
      match turn.preview with
      | Some p -> (
          match p.preparation with
          | Some { state = Wire_keeper_turns.Prep_active; _ } ->
              Say.make ~ko:"턴 준비 중" ~en:"Preparing turn"
          | Some { state = Wire_keeper_turns.Prep_prepared; _ } ->
              Say.make ~ko:"준비 완료" ~en:"Prepared"
          | Some
              {
                state =
                  ( Wire_keeper_turns.Prep_rejected
                  | Wire_keeper_turns.Prep_raised
                  | Wire_keeper_turns.Prep_cancelled );
                _;
              } ->
              Say.make ~ko:"준비 중단" ~en:"Preparation halted"
          | None -> (
              match open_work_of_preview p with
              | Some work -> work.phrase
              | None -> (
                  match p.activity with
                  | Wire_keeper_turns.Preview_tool_observed -> (
                      match p.last_tool with
                      | Some tool ->
                          Say.make
                            ~ko:("도구 실행 중 · " ^ tool)
                            ~en:("Running tool · " ^ tool)
                      | None ->
                          Say.make ~ko:"도구 실행 중" ~en:"Running tool")
                  | Wire_keeper_turns.Preview_streaming ->
                      Say.make ~ko:"응답 받는 중" ~en:"Receiving response"
                  | Wire_keeper_turns.Preview_waiting ->
                      Say.make ~ko:"응답 대기 중" ~en:"Awaiting response"
                  | Wire_keeper_turns.Preview_preparing ->
                      Say.make ~ko:"준비 중" ~en:"Preparing"
                  | Wire_keeper_turns.Preview_failed ->
                      Say.make ~ko:"시도 실패" ~en:"Attempt failed")))
      | None -> Say.make ~ko:"턴 실행 중" ~en:"In turn")

let keeper_live_state (k : Wire_keepers_roster.keeper_summary) =
  match k.health with
  | Wire_keepers_roster.Keeper_healthy -> (
      match k.active_turn with
      | Some _ -> Health.Working { detail = working_detail_of_active_turn k.active_turn }
      | None -> Health.Healthy)
  | Wire_keepers_roster.Keeper_working ->
      Health.Working { detail = working_detail_of_active_turn k.active_turn }
  | Wire_keepers_roster.Keeper_idle -> (
      match k.active_turn with
      | Some _ -> Health.Working { detail = working_detail_of_active_turn k.active_turn }
      | None -> Health.Idle)
  | Wire_keepers_roster.Keeper_paused -> Health.Idle
  | Wire_keepers_roster.Keeper_booting ->
      Health.Working { detail = Say.make ~ko:"시작 중" ~en:"Booting" }
  | Wire_keepers_roster.Keeper_recovering ->
      Health.Degraded { reason = Say.make ~ko:"복구 중" ~en:"Recovering" }
  | Wire_keepers_roster.Keeper_degraded ->
      Health.Degraded { reason = Say.make ~ko:"성능 저하" ~en:"Degraded" }
  | Wire_keepers_roster.Keeper_failing ->
      Health.Down { reason = Say.make ~ko:"실행 실패" ~en:"Failing" }
  | Wire_keepers_roster.Keeper_offline -> Health.Idle

type context_display =
  | Context_fill of { ratio : float; estimated : bool }
  | Context_tokens_only of int
  | Context_unavailable of Wire_keepers_roster.context_unavailable_reason

let clamp_unit_ratio r = Float.max 0.0 (Float.min 1.0 r)

let context_display = function
  | Wire_keepers_roster.Context_measured { ratio = Some r; _ } ->
      Context_fill { ratio = clamp_unit_ratio r; estimated = false }
  | Wire_keepers_roster.Context_measured { ratio = None; tokens; _ } ->
      Context_tokens_only tokens
  | Wire_keepers_roster.Context_not_measured { estimated_ratio = Some r; _ } ->
      Context_fill { ratio = clamp_unit_ratio r; estimated = true }
  | Wire_keepers_roster.Context_not_measured { reason; estimated_ratio = None } ->
      Context_unavailable reason

let context_pct_lut = Array.init 101 (fun i -> Int.to_string i ^ "%")
let context_est_pct_lut = Array.init 101 (fun i -> "~" ^ Int.to_string i ^ "%")

let context_fill_label ~estimated ratio =
  let pct = ratio *. 100.0 in
  if Float.is_finite pct && pct >= 0.0 && pct <= 100.0 then
    let fl = Float.floor pct in
    let frac = pct -. fl in
    let i = int_of_float fl in
    let rounded =
      if frac > 0.5 then i + 1
      else if frac < 0.5 then i
      else if i land 1 = 0 then i
      else i + 1
    in
    if rounded >= 0 && rounded <= 100 then
      if estimated then Array.unsafe_get context_est_pct_lut rounded
      else Array.unsafe_get context_pct_lut rounded
    else if estimated then Printf.sprintf "~%.0f%%" pct
    else Printf.sprintf "%.0f%%" pct
  else if estimated then Printf.sprintf "~%.0f%%" pct
  else Printf.sprintf "%.0f%%" pct

let context_unavailable_label = function
  | Wire_keepers_roster.Context_measurement_missing ->
      Say.make ~ko:"기록 없음" ~en:"no record"
  | Wire_keepers_roster.Context_record_undecodable ->
      Say.make ~ko:"기록 손상" ~en:"bad record"
  | Wire_keepers_roster.Context_record_read_failed ->
      Say.make ~ko:"읽기 실패" ~en:"read failed"
  | Wire_keepers_roster.Context_record_without_usage ->
      Say.make ~ko:"토큰 없음" ~en:"no usage"
  | Wire_keepers_roster.Context_trace_mismatch -> Say.make ~ko:"새로 시작" ~en:"restarted"
  | Wire_keepers_roster.Context_cumulative_usage ->
      Say.make ~ko:"대화 누적" ~en:"cumulative"
  | Wire_keepers_roster.Context_turn_total_usage ->
      Say.make ~ko:"턴 합계" ~en:"turn total"
  | Wire_keepers_roster.Context_usage_scope_unavailable ->
      Say.make ~ko:"범위 모름" ~en:"scope unknown"
  | Wire_keepers_roster.Context_tokens_exceed_window ->
      Say.make ~ko:"컨텍스트 초과" ~en:"over context"
  | Wire_keepers_roster.Context_input_estimate ->
      Say.make ~ko:"입력 추정" ~en:"input estimated"
  | Wire_keepers_roster.Context_input_provenance_unavailable ->
      Say.make ~ko:"출처 모름" ~en:"no provenance"

type fleet_health_counts = {
  total : int;
  active : int;
  working : int;
  healthy : int;
  degraded : int;
  failing : int;
  paused : int;
  offline : int;
}
