open Masc_tui_core
open Masc_tui_store

let draw_mismatch card ~window (m : Model.t) =
  let instances =
    match m.freshness.observer with
    | Health.Workspace_mismatch { expected_instance; observed_instance } ->
        Say.make
          ~ko:
            (Printf.sprintf "기대값: %s · 관측값: %s" expected_instance
               observed_instance)
          ~en:
            (Printf.sprintf "Expected: %s · Observed: %s" expected_instance
               observed_instance)
    | Health.Connecting | Health.Live _ | Health.Reconnecting _ | Health.Stale _
    | Health.Disconnected _ ->
        Say.make ~ko:"서버 인스턴스가 재시작되었거나 다른 작업 공간입니다."
          ~en:"Server restarted or points to a different workspace instance."
  in
  let recovery =
    match m.server_identity.mismatch_state with
    | Model.Mismatch_recovering ->
        ( Gate_card.Status Theme.Status_attention
        , Say.make ~ko:"◌ 자동 핸드셰이크 재동기화 중..."
            ~en:"◌ Automatic handshake resync in progress..." )
    | Model.Mismatch_halted | Model.Mismatch_none ->
        ( Gate_card.Status Theme.Status_critical
        , Say.make ~ko:"✕ 자동 복구 한도 도달 — 수동 재연결 필요"
            ~en:"✕ Auto-recovery halted — manual re-handshake required" )
  in
  let inner =
    Gate_card.frame card ~window
      ~badge:
        (Gate_card.badge card ~glyph:Glyph.Warning_triangle ~tone:Theme.Status_critical
           (Say.literal "409"))
      (Say.make ~ko:"작업 공간 불일치 복구 (409)" ~en:"Workspace Mismatch Recovery (409)")
  in
  Gate_card.lines card inner ~rail:Theme.Status_critical
    [
      (Gate_card.Strong, instances);
      recovery;
      Gate_card.blank;
      ( Gate_card.Status Theme.Status_ok
      , Say.make ~ko:"[r] 작업 공간 핸드셰이크 재시도  ·  [Ctrl+Q] 종료"
          ~en:"[r] Retry workspace handshake  ·  [Ctrl+Q] Quit" );
    ]

let autostart (m : Model.t) =
  match m.server_starting with
  | Some _ ->
      Say.make ~ko:"로컬 서버를 시작하는 중입니다. 준비되면 자동으로 연결합니다."
        ~en:"Starting a local server. The TUI will connect when it is ready."
  | None when m.server_identity.autostart_attempted ->
      Say.make ~ko:"로컬 서버 자동 시작을 시도했습니다."
        ~en:"Local server autostart was attempted."
  | None ->
      Say.make ~ko:"로컬 MASC 서버를 시작하거나 재연결하세요."
        ~en:"Start the local MASC server or retry connection."

(* The toast that also says it is one cut line and leaves in seconds. *)
let start_failure (inner : Rect.t) (m : Model.t) =
  match m.server_identity.start_failure with
  | None -> []
  | Some reason ->
      let width = Int.max 1 (inner.w - 6) in
      Gate_card.blank
      :: (Chat_secrets.scrub_secrets_in_text reason
         |> String.split_on_char '\n'
         |> List.concat_map (fun line ->
                Masc_tui_term.Grapheme.wrap_line ~width
                  (Text_util.sanitize_literal_line line))
         |> List.map (fun line ->
                (Gate_card.Status Theme.Status_attention, Say.literal line)))

let draw_unreachable card ~window (m : Model.t) =
  let reason =
    match m.freshness.observer with
    | Health.Disconnected { reason; _ } | Health.Reconnecting { reason; _ } ->
        Say.literal (Render_util.string_of_transport_error ~lang:m.lang reason)
    | Health.Connecting | Health.Live _ | Health.Stale _ | Health.Workspace_mismatch _ ->
        Say.make ~ko:"MASC 서버에 연결할 수 없습니다."
          ~en:"Unable to reach the MASC server."
  in
  let inner =
    Gate_card.frame card ~window
      ~badge:
        (Gate_card.badge card ~glyph:Glyph.Live_idle ~tone:Theme.Status_critical
           (Say.make ~ko:"연결 끊김" ~en:"OFFLINE"))
      (Say.make ~ko:"서버 오프라인" ~en:"Server Offline")
  in
  Gate_card.lines card inner ~rail:Theme.Status_critical
    ([
       ( Gate_card.Status Theme.Status_critical
       , Say.map (fun reason -> Glyph.to_utf8 Glyph.Live_failing ^ " " ^ reason) reason );
       (Gate_card.Quiet, autostart m);
       Gate_card.blank;
       ( Gate_card.Status Theme.Status_ok
       , Say.make ~ko:"[s] 로컬 서버 시작  ·  [r] 재시도  ·  [Ctrl+Q] 종료"
           ~en:"[s] Start local server  ·  [r] Retry  ·  [Ctrl+Q] Quit" );
     ]
    @ start_failure inner m)

let draw card ~window (m : Model.t) =
  match m.server_identity.mismatch_state, m.freshness.observer with
  | (Model.Mismatch_recovering | Model.Mismatch_halted), _
  | Model.Mismatch_none, Health.Workspace_mismatch _ ->
      draw_mismatch card ~window m
  | ( Model.Mismatch_none
    , ( Health.Connecting | Health.Live _ | Health.Reconnecting _ | Health.Stale _
      | Health.Disconnected _ ) ) ->
      draw_unreachable card ~window m
