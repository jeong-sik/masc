open Masc_tui_core
open Masc_tui_protocol
module S = Wire_runtime_standing

let say lang ~ko ~en = Say.resolve lang (Say.make ~ko ~en)

let state_label ~lang = function
  | S.Blocked_account -> say lang ~ko:"막힘 (계정)" ~en:"Blocked (account)"
  | S.Deferred -> say lang ~ko:"뒤로 밀림" ~en:"Deferred"
  | S.Blocked -> say lang ~ko:"막힘" ~en:"Blocked"
  | S.Verified -> say lang ~ko:"확인됨" ~en:"Verified"
  | S.Unverified -> say lang ~ko:"성공 기록 없음" ~en:"No success yet"

let cause_label ~lang state = function
  | S.Cause_rate -> say lang ~ko:"분당·동시성" ~en:"Rate/concurrency"
  | S.Cause_window -> say lang ~ko:"사용 창" ~en:"Usage window"
  | S.Cause_payment -> say lang ~ko:"결제" ~en:"Payment"
  | S.Cause_credential -> say lang ~ko:"인증" ~en:"Credential"
  | S.Cause_provider -> say lang ~ko:"제공사 오류" ~en:"Provider error"
  | S.Cause_connection -> say lang ~ko:"연결" ~en:"Connection"
  | S.Cause_request -> (
      match state with
      | S.Blocked_account ->
          say lang ~ko:"모든 요청 거절" ~en:"Every request refused"
      | S.Deferred | S.Blocked | S.Verified | S.Unverified ->
          say lang ~ko:"요청 거절" ~en:"Request refused")
  | S.Cause_key_missing -> say lang ~ko:"키 없음" ~en:"Key missing"

let reason_label ~lang ({ S.state; cause; until = _ } : S.t) =
  match cause with
  | None -> state_label ~lang state
  | Some c -> state_label ~lang state ^ " · " ^ cause_label ~lang state c

let with_deferral_countdown ~now_unix (st : S.t) label =
  match (st.S.state, st.S.until) with
  | S.Deferred, Some (at, _) ->
      label ^ " · " ^ Domain_helpers.format_countdown ~now_unix at
  | S.Deferred, None
  | (S.Blocked_account | S.Blocked | S.Verified | S.Unverified), _ ->
      label

let short_label ~lang ~now_unix (st : S.t) =
  match st.S.state with
  | S.Blocked_account -> (
      match st.S.cause with
      | Some c -> cause_label ~lang S.Blocked_account c
      | None -> state_label ~lang S.Blocked_account)
  | S.Deferred | S.Blocked ->
      with_deferral_countdown ~now_unix st (reason_label ~lang st)
  | (S.Verified | S.Unverified) as state -> state_label ~lang state

let runtime_label ~lang ~now_unix st =
  with_deferral_countdown ~now_unix st (reason_label ~lang st)

let until_by_label ~lang = function
  | S.Until_by_provider ->
      say lang ~ko:"제공사가 밝힌 시각" ~en:"time the provider stated"
  | S.Until_by_masc -> say lang ~ko:"MASC 가 정한 시각" ~en:"time MASC set"

let detail_label ~lang ~now_unix ~clock ~account_fact_noted_at
    ({ S.state; cause; until } : S.t) =
  let cause_or_unknown =
    match cause with
    | Some c -> cause_label ~lang state c
    | None -> say lang ~ko:"원인 모름" ~en:"Cause unknown"
  in
  let instant at =
    let countdown = Domain_helpers.format_countdown ~now_unix at in
    match clock at with
    | Some local -> Printf.sprintf "%s (%s)" local countdown
    | None -> countdown
  in
  let held parts = String.concat " · " (state_label ~lang state :: parts) in
  match state with
  | S.Blocked_account ->
      let again (at, _) =
        say lang
          ~ko:("다시 확인 " ^ instant at)
          ~en:("Checked again " ^ instant at)
      in
      held
        (cause_or_unknown
        :: List.filter_map Fun.id
             [
               Option.bind account_fact_noted_at clock; Option.map again until;
             ])
  | S.Deferred -> (
      match until with
      | None -> held [ cause_or_unknown ]
      | Some (at, by) ->
          held
            [
              cause_or_unknown;
              say lang
                ~ko:
                  (Printf.sprintf "%s 까지 다른 후보 먼저 (%s)" (instant at)
                     (until_by_label ~lang by))
                ~en:
                  (Printf.sprintf "Other candidates first until %s (%s)"
                     (instant at) (until_by_label ~lang by));
            ])
  | S.Blocked -> held [ cause_or_unknown ]
  | S.Verified | S.Unverified -> state_label ~lang state

let tone ({ S.state; cause = _; until = _ } : S.t) =
  match state with
  | S.Blocked_account | S.Blocked -> (Theme.Status_critical, Glyph.Live_failing)
  | S.Deferred -> (Theme.Status_attention, Glyph.Live_paused)
  | S.Verified -> (Theme.Status_ok, Glyph.Live_healthy)
  | S.Unverified -> (Theme.Status_historical, Glyph.Missing_unreported)

let no_runtime_label ~lang = say lang ~ko:"런타임 없음" ~en:"No runtime"
