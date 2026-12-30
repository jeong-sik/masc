open Masc_tui_core
open Models_entry

let title settings { into; way } =
  let whose =
    match into with
    | New { label; _ } -> Say.literal label
    | Again account -> Models_words.account_of settings account
  in
  match way, into with
  | Key _, New _ -> Say.make ~ko:(whose.ko ^ " API 키 입력") ~en:(whose.en ^ " API key")
  | Key _, Again _ ->
      Say.make ~ko:(whose.ko ^ " 계정 API 키 교체")
        ~en:(Printf.sprintf "Replace API key for %s" whose.en)
  | (Command _ | Login _), New _ ->
      Say.make ~ko:(whose.ko ^ " 로그인") ~en:(Printf.sprintf "Sign in to %s" whose.en)
  | (Command _ | Login _), Again _ ->
      Say.make ~ko:(whose.ko ^ " 계정에 다시 로그인")
        ~en:(Printf.sprintf "Sign in again to %s" whose.en)

let calm = Models_sentence.calm

let about_login { started; address; code; failed; delivery; _ } =
  match failed, started with
  | Some says, _ -> [ { Models_sentence.urgent = true; says } ]
  | None, None -> [ calm ~ko:"로그인 화면을 여는 중입니다." ~en:"Opening sign-in." ]
  | None, Some _ when delivery = Admission_unknown ->
      [ calm ~ko:"입력 접수를 확인하지 못했습니다. 프로그램의 응답을 기다립니다."
          ~en:"Input unconfirmed. Waiting for the program to respond." ]
  | None, Some _ when delivery <> Ready_for_input ->
      [ calm ~ko:"입력이 프로그램에 전달되기를 기다립니다."
          ~en:"Waiting for the input to reach the program." ]
  | None, Some _ -> (
      let page =
        match address with
        | None -> []
        | Some _ ->
            [
              calm ~ko:"브라우저에서 로그인하세요. 필요하면 Tab으로 페이지를 여세요."
                ~en:"Sign in using your browser. Press Tab to open the page if needed.";
            ]
      in
      match code, address with
      | Some code, _ ->
          page
          @ [
              calm ~ko:("페이지에 입력할 코드: " ^ code)
                ~en:("Verification code for that page: " ^ code);
              calm ~ko:"로그인 완료를 기다리는 중입니다. 여기에 입력할 내용은 없습니다."
                ~en:"Waiting for sign-in to complete. Nothing to enter here.";
            ]
      | None, Some _ ->
          page
          @ [
              calm ~ko:"로그인 완료를 기다리는 중입니다. 코드를 받으면 아래에 붙여 넣으세요."
                ~en:"Waiting for sign-in to complete. If you receive a code, paste it below.";
            ]
      | None, None ->
          [
            calm ~ko:"로그인 완료를 기다리는 중입니다." ~en:"Waiting for sign-in to complete.";
          ])

let about { way; into } =
  match way with
  | Key { attempt = Some _; _ } ->
      [ calm ~ko:"API 키를 교체하는 중입니다." ~en:"Replacing the API key." ]
  | Key { attempt = None; _ } ->
      let replaces =
        match into with
        | New _ -> []
        | Again _ ->
            [
              calm ~ko:"현재 사용 중인 키를 이 키로 교체합니다."
                ~en:"This key replaces the one the account currently uses.";
            ]
      in
      replaces
      @ [
          calm ~ko:"MASC 서버가 파일에 보관합니다. 화면과 로그에는 표시되지 않습니다."
            ~en:"The MASC server stores it in a file. It is not displayed or logged.";
        ]
  | Command _ ->
      [
        calm
          ~ko:"MASC 서버가 실행 중인 컴퓨터의 터미널에서 이 명령으로 로그인한 뒤 Enter를 누르세요."
          ~en:
            "Sign in with this command in a terminal on the machine running MASC, then press \
             Enter.";
      ]
  | Login login -> about_login login

let page { way; _ } =
  match way with
  | Key _ | Command _ -> Say.make ~ko:"키 발급 페이지" ~en:"API key page"
  | Login _ -> Say.make ~ko:"로그인 페이지" ~en:"Sign-in page"

let field_hint { way; _ } =
  match way with
  | Key { attempt = None; _ } ->
      Some (Say.make ~ko:"API 키를 붙여 넣으세요" ~en:"Paste the API key")
  | Login { failed = None; started = Some _; code = None; address = Some _; _ } ->
      Some (Say.make ~ko:"코드를 여기에 붙여 넣으세요" ~en:"Paste the code here")
  | Login { failed = None; started = Some _; code = None; address = None; _ } ->
      Some
        (Say.make ~ko:"아래에서 값을 물으면 여기에 입력하세요"
           ~en:"If a value is asked for below, enter it here")
  | Key { attempt = Some _; _ } | Command _ | Login { failed = Some _; _ }
  | Login { failed = None; started = None; _ }
  | Login { failed = None; started = Some _; code = Some _; _ } ->
      None
