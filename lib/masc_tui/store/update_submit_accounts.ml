open Masc_tui_core
open Masc_tui_protocol
open Result.Syntax
module Form = Update_submit_form

(* An API key is never put into a notice or the log. *)

let start_login (form : Form.t) =
  let integration_id = Form.text form "ma_login_integration" in
  let attempt, runtime =
    Runtime_accounts_store.begin_setup_login form.m.runtime
  in
  let terminal_size =
    Wire_setup_login.clamp_setup_login_terminal_size
      ~rows:form.m.viewport.rows ~columns:form.m.viewport.cols
  in
  Form.close_and_post
    { form with m = { form.m with runtime } }
    (Say.make
       ~ko:("다중 계정 CLI 로그인 시작 중: " ^ integration_id)
       ~en:("Starting Multi-Account CLI login for " ^ integration_id))
    (Cmd.Post_setup_login_start { attempt; integration_id; terminal_size })

let add_key form =
  let integration_id = Form.text form "ma_key_integration" in
  Form.close_and_post form
    (Say.make
       ~ko:("개인 API 키 계정 등록 중: " ^ integration_id)
       ~en:("Registering personal API key for " ^ integration_id))
    (Cmd.Post_ma_setup_account_key
       { integration_id; key = Form.text form "ma_key_secret" })

(* What a check said about the old key is not about the new one. *)
let without_verification (form : Form.t) ~provider_account_id : Form.t =
  let account =
    Account_store.dismiss_verification ~provider_account_id form.m.account
  in
  { form with m = { form.m with account } }

let replace_key (form : Form.t) ~provider_account_id =
  Ok
    ( Form.close
        (without_verification form ~provider_account_id)
        (Say.make
           ~ko:("개인 API 키 교체 중: " ^ provider_account_id)
           ~en:("Rotating personal API key for " ^ provider_account_id))
    , [
        Cmd.Http_put
          {
            epoch = form.m.epoch;
            req =
              Cmd.Put_ma_setup_account_key
                { provider_account_id; key = Form.text form "ma_key_secret" };
          };
      ] )

let remove_key (form : Form.t) ~provider_account_id =
  let* () =
    Form.require
      (String.equal
         (Form.text form "confirm_provider_account_id")
         provider_account_id)
      (Printf.sprintf "Type exact provider_account_id (%s) to confirm"
         provider_account_id)
  in
  Ok
    ( Form.close
        (without_verification form ~provider_account_id)
        (Say.make
           ~ko:("개인 API 키 계정 삭제 중: " ^ provider_account_id)
           ~en:("Removing personal key account: " ^ provider_account_id))
    , [
        Cmd.Http_delete
          {
            epoch = form.m.epoch;
            req = Cmd.Delete_ma_setup_account_key { provider_account_id };
          };
      ] )

let check (form : Form.t) ~provider_account_id ~integration_id =
  let* { Account_check_form.model; effort; thinking } =
    Result.map_error (Say.resolve form.m.lang)
      (let* models =
         Account_check_form.to_choose
           (Account_store.offer_of ~integration_id form.m.account)
       in
       Account_check_form.chosen ~models form.modal)
  in
  let* request, account =
    Account_store.begin_verification ~provider_account_id ~integration_id
      ~model ~effort ~thinking form.m.account
    |> Option.to_result ~none:"The account changed or is unavailable"
  in
  Form.close_and_post
    { form with m = { form.m with account } }
    (Say.make
       ~ko:
         (Printf.sprintf "계정 검증 요청 중 (%s · %s)..." provider_account_id
            model)
       ~en:
         (Printf.sprintf "Checking account (%s · %s)..." provider_account_id
            model))
    (Cmd.Post_setup_account_verify request)

let create_keeper form =
  let module Instructions = Wire_personal_keepers.Instructions in
  let* keeper_name =
    Keeper_id.Keeper_name.of_string (Form.text form "ma_keeper_id")
  in
  let* instructions =
    match Instructions.of_string (Form.raw_text form "ma_keeper_instructions") with
    | Ok text -> Ok (Some text)
    | Error Instructions.Blank -> Ok None
    | Error (Instructions.Too_long { bytes }) ->
        let reason =
          Say.make
            ~ko:
              (Printf.sprintf "지시문이 너무 깁니다 (%d바이트, 최대 %d바이트)"
                 bytes Instructions.max_bytes)
            ~en:
              (Printf.sprintf "Instructions are too long (%d bytes, max %d bytes)"
                 bytes Instructions.max_bytes)
        in
        Error (Say.resolve form.m.lang reason)
  in
  let* activation =
    match Wire_personal_keepers.Activation.of_string
            (Form.raw_text form Modal_form.personal_activation_key) with
    | Some selected -> Ok selected
    | None ->
        Error (Say.resolve form.m.lang
          (Say.make ~ko:"실행 방식을 좌우 화살표로 고르세요."
             ~en:"Choose when to run with the left or right arrow."))
  in
  let keeper_id = Keeper_id.Keeper_name.to_string keeper_name in
  Form.post_numbered form (fun modal_submission_id ->
      Cmd.Post_auth_keeper_create { keeper_id; instructions; activation; modal_submission_id })

let connect_model form ~keeper_id =
  let* runtime_id =
    Wire_personal_keepers.validate_authz_id ~field:"runtime_id"
      (Form.text form "ma_runtime_id")
  in
  Form.close_and_post form
    (Say.make
       ~ko:(Printf.sprintf "모델 연결 중: %s -> %s" keeper_id runtime_id)
       ~en:(Printf.sprintf "Connecting model: %s -> %s" keeper_id runtime_id))
    (Cmd.Post_auth_keeper_assign { keeper_id; runtime_id })

let turn_already_running ~running_keeper ~keeper_id =
  Say.make
    ~ko:
      (if String.equal running_keeper keeper_id then
         Printf.sprintf
           "%s에 대한 턴이 이미 전송 중입니다 — 완료 후 다시 시도하세요"
           keeper_id
       else
         Printf.sprintf
           "다른 Keeper(%s)의 턴이 전송 중입니다 — 완료 후 다시 시도하세요"
           running_keeper)
    ~en:
      (Printf.sprintf
         "A turn for %s is already in flight — wait for it to finish"
         running_keeper)

let turn_preview message =
  Text_util.sanitize_single_line message
  |> Masc_tui_term.Grapheme.truncate_to_width ~max_width:60 ~ellipsis:"..."

let send_turn (form : Form.t) ~keeper_id ~expected_conversation_id =
  match form.m.personal_keepers.turn_in_flight with
  | Some (running_keeper, _) ->
      Form.warn form (turn_already_running ~running_keeper ~keeper_id)
  | None ->
      let* message =
        Wire_personal_keepers.validate_turn_message
          (Form.raw_text form "ma_turn_message")
        |> Result.map_error (function
             | Wire_personal_keepers.Message_blank -> "Message cannot be empty"
             | Wire_personal_keepers.Message_too_long { bytes; max_bytes } ->
                 Printf.sprintf "Message is too long (%d bytes; max %d bytes)"
                   bytes max_bytes)
      in
      let personal_keepers =
        Personal_keepers_store.start_turn_in_flight ~keeper_id
          ~preview:(turn_preview message) form.m.personal_keepers
      in
      Form.close_and_post
        { form with m = { form.m with personal_keepers } }
        (Say.make
           ~ko:("개인 Keeper에 전송 중: " ^ keeper_id)
           ~en:("Sending turn to personal keeper: " ^ keeper_id))
        (Cmd.Post_auth_keeper_turn
           {
             keeper_id;
             message;
             expected_conversation_id = Some expected_conversation_id;
           })
