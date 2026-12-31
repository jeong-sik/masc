open Masc_tui_core
open Masc_tui_protocol
open Wire_models

let title settings (check : Models_check.t) =
  let asks (what : Say.t) =
    Say.make ~ko:(what.ko ^ " 연결 테스트") ~en:(Printf.sprintf "Test %s" what.en)
  in
  match check.about, check.since with
  | Order name, _ -> asks (Models_words.owner (In_order name))
  | Step { was; _ }, _ -> asks (Models_words.model was)
  | Account name, Asked_for -> asks (Models_words.account_of settings name)
  | Account name, Connected _ ->
      let label =
        Option.fold ~none:name
          ~some:(fun ((service : service), _) -> service.label)
          (Models_words.account_named settings name)
      in
      Models_says.connected label
  | Account name, Got_into -> (
      let account = Models_words.account_of settings name in
      match Models_words.account_named settings name with
      | Some ({ kind = Api; _ }, _) ->
          Say.make
            ~ko:(account.ko ^ " 계정의 API 키를 교체했습니다.")
            ~en:(Printf.sprintf "Replaced the API key for %s." account.en)
      | Some ({ kind = Client; _ }, _) | None ->
          Say.make
            ~ko:(account.ko ^ " 계정에 로그인했습니다.")
            ~en:(Printf.sprintf "Signed in to %s." account.en))

(* {1 What stands above the answers} *)

let step_added (settings : Wire_models.t) account ~(put : Models_save.put) orders =
  match put, orders with
  | At_the_end_of name, [ _ ] ->
      let calls (step : step) =
        List.exists (fun (c : call) -> String.equal c.account account) step.calls
      in
      let steps =
        List.concat_map
          (fun (o : order) -> if String.equal o.name name then o.steps else [])
          settings.orders
      in
      let numbers = List.mapi (fun index step -> (index + 1, calls step)) steps in
      List.fold_left
        (fun last (number, is_it) -> if is_it && number > 1 then Some number else last)
        None numbers
  | (Began | At_the_end_of _ | Nowhere), _ -> None

(* When it is called among the accounts of its service. *)
let rank settings name =
  match Models_words.account_named settings name with
  | None | Some (_, { place = None; _ }) -> []
  | Some (service, { place = Some place; _ }) -> (
      let is_before (a : account) =
        a.enabled
        &&
        match a.place, service.start with
        | None, (First | By_keeper) -> false
        | Some other, First -> other < place
        | Some other, By_keeper -> other <> place
      in
      let says ~ko ~en = [ Models_sentence.calm ~ko ~en ] in
      match service.start with
      | (First | By_keeper) when not (List.exists is_before service.accounts) -> []
      | By_keeper ->
          [ { Models_sentence.urgent = false; says = Models_words.spread_over_accounts } ]
      | First when place = 1 ->
          says
            ~ko:(service.label ^ "의 2번 계정입니다. 1번 계정이 응답하지 못하면 사용합니다.")
            ~en:
              (Printf.sprintf
                 "Account 2 of %s; used when account 1 cannot respond." service.label)
      | First ->
          says
            ~ko:
              (Printf.sprintf "%s의 %d번 계정입니다. 앞의 계정이 모두 응답하지 못하면 사용합니다."
                 service.label (place + 1))
            ~en:
              (Printf.sprintf
                 "Account %d of %s; used when all earlier accounts fail to respond."
                 (place + 1) service.label))

(* Whatever calls the new account now. *)
let called_by settings account ~put ({ orders; jobs; seats } : Wire_models_answer.places) =
  let orders =
    match orders, (put : Models_save.put) with
    | [], _ -> []
    | _ :: _, Began ->
        [
          Models_sentence.calm
            ~ko:"첫 순서를 만들었습니다. 모든 Keeper가 이 순서를 사용합니다."
            ~en:"Created the first order. Every Keeper uses this order.";
        ]
    | (_ :: _ as orders), (At_the_end_of _ | Nowhere) ->
        let ko = Models_words.joined orders
        and en = String.concat ", " (List.map (Printf.sprintf "“%s”") orders) in
        (match step_added settings account ~put orders with
         | None ->
             Models_sentence.calm ~ko:(ko ^ " 순서가 이 계정도 사용합니다.")
               ~en:(Printf.sprintf "Now also used by %s." en)
         | Some number ->
             Models_sentence.calm
               ~ko:(Printf.sprintf "%s 순서의 %d번입니다. 앞 모델이 실패할 때 호출합니다." ko number)
               ~en:
                 (Printf.sprintf
                    "Step %d in %s; called when earlier models fail."
                    number en))
        :: rank settings account
  in
  let others =
    Wire_models_answer.owners { orders = []; jobs; seats } |> List.map Models_words.owner
  in
  match others with
  | [] -> orders
  | _ :: _ ->
      let names = Say.concat ~sep:", " others in
      orders
      @ [
          Models_sentence.calm
            ~ko:("이 계정을 사용하는 다른 곳: " ^ names.ko)
            ~en:(Printf.sprintf "Also used by %s." names.en);
        ]

let not_called settings check =
  match Models_check.follow_up settings check with
  | Nothing_left -> []
  | Into_order _ ->
      [
        Models_sentence.urgent
          ~ko:"아직 이 계정을 호출하는 순서가 없습니다. 순서에 추가해야 Keeper가 사용합니다."
          ~en:"No order uses this account yet. Add it to an order for Keepers to use it.";
      ]

(* With no model to ask, its models are what the person looks at next. *)
let choose_its_model =
  Models_sentence.calm ~ko:"이 서버의 모델을 선택하면 Keeper가 사용합니다."
    ~en:"Select a model on this server for Keepers to use it."

let about settings (check : Models_check.t) =
  let uses =
    match check.since, check.lines with
    | Connected _, [] -> [ choose_its_model ]
    | Connected { places; put; _ }, _ :: _ ->
        let called =
          match check.about with
          | Account account -> called_by settings account ~put places
          | Order _ | Step _ -> []
        in
        called @ not_called settings check
    | (Asked_for | Got_into), [] ->
        [
          Models_sentence.calm ~ko:"테스트할 모델이 아직 없습니다."
            ~en:"There is no model to test yet.";
        ]
    | (Asked_for | Got_into), _ :: _ -> []
  in
  let went =
    match check.progress with
    | Broken { why; may_be_asked } ->
        let came =
          if may_be_asked then
            Say.make ~ko:"응답을 끝까지 받지 못했습니다." ~en:"Did not receive all responses."
          else Say.make ~ko:"요청을 보내지 못했습니다." ~en:"No request was sent."
        in
        [ { Models_sentence.urgent = true; says = Say.concat ~sep:" " [ came; why ] } ]
    | Asking | Over -> []
  in
  uses @ went

(* {1 What came of one of them} *)

type verdict = { tone : Models_standing.tone; short : Say.t; more : Say.t list }

let answered ~asked model seconds =
  let took = Printf.sprintf "%.1f" seconds in
  let more =
    match model with
    | Some model when not (String.equal model asked) ->
        [
          Say.make
            ~ko:(Printf.sprintf "응답한 모델은 %s입니다." model)
            ~en:(Printf.sprintf "Responding model: %s." model);
        ]
    | Some _ | None -> []
  in
  {
    tone = Ready;
    short =
      Say.make ~ko:(took ^ "초 만에 응답했습니다") ~en:(Printf.sprintf "responded in %s s" took);
    more;
  }

let sign_in_again =
  Say.make ~ko:"로그인이 만료되었습니다. 다시 로그인하세요."
    ~en:"Sign-in has expired. Sign in again."

(* A client that goes by a key, or by a variable, was never signed in. *)
let turned_away settings name =
  let credential (service, account) = Models_standing.credential service account in
  match Option.map credential (Models_words.account_named settings name) with
  | Some New_login -> sign_in_again
  | Some (New_key | Its_environment) | None ->
      Say.make ~ko:"이 계정의 인증이 거절되었습니다." ~en:"Authentication for this account was rejected."

let is_of_a_client settings name =
  match Models_words.account_named settings name with
  | Some ({ kind = Client; _ }, _) -> true
  | Some ({ kind = Api; _ }, _) | None -> false

let silent settings (spec : spec) ~account ~message ~detail why =
  let no_answer = Say.make ~ko:"응답 없음" ~en:"no response" in
  let because ?(tone = Models_standing.Needs_person) ?(short = no_answer) more =
    { tone; short; more }
  in
  let tell ~ko ~en = [ Say.make ~ko ~en ] in
  match (why : Wire_model_check.silence) with
  | Client_missing ->
      let service = Models_words.service settings spec.service in
      because
        (tell
           ~ko:(Printf.sprintf "이 컴퓨터에 %s 프로그램이 없습니다. 먼저 설치하세요." service)
           ~en:(Printf.sprintf "%s is not installed on this machine. Install it first." service))
  | Signed_out -> because [ turned_away settings account ]
  (* A client refuses the model when nobody is signed in to it. A server that takes
     the key means what it says. *)
  | Not_allowed when is_of_a_client settings account ->
      because [ turned_away settings account ]
  | Not_allowed ->
      because
        (tell ~ko:"이 계정으로는 이 모델을 호출할 권한이 없습니다."
           ~en:"This account does not have permission to call this model."
        @ [ Say.literal message ])
  | Key_refused ->
      because
        (tell ~ko:"제공자가 API 키를 거절했습니다. 키를 교체하세요."
           ~en:"The provider rejected the API key. Replace it.")
  | Used_up ->
      because ~tone:Resting
        ~short:(Say.make ~ko:"사용량 한도 도달" ~en:"usage limit reached")
        (tell ~ko:"연결은 정상입니다. 현재 사용량 한도에 도달했습니다."
           ~en:"Connected, but the usage limit is currently reached.")
  | No_such_model ->
      because
        (tell ~ko:"이 계정으로는 이 모델을 호출할 수 없습니다."
           ~en:"This account cannot call this model.")
  | Unreachable ->
      because (tell ~ko:"서버에 연결할 수 없습니다." ~en:"Could not reach the server.")
  | Timed_out ->
      because ~tone:Resting
        (tell ~ko:"2분 내에 응답하지 않았습니다. 다른 요청을 처리 중일 수 있습니다."
           ~en:"Did not respond within 2 minutes. It may be busy with another request.")
  | Tools_unused ->
      because
        ~short:(Say.make ~ko:"도구 호출 실패" ~en:"tool call failed")
        (tell
           ~ko:"응답은 왔지만 도구를 호출하지 못했습니다. Keeper 용도로 사용하기 어렵습니다."
           ~en:"Responded, but failed to call tools. Not suitable for Keepers.")
  | Not_started ->
      because ~tone:Off
        ~short:(Say.make ~ko:"미실행" ~en:"not sent")
        (tell ~ko:"요청을 보내지 못했습니다. 다시 시도해 주세요." ~en:"Request was not sent. Try again.")
  | Unnamed -> because (List.map Say.literal (message :: Option.to_list detail))

let line settings (check : Models_check.t) ({ spec; outcome; _ } : Models_check.line) =
  match outcome, check.progress with
  | Some (Answered { model; seconds; _ }), _ -> answered ~asked:spec.model model seconds
  | Some (Silent { account; why; message; detail }), _ ->
      silent settings spec ~account ~message ~detail why
  | Some (Cannot_be_asked refusals), _ ->
      {
        tone = Needs_person;
        short = Say.make ~ko:"호출할 수 없습니다" ~en:"cannot be called";
        more = List.map (Models_refusal.refusal settings) refusals;
      }
  | Some (Unread problem), _ ->
      {
        tone = Off;
        short = Say.make ~ko:"응답 파싱 실패" ~en:"unreadable response";
        more =
          [
            Say.make ~ko:"응답을 읽지 못했습니다." ~en:"Could not parse the response.";
            Say.literal problem;
          ];
      }
  | None, Asking ->
      { tone = Off; short = Say.make ~ko:"확인 중입니다" ~en:"checking"; more = [] }
  | None, Broken { may_be_asked = false; _ } ->
      silent settings spec ~account:"" ~message:"" ~detail:None Not_started
  | None, (Over | Broken { may_be_asked = true; _ }) ->
      {
        tone = Off;
        short = Say.make ~ko:"응답을 받지 못했습니다" ~en:"no response received";
        more =
          [
            Say.make ~ko:"요청이 이미 전송되었을 수 있습니다."
              ~en:"The request may already have been sent.";
          ];
      }

let who settings ({ spec; _ } as line : Models_check.line) =
  match Models_check.account_of line with
  | Some name -> Models_words.account_of settings name
  | None -> Say.literal (Models_words.service settings spec.service)
