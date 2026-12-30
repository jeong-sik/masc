open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

type input =
  | Typing_token
  | Confirming_clear
  | Choosing_account

let input (store : Account_store.t) =
  if store.token_editor.active then Typing_token
  else if store.clear_token_armed then Confirming_clear
  else Choosing_account

type tone =
  | Strong
  | Body
  | Label
  | Quiet
  | Accent
  | Status of Theme.status_token

type field = {
  name : string;
  value : string;
  tone : tone;
}

type row =
  | Text of tone * string
  | Fields of field list
  | Section of string
  | Token_editor of string
  | Account of { selected : bool; text : string }

type cursor = {
  first : int;
  last : int;
}

type t = {
  head : row list;
  list : row list;
  cursor : cursor option;
}

let say lang ~ko ~en = Say.resolve lang (Say.make ~ko ~en)

(* Words of a server or a provider, which can quote a secret. *)
let one_line text = Chat_secrets.scrub_secrets_in_text text |> Text_util.sanitize_single_line
let refused words = Text (Status Theme.Status_critical, Glyph.to_utf8 Glyph.Locked ^ words)

(* {1 Who is signed in} *)

let mode_label lang : Rbac.auth_session -> string = function
  | Probing_health | Probing_identity _ -> say lang ~ko:"확인 중" ~en:"Probing"
  | Signed_in _ | Signed_out _ | Auth_unavailable _ ->
      say lang ~ko:"계정 인증" ~en:"Account RBAC"

let token_source_label lang : Account_store.token_source -> string = function
  | Token_startup_default ->
      say lang ~ko:"시작 기본값 ($MASC_TOKEN / local-operator.session)"
        ~en:"startup default ($MASC_TOKEN / local-operator.session)"
  | Token_runtime_set -> say lang ~ko:"런타임 설정됨 (마스킹)" ~en:"runtime override (masked)"
  | Token_runtime_cleared -> say lang ~ko:"런타임 해제됨 (없음)" ~en:"runtime cleared (none)"

let binding session =
  let name = Rbac.binding_display_to_string (Rbac.binding_display_of_session session) in
  match Rbac.binding_id_of_session session with
  | Some id -> Printf.sprintf "%s (%s)" name id
  | None -> name

let identity lang session (store : Account_store.t) =
  [
    Fields
      [
        { name = say lang ~ko:"모드" ~en:"Mode"; value = mode_label lang session; tone = Strong };
        {
          name = say lang ~ko:"역할" ~en:"Role";
          value = Rbac.role_display session;
          tone = Status Theme.Status_ok;
        };
      ];
    Fields
      [
        {
          name = say lang ~ko:"계정" ~en:"Principal";
          value = Rbac.principal_display session;
          tone = Body;
        };
        { name = say lang ~ko:"인증 방식" ~en:"Binding"; value = binding session; tone = Body };
      ];
    Fields
      [
        {
          name = say lang ~ko:"토큰" ~en:"Token";
          value = token_source_label lang store.token_source;
          tone = Quiet;
        };
      ];
  ]

(* {1 What waits for the person} *)

let auth_error lang session =
  Rbac.auth_error_detail_of_session session
  |> Option.map (fun detail ->
         refused (say lang ~ko:" 인증 오류: " ~en:" Auth error: " ^ one_line detail))

let token_change lang (store : Account_store.t) =
  match input store with
  | Choosing_account -> []
  | Confirming_clear ->
      [
        Text
          ( Status Theme.Status_attention
          , say lang ~ko:"토큰 해제 확인: 한 번 더 [c]를 누르면 토큰 해제 · [Esc] 취소"
              ~en:"Press [c] again to clear token, [Esc] to cancel" );
      ]
  | Typing_token ->
      let prompt = say lang ~ko:"Bearer / PAT 입력 (마스킹): " ~en:"Bearer / PAT (masked): " in
      Token_editor (prompt ^ Account_store.masked_draft_display store.token_editor)
      :: Option.fold store.token_editor.error ~none:[] ~some:(fun error ->
             [ Text (Status Theme.Status_critical, error) ])

(* The code or the page that a login waits for is typed somewhere else, so it
   stays in view until the login ends. *)
let login lang session (runtime : Runtime_state.t) =
  (if Rbac.is_allowed session Rbac.Manage_own_provider then runtime.setup_login else None)
  |> Option.map (fun (receipt : Wire_setup_login.setup_login_receipt) ->
         let name =
           match Runtime_accounts_store.active_setup_login_id runtime with
           | Some _ when runtime.setup_login_stream_lost ->
               say lang ~ko:"연결 끊김 · [L] 상태 확인 · [l] 새 로그인" ~en:"Disconnected · [L] Poll · [l] New login"
           | Some _ -> say lang ~ko:"진행 중인 CLI 로그인" ~en:"Active CLI login"
           | None -> say lang ~ko:"CLI 로그인" ~en:"CLI login"
         in
         let code =
           Option.fold ~none:"" ~some:(fun value -> " · code=" ^ value) runtime.setup_login_device_code
         in
         let state =
           Text (Accent, Printf.sprintf "%s: %s%s [%s] (%s)" name receipt.integration_id code
                   receipt.status receipt.login_id)
         in
         match Runtime_accounts_store.setup_login_page runtime with
         | Some page ->
             let label = say lang ~ko:"[o] 주소 확인 후 열기" ~en:"[o] Review and open" in
             [ state; Text (Accent, label ^ " · " ^ (page :> string)) ]
         | None -> [ state ])
  |> Option.value ~default:[]

(* {1 The accounts of this person} *)

(* What stands for a list that is not there. *)
let listed ~loading ~failed ~unread ~rows = function
  | Observed.Loading _ -> [ [ Text (Quiet, loading) ] ]
  | Observed.Failed { reason; _ } ->
      [ [ Text (Status Theme.Status_attention, failed ^ one_line reason) ] ]
  | Observed.Unreported | Observed.Absent -> [ [ Text (Quiet, unread) ] ]
  | Observed.Value { data; _ } -> rows data

let runtime_label lang (runtime : Wire_account.provider_runtime) =
  let name = Say.resolve lang (Account_store.runtime_name runtime) in
  match runtime.unread with
  | None -> name
  | Some reason ->
      Printf.sprintf "%s (%s)" name (Say.resolve lang (Account_store.unread_reason reason))

let account_text lang store (account : Wire_account.provider_account) =
  let kind =
    match account.kind with
    | Provider_login -> say lang ~ko:"로그인" ~en:"login"
    | Provider_key state ->
        say lang ~ko:"키:" ~en:"key:" ^ Wire_account.provider_key_state_to_string state
  in
  let blocked =
    Option.fold account.blocked ~none:"" ~some:(fun why ->
        " [" ^ Wire_account.provider_blocked_to_string why ^ "]")
  in
  let models =
    match
      Account_store.runtimes_for_account ~provider_account_id:account.provider_account_id store
    with
    | [] -> say lang ~ko:"검증한 모델 없음" ~en:"no checked model"
    | runtimes -> String.concat ", " (List.map (runtime_label lang) runtimes)
  in
  Printf.sprintf "%s  [%s · %s]%s  -> %s" account.provider_account_id account.integration_id kind
    blocked models

let check_text lang (check : Wire_account.account_verify_response) =
  let module Check = Wire_account.Verification in
  let tone, outcome =
    match check.outcome with
    | Check.Recorded recorded ->
        ( Status Theme.Status_ok
        , Printf.sprintf "%s (%s)" (one_line check.runtime_id) (Check.recorded_name recorded) )
    | Check.Refused { code; message } ->
        ( Status Theme.Status_attention
        , Printf.sprintf "%s · %s" (Check.code_name code) (one_line message) )
  in
  let mark passed name = (if passed then "✓" else "✗") ^ name in
  let steps =
    String.concat " "
      [
        mark check.response (say lang ~ko:"응답" ~en:"resp");
        mark check.tool_called (say lang ~ko:"도구" ~en:"tool");
        mark check.tool_roundtrip (say lang ~ko:"왕복" ~en:"rt");
      ]
  in
  let asked = one_line check.selected_model in
  let model =
    match check.observed_model with
    | Some observed when not (String.equal observed check.selected_model) ->
        asked ^ " → " ^ one_line observed
    | Some _ | None -> asked
  in
  Text
    ( tone
    , Printf.sprintf "    %s · %s [%s] · %s · %s"
        (say lang ~ko:"최근 검증" ~en:"Last check")
        (Check.status_name check) steps model outcome )

let is_selected store (account : Wire_account.provider_account) =
  match Account_store.selected_provider_account store with
  | Some here -> String.equal here.provider_account_id account.provider_account_id
  | None -> false

let account_rows lang store (account : Wire_account.provider_account) =
  let check =
    match Account_store.last_verification store with
    | Some (id, check) when String.equal id account.provider_account_id ->
        [ check_text lang check ]
    | Some _ | None -> []
  in
  Account { selected = is_selected store account; text = account_text lang store account } :: check

(* One block of rows for each account. *)
let accounts lang (store : Account_store.t) =
  listed store.provider_accounts
    ~loading:(say lang ~ko:"내 계정을 읽는 중..." ~en:"Reading your accounts...")
    ~failed:(say lang ~ko:"내 계정을 읽지 못했습니다: " ~en:"Your accounts could not be read: ")
    ~unread:
      (say lang ~ko:"내 계정을 아직 읽지 않았습니다 ([r] 새로고침)"
         ~en:"Your accounts are not read yet ([r] refresh)")
    ~rows:(fun (snapshot : Wire_account.provider_accounts_snapshot) ->
      match snapshot.provider_accounts with
      | [] ->
          [
            [
              Text
                ( Quiet
                , say lang ~ko:"연결한 계정이 없습니다 ([l] 로그인 · [K] API 키 등록)"
                    ~en:"No account is connected ([l] sign in · [K] add an API key)" );
            ];
          ]
      | accounts -> List.map (account_rows lang store) accounts)

(* {1 What the person can connect} *)

(* The names that fit beside the rest of a provider's row. *)
let named_models = 2

let models_text lang (models : Wire_account.person_model list) =
  let names = List.map (fun (model : Wire_account.person_model) -> model.model) models in
  let left_out = List.length names - named_models in
  if List.is_empty names then say lang ~ko:"호출 가능한 모델 없음" ~en:"no model to call"
  else if left_out <= 1 then String.concat ", " names
  else Printf.sprintf "%s (+%d)" (String.concat ", " (List.take named_models names)) left_out

let integration_row lang (integration : Wire_account.person_integration) =
  let ways =
    match integration.connect with
    | [] -> say lang ~ko:"연결 방법 없음" ~en:"no way to connect"
    | ways -> String.concat "," (List.map Wire_account.connect_method_to_string ways)
  in
  let tone, calls =
    match integration.calls with
    | Calls_allowed -> (Label, say lang ~ko:"허용" ~en:"OK")
    | Calls_refused why ->
        ( Status Theme.Status_attention
        , say lang ~ko:"거절됨: " ~en:"refused: " ^ Wire_account.integration_refusal_to_string why
        )
  in
  Text
    ( tone
    , Printf.sprintf "%s (%s) [%s] %s · %s" integration.integration_id integration.display_name
        ways calls
        (models_text lang integration.models) )

let integrations lang (store : Account_store.t) =
  listed store.integrations
    ~loading:
      (say lang ~ko:"연결 가능한 제공자를 불러오는 중..." ~en:"Reading the providers you can connect...")
    ~failed:
      (say lang ~ko:"연결 가능한 제공자를 읽지 못했습니다: "
         ~en:"The providers you can connect could not be read: ")
    ~unread:
      (say lang ~ko:"연결 가능한 제공자를 아직 불러오지 않았습니다 ([r] 새로고침)"
         ~en:"The providers you can connect are not read yet ([r] refresh)")
    ~rows:(fun (snapshot : Wire_account.person_integrations_snapshot) ->
      match snapshot.integrations with
      | [] ->
          [
            [
              Text
                ( Quiet
                , say lang ~ko:"이 서버에는 연결 가능한 제공자가 없습니다"
                    ~en:"This server has no provider to connect" );
            ];
          ]
      | integrations -> List.map (fun one -> [ integration_row lang one ]) integrations)
  |> List.concat

(* {1 What the person is allowed to do} *)

let capabilities lang session =
  let allowed, denied =
    Rbac.capability_rows_of_session session
    |> List.partition_map (fun (row : Rbac.capability_row) ->
           match row.verdict with
           | Allowed -> Left ()
           | Denied reason ->
               Right
                 (Printf.sprintf "%s (%s)" (Say.resolve lang row.label)
                    (Say.resolve lang (Rbac.short_deny_reason_say reason))))
  in
  let allowed = List.length allowed in
  match denied with
  | [] ->
      Text
        ( Status Theme.Status_ok
        , say lang
            ~ko:(Printf.sprintf "권한: 전체 허용 (%d/%d)" allowed allowed)
            ~en:(Printf.sprintf "Capabilities: all allowed (%d/%d)" allowed allowed) )
  | _ :: _ ->
      let count = List.length denied and names = String.concat ", " denied in
      Text
        ( Quiet
        , say lang
            ~ko:(Printf.sprintf "권한: 허용 %d · 제한 %d (%s)" allowed count names)
            ~en:(Printf.sprintf "Capabilities: %d allowed · %d restricted (%s)" allowed count names)
        )

let keepers_accounts lang session =
  if Rbac.is_allowed session Rbac.Admin_only then
    [
      Text
        ( Label
        , say lang ~ko:"Keeper가 쓰는 계정은 모델 화면에 있습니다 ([Ctrl+L])"
            ~en:"The accounts Keepers use are on the Models screen ([Ctrl+L])" );
    ]
  else []

(* {1 The window} *)

let cursor_on index ~before ~blocks ~after =
  let rows = List.fold_left (fun count rows -> count + List.length rows) in
  let first = rows (List.length before) (List.take index blocks) in
  match List.drop index blocks with
  | [] -> None
  | [ last_account ] -> Some { first; last = rows first [ last_account; after ] - 1 }
  | account :: _ :: _ -> Some { first; last = rows first [ account ] - 1 }

let own_accounts lang session (store : Account_store.t) =
  let standing = keepers_accounts lang session @ [ capabilities lang session ] in
  match Rbac.decide session Rbac.Manage_own_provider with
  | Denied reason ->
      (Text (Quiet, Say.resolve lang (Rbac.deny_reason_say reason)) :: standing, None)
  | Allowed ->
      let before =
        Option.fold store.own_provider_forbidden ~none:[] ~some:(fun detail ->
            [
              refused
                (say lang ~ko:" 권한 부족 (HTTP 403): " ~en:" HTTP 403 (permission required): "
                ^ one_line detail);
            ])
      in
      let blocks = accounts lang store in
      let after =
        (Section (say lang ~ko:"연결할 수 있는 제공자" ~en:"Providers you can connect")
         :: integrations lang store)
        @ standing
      in
      let cursor =
        match input store with
        | Typing_token -> None
        | Confirming_clear | Choosing_account ->
            Option.bind
              (List.find_index (is_selected store) (Account_store.accounts_list store))
              (cursor_on ~before ~blocks ~after)
      in
      (before @ List.concat blocks @ after, cursor)

let of_model (model : Model.t) =
  let lang = model.lang and session = model.auth_session and store = model.account in
  let head =
    identity lang session store
    @ Option.to_list (auth_error lang session)
    @ token_change lang store
    @ login lang session model.runtime
    @ [ Section (say lang ~ko:"내 모델 계정" ~en:"My model accounts") ]
  in
  let list, cursor = own_accounts lang session store in
  { head; list; cursor }
