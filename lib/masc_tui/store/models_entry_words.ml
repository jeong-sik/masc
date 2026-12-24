open Masc_tui_core
open Models_entry

let title settings { into; way } =
  let whose =
    match into with
    | New { label; _ } -> Say.literal label
    | Again account -> Models_words.account_of settings account
  in
  match way, into with
  | Key _, New _ -> Say.make ~ko:(whose.ko ^ " 키 넣기") ~en:(whose.en ^ " key")
  | Key _, Again _ ->
      Say.make ~ko:(whose.ko ^ " 계정의 키 바꾸기")
        ~en:(Printf.sprintf "Replace the key of %s" whose.en)
  | (Command _ | Login _), New _ ->
      Say.make ~ko:(whose.ko ^ " 로그인") ~en:(Printf.sprintf "Sign in to %s" whose.en)
  | (Command _ | Login _), Again _ ->
      Say.make ~ko:(whose.ko ^ " 계정에 다시 로그인")
        ~en:(Printf.sprintf "Sign in again to %s" whose.en)

let calm = Models_sentence.calm

let about_login { id; address; code; failed; _ } =
  match failed, id with
  | Some says, _ -> [ { Models_sentence.urgent = true; says } ]
  | None, None -> [ calm ~ko:"로그인을 여는 중입니다." ~en:"Opening the login." ]
  | None, Some _ -> (
      let page =
        match address with
        | None -> []
        | Some _ ->
            [
              calm ~ko:"브라우저에 로그인 페이지를 열었습니다. 거기서 로그인하세요."
                ~en:"The page to sign in on is open in your browser. Sign in there.";
            ]
      in
      match code, address with
      | Some code, _ ->
          page
          @ [
              calm ~ko:("그 페이지에 넣을 코드: " ^ code)
                ~en:("The code that page asks for: " ^ code);
              calm ~ko:"로그인을 마치기를 기다립니다. 여기에 적을 것은 없습니다."
                ~en:"Waiting until you have signed in. There is nothing to write here.";
            ]
      | None, Some _ ->
          page
          @ [
              calm ~ko:"로그인을 마치기를 기다립니다. 코드를 받으면 아래에 붙여 넣으세요."
                ~en:"Waiting until you have signed in. If you are given a code, paste it below.";
            ]
      | None, None ->
          [
            calm ~ko:"로그인을 마치기를 기다립니다." ~en:"Waiting until you have signed in.";
          ])

let about { way; into } =
  match way with
  | Key { attempt = Some _; _ } ->
      [ calm ~ko:"키를 바꾸는 중입니다." ~en:"Replacing the key." ]
  | Key { attempt = None; _ } ->
      let replaces =
        match into with
        | New _ -> []
        | Again _ ->
            [
              calm ~ko:"지금 쓰는 키를 이 키로 바꿉니다."
                ~en:"This key replaces the one the account uses now.";
            ]
      in
      replaces
      @ [
          calm ~ko:"MASC 서버가 파일에 보관합니다. 화면과 기록에는 남지 않습니다."
            ~en:"The MASC server keeps it in a file. It is not shown or logged.";
        ]
  | Command _ ->
      [
        calm
          ~ko:"MASC 서버가 도는 컴퓨터의 터미널에서 이 명령으로 로그인한 뒤 Enter를 누르세요."
          ~en:
            "Sign in with this command in a terminal on the computer MASC runs on, then press \
             Enter.";
      ]
  | Login login -> about_login login

let page { way; _ } =
  match way with
  | Key _ | Command _ -> Say.make ~ko:"키를 만드는 곳" ~en:"Keys are made at"
  | Login _ -> Say.make ~ko:"로그인 페이지" ~en:"Sign in at"

let field_hint { way; _ } =
  match way with
  | Key { attempt = None; _ } ->
      Some (Say.make ~ko:"키를 붙여 넣으세요" ~en:"Paste the key")
  | Login { failed = None; id = Some _; code = None; address = Some _; _ } ->
      Some (Say.make ~ko:"코드를 여기에 붙여 넣으세요" ~en:"Paste the code here")
  | Login { failed = None; id = Some _; code = None; address = None; _ } ->
      Some
        (Say.make ~ko:"아래에서 물으면 여기에 적으세요" ~en:"Write here what it asks for below")
  | Key { attempt = Some _; _ } | Command _ | Login { failed = Some _; _ }
  | Login { failed = None; id = None; _ }
  | Login { failed = None; id = Some _; code = Some _; _ } ->
      None
