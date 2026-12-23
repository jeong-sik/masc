open Masc_tui_core
open Masc_tui_protocol
open Wire_models

let title settings (check : Models_check.t) =
  let asks (what : Say.t) =
    Say.make ~ko:(what.ko ^ " 불러 보기") ~en:(Printf.sprintf "Does %s answer?" what.en)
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
            ~ko:(account.ko ^ " 계정의 키를 바꿨습니다.")
            ~en:(Printf.sprintf "Replaced the key of %s." account.en)
      | Some ({ kind = Client; _ }, _) | None ->
          Say.make
            ~ko:(account.ko ^ " 계정에 로그인했습니다.")
            ~en:(Printf.sprintf "Signed in to %s." account.en))

(* {1 What stands above the answers} *)

(* Whatever calls the new account now. *)
let called_by ~began ({ orders; jobs; seats } : Wire_models_answer.places) =
  let orders =
    match orders with
    | [] -> []
    | _ :: _ when began ->
        [
          Models_sentence.calm
            ~ko:"첫 순서를 만들었습니다. 모든 Keeper가 이 순서를 씁니다."
            ~en:"Made the first order with it. Every Keeper goes by that one.";
        ]
    | _ :: _ ->
        let names = Models_words.joined orders in
        [
          Models_sentence.calm
            ~ko:(names ^ " 순서가 이 계정도 씁니다.")
            ~en:
              (Printf.sprintf "Now called too by %s."
                 (String.concat ", " (List.map (Printf.sprintf "“%s”") orders)));
        ]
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
            ~ko:("이 계정도 쓰는 다른 곳: " ^ names.ko)
            ~en:(Printf.sprintf "Also called by %s." names.en);
        ]

let not_called settings check =
  match Models_check.follow_up settings check with
  | Nothing_left -> []
  | First_order when not (Models_edit.answers_everybody settings) ->
      [
        Models_sentence.calm
          ~ko:"아직 순서가 없습니다. Keeper가 이 계정을 쓰려면 먼저 순서를 만드세요."
          ~en:
            "There is no order yet. Make one first, so that your Keepers can use this \
             account.";
      ]
  | First_order ->
      [
        Models_sentence.urgent
          ~ko:"아직 순서가 없습니다. 이 계정으로 첫 순서를 만들면 Keeper가 답할 수 있습니다."
          ~en:
            "There is no order yet. Make the first one with this account, and your Keepers \
             can answer.";
      ]
  | Into_order _ ->
      [
        Models_sentence.urgent
          ~ko:"아직 이 계정을 부르는 순서가 없습니다. 순서에 넣어야 Keeper가 씁니다."
          ~en:"No order calls this account yet. Put it in one, and your Keepers use it.";
      ]

(* With no model to ask, its models are what the person looks at next. *)
let choose_its_model =
  Models_sentence.calm ~ko:"이 서버의 모델을 고르면 Keeper가 씁니다."
    ~en:"Choose a model of this server, and your Keepers use it."

let about settings (check : Models_check.t) =
  let uses =
    match check.since, check.lines with
    | Connected _, [] -> [ choose_its_model ]
    | Connected { places; began; _ }, _ :: _ ->
        called_by ~began places @ not_called settings check
    | (Asked_for | Got_into), [] ->
        [
          Models_sentence.calm ~ko:"불러 볼 모델이 아직 없습니다."
            ~en:"There is no model to ask yet.";
        ]
    | (Asked_for | Got_into), _ :: _ -> []
  in
  let went =
    match check.progress with
    | Broken { why; may_be_asked } ->
        let came =
          if may_be_asked then
            Say.make ~ko:"답을 끝까지 받지 못했습니다." ~en:"Not every answer came."
          else Say.make ~ko:"물어보지 못했습니다." ~en:"Nothing was asked."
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
            ~ko:(Printf.sprintf "답한 모델은 %s 입니다." model)
            ~en:(Printf.sprintf "The model that answered is %s." model);
        ]
    | Some _ | None -> []
  in
  {
    tone = Ready;
    short =
      Say.make ~ko:(took ^ "초 만에 답했습니다") ~en:(Printf.sprintf "answered in %s s" took);
    more;
  }

let sign_in_again =
  Say.make ~ko:"로그인이 풀렸습니다. 다시 로그인하세요."
    ~en:"It is no longer signed in. Sign in again."

(* A client that goes by a key, or by a variable, was never signed in. *)
let turned_away settings name =
  let credential (service, account) = Models_standing.credential service account in
  match Option.map credential (Models_words.account_named settings name) with
  | Some New_login -> sign_in_again
  | Some (New_key | Its_environment) | None ->
      Say.make ~ko:"이 계정이 거절됐습니다." ~en:"This account was refused."

let is_of_a_client settings name =
  match Models_words.account_named settings name with
  | Some ({ kind = Client; _ }, _) -> true
  | Some ({ kind = Api; _ }, _) | None -> false

let silent settings (spec : spec) ~account ~message ~detail why =
  let no_answer = Say.make ~ko:"답이 없습니다" ~en:"no answer" in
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
           ~en:(Printf.sprintf "%s is not on this computer. Install it first." service))
  | Signed_out -> because [ turned_away settings account ]
  (* A client refuses the model when nobody is signed in to it. A server that takes
     the key means what it says. *)
  | Not_allowed when is_of_a_client settings account ->
      because [ turned_away settings account ]
  | Not_allowed ->
      because
        (tell ~ko:"이 계정으로는 이 모델을 부를 권한이 없습니다."
           ~en:"This account has no right to call this model."
        @ [ Say.literal message ])
  | Key_refused ->
      because
        (tell ~ko:"서버가 키를 받아 주지 않습니다. 키를 바꾸세요."
           ~en:"The server does not accept the key. Replace it.")
  | Used_up ->
      because ~tone:Resting
        ~short:(Say.make ~ko:"한도를 다 썼습니다" ~en:"used up")
        (tell ~ko:"연결은 됐습니다. 지금은 한도를 다 썼습니다."
           ~en:"It is connected. Its allowance is used up right now.")
  | No_such_model ->
      because
        (tell ~ko:"이 계정으로는 이 모델을 부를 수 없습니다."
           ~en:"This account cannot call this model.")
  | Unreachable ->
      because (tell ~ko:"서버에 닿지 못했습니다." ~en:"Its server could not be reached.")
  | Timed_out ->
      because ~tone:Resting
        (tell ~ko:"2분 안에 답하지 않았습니다. 다른 답을 만드는 중일 수 있습니다."
           ~en:"It did not answer within 2 minutes. It may be busy with another answer.")
  | Tools_unused ->
      because
        ~short:(Say.make ~ko:"도구를 못 썼습니다" ~en:"used no tool")
        (tell
           ~ko:"답은 왔는데 도구를 쓰지 못했습니다. 이 모델은 Keeper가 쓰기 어렵습니다."
           ~en:"It answered but could not use a tool. A Keeper will have trouble with it.")
  | Not_started ->
      because ~tone:Off
        ~short:(Say.make ~ko:"묻지 못했습니다" ~en:"not asked")
        (tell ~ko:"물어보지 못했습니다. 다시 눌러 주세요." ~en:"It was not asked. Try again.")
  | Unnamed -> because (List.map Say.literal (message :: Option.to_list detail))

let line settings (check : Models_check.t) ({ spec; outcome } : Models_check.line) =
  match outcome, check.progress with
  | Some (Answered { model; seconds; _ }), _ -> answered ~asked:spec.model model seconds
  | Some (Silent { account; why; message; detail }), _ ->
      silent settings spec ~account ~message ~detail why
  | Some (Cannot_be_asked refusals), _ ->
      {
        tone = Needs_person;
        short = Say.make ~ko:"부를 수 없습니다" ~en:"cannot be called";
        more = List.map (Models_refusal.refusal settings) refusals;
      }
  | Some (Unread problem), _ ->
      {
        tone = Off;
        short = Say.make ~ko:"읽지 못했습니다" ~en:"not read";
        more =
          [
            Say.make ~ko:"온 답을 읽지 못했습니다." ~en:"What came for it could not be read.";
            Say.literal problem;
          ];
      }
  | None, Asking ->
      { tone = Off; short = Say.make ~ko:"묻는 중입니다" ~en:"asking"; more = [] }
  | None, Broken { may_be_asked = false; _ } ->
      silent settings spec ~account:"" ~message:"" ~detail:None Not_started
  | None, (Over | Broken { may_be_asked = true; _ }) ->
      {
        tone = Off;
        short = Say.make ~ko:"답을 받지 못했습니다" ~en:"no answer arrived";
        more =
          [
            Say.make ~ko:"이미 물었을 수 있습니다." ~en:"The model may have been asked already.";
          ];
      }

let who settings ({ spec; _ } as line : Models_check.line) =
  match Models_check.account_of line with
  | Some name -> Models_words.account_of settings name
  | None -> Say.literal (Models_words.service settings spec.service)
