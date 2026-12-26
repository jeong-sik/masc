open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

type copy = {
  title : Say.t;
  badge : Say.t;
  detail : Gate_card.tone * Say.t;
  remediation : Say.t;
  mode : Say.t;
}

let starting_copy step =
  {
    title = Say.make ~ko:"서버 시작 중" ~en:"Server starting";
    badge = Say.make ~ko:"연결 대기" ~en:"Waiting";
    detail =
      ( Gate_card.Status Theme.Status_attention
      , match step with
        | Some step -> Server_boot.progress step
        | None ->
            Say.make ~ko:"서버 응답을 기다리는 중입니다."
              ~en:"Waiting for the server to respond." );
    remediation =
      Say.make ~ko:"서버가 준비되면 자동으로 연결합니다."
        ~en:"The TUI will connect when the server is ready.";
    mode = Say.make ~ko:"시작 중" ~en:"starting";
  }

let session_copy session =
  {
    title = Rbac.auth_gate_title session;
    badge = Rbac.session_badge ~compact:true session;
    detail =
      ( Gate_card.Status Theme.Status_critical
      , Rbac.auth_gate_detail session
        |> Say.map (fun detail -> Glyph.to_utf8 Glyph.Locked ^ " " ^ detail) );
    remediation = Rbac.auth_gate_remediation session;
    mode =
      (match session with
       | Rbac.Probing_health | Rbac.Probing_identity _ ->
           Say.make ~ko:"확인 중" ~en:"probing"
       | Rbac.Signed_in _ | Rbac.Signed_out _ | Rbac.Auth_unavailable _ ->
           Say.make ~ko:"다중 계정" ~en:"multi-account");
  }

let server (m : Model.t) (mode : Say.t) =
  match m.server_identity.health with
  | Some { scope = Wire_common.Public_health; version; _ } ->
      Say.make
        ~ko:(Printf.sprintf "서버 %s (%s)" version mode.ko)
        ~en:(Printf.sprintf "Server %s (%s)" version mode.en)
  | Some { scope = Wire_common.Full_health workspace; version; _ } ->
      Say.make
        ~ko:(Printf.sprintf "서버 %s (%s) · %s" version mode.ko workspace.base_path)
        ~en:(Printf.sprintf "Server %s (%s) · %s" version mode.en workspace.base_path)
  | None -> Say.make ~ko:("모드: " ^ mode.ko) ~en:("Mode: " ^ mode.en)

let token_entry (editor : Account_store.token_editor) =
  let masked = Account_store.masked_draft_display editor in
  let error =
    Option.to_list editor.error
    |> List.map (fun error -> (Gate_card.Status Theme.Status_critical, Say.literal error))
  in
  ( Gate_card.Strong
  , Say.make
      ~ko:(Printf.sprintf "Bearer / PAT (마스킹): %s " masked)
      ~en:(Printf.sprintf "Bearer / PAT (masked): %s " masked) )
  :: error
  @ [
      ( Gate_card.Keys
      , Say.make
          ~ko:"[Enter] 토큰 적용 및 재시도  ·  [Ctrl+U] 지우기  ·  [Esc] 취소"
          ~en:"[Enter] Apply token & retry  ·  [Ctrl+U] Wipe  ·  [Esc] Cancel" );
    ]

let token_lines (account : Account_store.t) =
  if account.token_editor.active then token_entry account.token_editor
  else if account.clear_token_armed then
    [
      ( Gate_card.Status Theme.Status_attention
      , Say.make
          ~ko:"토큰 해제 확인: 한 번 더 [c]를 누르면 토큰 해제 · [Esc] 취소"
          ~en:"Press [c] again to clear token, [Esc] to cancel" );
      ( Gate_card.Keys
      , Say.make ~ko:"[c] 해제 확정  ·  [Esc] 취소  ·  [Ctrl+Q] 종료"
          ~en:"[c] Confirm Clear  ·  [Esc] Cancel  ·  [Ctrl+Q] Quit" );
    ]
  else
    [
      Gate_card.blank;
      ( Gate_card.Keys
      , Say.make
          ~ko:"[t] 토큰/PAT 입력  ·  [c] 토큰 해제  ·  [f] 파일/환경  ·  [r] 재확인  ·  [Ctrl+Q] 종료"
          ~en:"[t] Enter/Rotate Token  ·  [c] Clear Token  ·  [f] File/Env  ·  [r] Retry  ·  [Ctrl+Q] Quit" );
    ]

let draw card ~window (m : Model.t) =
  let copy =
    match m.server_starting with
    | Some { step; _ } -> starting_copy step
    | None -> session_copy m.auth_session
  in
  let inner =
    Gate_card.frame card ~window
      ~badge:
        (Gate_card.badge card ~glyph:Glyph.Locked ~tone:Theme.Status_attention copy.badge)
      copy.title
  in
  Gate_card.lines card inner ~rail:Theme.Status_attention
    ((Gate_card.Strong, server m copy.mode)
     :: copy.detail
     :: (Gate_card.Quiet, copy.remediation)
     :: token_lines m.account)
