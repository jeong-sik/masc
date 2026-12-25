open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Models_sentence

let on_no_order =
  urgent ~ko:"아직 모델이 지정되지 않았습니다." ~en:"No model has been assigned yet."

(* Why nobody answers, and what changes that: time, where a provider said when,
   or else a person. *)
let stuck ~clock (keeper : keeper) ~passed =
  let nobody =
    Say.make ~ko:"지금은 응답할 수 있는 계정이 없습니다." ~en:"No account can respond right now."
  in
  let then_ =
    match keeper.resumes_at, passed with
    | Some at, _ -> [ Models_standing.back ~clock at ]
    | None, _ :: _ ->
        [
          Say.make ~ko:"아래 항목을 해결해야 다시 응답합니다."
            ~en:"Resolve the issues below to resume responses.";
        ]
    | None, [] -> []
  in
  { urgent = true; says = Say.concat ~sep:" " (nobody :: then_) }

(* Who is called when the next call fails: the same model on another account,
   then another model. *)
let fallback settings ~own (keeper : keeper) (next : keeper_position) =
  let named ({ order; step; _ } : keeper_position) =
    let told (it : step) =
      let model = Models_words.model it.spec and number = step + 1 in
      if String.equal next.order order then
        Say.make
          ~ko:(Printf.sprintf "%d번 %s 모델" number model.ko)
          ~en:(Printf.sprintf "number %d, %s" number model.en)
      else if String.equal own order then
        (* The turn is with the spare order, and comes back to an account of its own
           that did not answer last time. *)
        Say.make
          ~ko:(Printf.sprintf "「%s」 순서의 %d번 %s 모델" order number model.ko)
          ~en:(Printf.sprintf "number %d of “%s”, %s" number order model.en)
      else
        Say.make
          ~ko:(Printf.sprintf "예비 순서 「%s」" order)
          ~en:(Printf.sprintf "the spare order “%s”" order)
    in
    Option.map told (Models_edit.step_at settings (In_order order) step)
  in
  let { same_model; later } : Models_walk.behind =
    Models_walk.behind next keeper.next_after
  in
  match same_model, Option.bind later named with
  | false, None -> []
  | true, None ->
      [
        calm ~ko:"실패하면 같은 모델을 다른 계정으로 호출합니다."
          ~en:"If that fails, the same model is called on another account.";
      ]
  | true, Some later ->
      [
        calm
          ~ko:
            (Printf.sprintf "실패하면 같은 모델을 다른 계정으로 호출하고, 그다음은 %s입니다."
               later.ko)
          ~en:
            (Printf.sprintf
               "If that fails, the same model is called on another account, then %s." later.en);
      ]
  | false, Some later ->
      [
        calm
          ~ko:(Printf.sprintf "실패하면 다음은 %s입니다." later.ko)
          ~en:(Printf.sprintf "If that fails, next is %s." later.en);
      ]

(* The sentence before it names the next step. *)
let then_spare settings ~own keeper next =
  match Models_walk.last_resort settings ~own keeper next with
  | None -> []
  | Some { spare; answers = true } ->
      [
        calm
          ~ko:(Printf.sprintf "모두 실패하면 예비 순서 「%s」로 넘어갑니다." spare)
          ~en:(Printf.sprintf "If all of them fail, falls back to spare order “%s”." spare);
      ]
  | Some { spare; answers = false } ->
      [
        calm
          ~ko:
            (Printf.sprintf
               "모두 실패하면 예비 순서 「%s」로 넘어가지만, 지금은 거기서도 응답할 수 없습니다."
               spare)
          ~en:
            (Printf.sprintf
               "If all of them fail, falls back to spare order “%s”, which cannot respond now \
                either."
               spare);
      ]

let answer settings ~own keeper
    ({ order; step; account; runtime_id } as next : keeper_position) =
  let here = Models_edit.step_at settings (In_order order) step in
  let model =
    match here with
    | Some (step : step) -> Models_words.model step.spec
    | None -> Say.make ~ko:"삭제된 모델" ~en:"a removed model"
  in
  let service =
    Option.fold ~none:""
      ~some:(fun (step : step) -> Models_words.service settings step.spec.service)
      here
  in
  let account = Models_words.account settings account in
  let called =
    if Models_standing.is_unsure here ~runtime_id then
      calm
        ~ko:
          (Printf.sprintf "다음 턴은 %s 모델을 다시 시도합니다. %s 「%s」 계정을 사용합니다."
             model.ko service account)
        ~en:
          (Printf.sprintf "The next turn retries %s on %s account “%s”." model.en
             service account)
    else
      calm
        ~ko:
          (Printf.sprintf "다음 턴은 %s 모델이 응답합니다. %s 「%s」 계정을 사용합니다."
             model.ko service account)
        ~en:
          (Printf.sprintf "The next turn will use %s on %s account “%s”." model.en
             service account)
  in
  (called :: fallback settings ~own keeper next) @ then_spare settings ~own keeper next

let may_not_answer settings keeper =
  match Models_walk.outlook settings keeper with
  | Answers | Stuck -> []
  | Retried ->
      [
        urgent ~ko:"직전에 응답하지 못한 계정만 남아 응답이 오지 않을 수 있습니다."
          ~en:
            "Only accounts that failed last time remain, so responses may fail.";
      ]

let passed_over ~clock settings ~own (keeper : keeper) =
  let named (skip : skip) =
    Models_standing.named ~clock settings (skip.account, skip.standing)
  in
  let model ({ order; index; step; _ } : Models_walk.place) =
    let model = Models_words.model step.spec and number = index + 1 in
    if String.equal own order then
      Say.make
        ~ko:(Printf.sprintf "%d번 %s" number model.ko)
        ~en:(Printf.sprintf "Number %d, %s" number model.en)
    else
      Say.make
        ~ko:(Printf.sprintf "「%s」 %d번 %s" order number model.ko)
        ~en:(Printf.sprintf "Number %d of “%s”, %s" number order model.en)
  in
  (* One that is called last is not passed over for good. *)
  let does skips =
    let is_called_later ({ order; step; account; _ } : skip) =
      List.exists
        (fun (p : keeper_position) ->
          String.equal p.order order && Int.equal p.step step && String.equal p.account account)
        keeper.next_after
    in
    match List.partition is_called_later skips with
    | [], _ -> Say.make ~ko:"건너뜁니다" ~en:"passed over"
    | _ :: _, [] -> Say.make ~ko:"뒤로 미룹니다" ~en:"put off"
    | _ :: _, _ :: _ -> Say.make ~ko:"건너뛰거나 뒤로 미룹니다" ~en:"passed over or put off"
  in
  let says (at, (passed : Models_walk.passed)) =
    let { ko; en } : Say.t = model at in
    match passed with
    | Misfit ->
        calm
          ~ko:(Printf.sprintf "%s 모델은 설정이 맞지 않아 건너뜁니다." ko)
          ~en:(Printf.sprintf "%s is skipped due to invalid configuration." en)
    | Too_small ->
        calm
          ~ko:(Printf.sprintf "%s 모델은 컨텍스트가 좁아 건너뜁니다." ko)
          ~en:(Printf.sprintf "%s is skipped because its context is too small." en)
    | Nobody ->
        calm
          ~ko:(Printf.sprintf "%s 모델은 호출할 계정이 없어 건너뜁니다." ko)
          ~en:(Printf.sprintf "%s is skipped because no account is available." en)
    | Accounts skips ->
        let accounts = Say.concat ~sep:", " (List.map named skips) and does = does skips in
        if Models_walk.is_next keeper at then
          calm
            ~ko:(Printf.sprintf "이 모델의 다른 계정은 %s: %s." does.ko accounts.ko)
            ~en:
              (Printf.sprintf "Other accounts of this model are %s: %s." does.en accounts.en)
        else
          calm
            ~ko:(Printf.sprintf "%s 모델은 %s: %s." ko does.ko accounts.ko)
            ~en:(Printf.sprintf "%s is %s: %s." en does.en accounts.en)
  in
  List.map says (Models_walk.passed ~clock settings ~own keeper)

let from_spare ~own (keeper : keeper) =
  match keeper.next with
  | Some { order; _ } when not (String.equal own order) ->
      [
        urgent
          ~ko:
            (Printf.sprintf
               "「%s」 순서에 바로 응답할 계정이 없어 예비 순서 「%s」 차례입니다." own order)
          ~en:
            (Printf.sprintf
               "No account in “%s” is ready, so spare order “%s” is active."
               own order);
      ]
  | Some _ | None -> []

let last ~clock (keeper : keeper) =
  match keeper.last_answered with
  | None -> []
  | Some { runtime_id; model; effort; at } -> (
      let at = Models_words.at clock at in
      match model with
      | Some model ->
          let model = String.concat " " (model :: Option.to_list effort) in
          [
            calm
              ~ko:(Printf.sprintf "마지막 응답: %s, %s." at.ko model)
              ~en:(Printf.sprintf "Last response: %s, %s." at.en model);
          ]
      | None ->
          [
            calm
              ~ko:(Printf.sprintf "마지막 응답: %s, %s (현재 설정에 없음)." at.ko runtime_id)
              ~en:
                (Printf.sprintf "Last response: %s, %s (no longer in settings)." at.en
                   runtime_id);
          ])

let halted : Models_rows.halt -> Models_sentence.t = function
  | Not_read_yet ->
      urgent ~ko:"서버가 설정 파일을 아직 불러오지 않아 응답하지 않습니다."
        ~en:"Cannot respond: the server has not loaded the settings file yet."
  | Not_accepted _ ->
      urgent ~ko:"서버가 이 설정을 적용하지 못해 응답하지 않습니다."
        ~en:"Cannot respond: the server rejected these settings."

let keeper ~clock settings (keeper : keeper) =
  let now =
    match Models_rows.halt settings, keeper.order with
    | Some halt, _ -> [ halted halt ]
    | None, None -> [ on_no_order ]
    | None, Some own ->
        let passed = passed_over ~clock settings ~own keeper in
        let next =
          match keeper.next with
          | None -> [ stuck ~clock keeper ~passed ]
          | Some next ->
              List.concat
                [
                  from_spare ~own keeper;
                  may_not_answer settings keeper;
                  answer settings ~own keeper next;
                ]
        in
        next @ passed
  in
  now @ last ~clock keeper
