open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Models_sentence

let plural count one many = if count = 1 then one else many

let is_answered_later (order : order) =
  match order.answers_now with
  | Some { step; runtime_id; _ } when step > 0 ->
      not (Models_standing.is_unsure ~runtime_id (List.nth_opt order.steps step))
  | Some _ | None -> false

let everybody (settings : Wire_models.t) =
  (* The server says nothing of who answers the others. *)
  let on_order = List.filter (fun (k : keeper) -> Option.is_some k.order) settings.keepers in
  let counted is_one = List.length (List.filter is_one on_order) in
  let count = List.length on_order in
  let without_order = List.length settings.keepers - count in
  let stuck = counted (fun (k : keeper) -> Option.is_none k.next) in
  let unsure = counted (Models_walk.may_go_unanswered settings) in
  let passed_on =
    List.length
      (List.filter
         (fun (o : order) ->
           is_answered_later o && Models_rows.walkers settings o.name <> [])
         settings.orders)
  in
  let logins =
    List.length
      (List.filter
         (fun (a : account) -> Models_standing.needs_login ~enabled:a.enabled a.standing)
         (List.concat_map (fun (s : service) -> s.accounts) settings.services))
  in
  (* Of the steps that are called: not those of an order nobody uses or of a job
     that is off. *)
  let refused =
    List.concat
      [
        List.concat_map (fun (o : order) -> o.steps) (Models_rows.orders settings).used;
        List.concat_map
          (fun (j : job) -> if j.enabled then Models_edit.own_steps j else [])
          settings.jobs;
        List.filter_map (fun (m : media) -> m.step) settings.media;
      ]
    |> List.filter (fun (s : step) -> Option.is_some s.refusal)
    |> List.length
  in
  let keepers = plural count "Keeper" "Keepers" in
  let { ko = lead; en = tail } : Say.t =
    if without_order = 0 then Say.literal "" else Say.make ~ko:"순서를 쓰는 " ~en:" on an order"
  in
  let unknown =
    if without_order = 0 then []
    else
      [
        urgent
          ~ko:
            (Printf.sprintf "Keeper %d명은 순서를 쓰지 않아 누가 답하는지 여기서는 알 수 없습니다."
               without_order)
          ~en:
            (plural without_order
               "1 Keeper is on no order, so who answers it cannot be told here."
               (Printf.sprintf
                  "%d Keepers are on no order, so who answers them cannot be told here."
                  without_order));
      ]
  in
  let all =
    if count = 0 || stuck > 0 || unsure > 0 then []
    else
      [
        calm
          ~ko:
            (if count = 1 then lead ^ "Keeper가 답할 수 있습니다."
             else Printf.sprintf "%sKeeper %d명 모두 답할 수 있습니다." lead count)
          ~en:
            (if count = 1 then Printf.sprintf "Your Keeper%s can answer." tail
             else Printf.sprintf "All %d Keepers%s can answer." count tail);
      ]
  in
  let cannot =
    if stuck = 0 then []
    else
      [
        urgent
          ~ko:
            (Printf.sprintf "%sKeeper %d명 가운데 %d명은 지금 답할 수 없습니다." lead count stuck)
          ~en:
            (Printf.sprintf "%d of %d %s%s cannot answer right now." stuck count keepers tail);
      ]
  in
  let may_not =
    if unsure = 0 then []
    else
      [
        urgent
          ~ko:
            (Printf.sprintf
               "%sKeeper %d명 가운데 %d명은 지난번에 답하지 못한 계정만 남아 답이 안 올 수 있습니다."
               lead count unsure)
          ~en:
            (Printf.sprintf
               "Only accounts that did not answer last time are left for %d of %d %s%s, so \
                there may be no answer."
               unsure count keepers tail);
      ]
  in
  let later =
    if passed_on = 0 then []
    else
      [
        calm
          ~ko:
            (Printf.sprintf "순서 %d개는 앞 모델이 답하지 못해 다음 모델이 답합니다." passed_on)
          ~en:
            (Printf.sprintf "In %d %s the first model cannot answer, so a later one does."
               passed_on
               (plural passed_on "order" "orders"));
      ]
  in
  let login =
    if logins = 0 then []
    else
      [
        urgent
          ~ko:(Printf.sprintf "계정 %d개에 다시 로그인하세요." logins)
          ~en:
            (Printf.sprintf "Sign in again to %d %s." logins
               (plural logins "account" "accounts"));
      ]
  in
  let to_change =
    if refused = 0 then []
    else
      [
        urgent
          ~ko:(Printf.sprintf "모델 %d개는 설정이 맞지 않습니다. 바꾸세요." refused)
          ~en:
            (plural refused "The settings of 1 model do not fit. Change it."
               (Printf.sprintf "The settings of %d models do not fit. Change them." refused));
      ]
  in
  List.concat [ unknown; all; cannot; may_not; later; login; to_change ]

let stuck ~clock settings (order : order) =
  match order.answers_now, order.steps with
  | Some _, _ | None, [] -> None
  | None, (_ :: _ as steps) ->
      let nobody =
        Say.make ~ko:"지금은 이 순서로 답할 수 없습니다."
          ~en:"Nothing in this order can answer right now."
      in
      let then_ =
        match order.resumes_at with
        | Some at -> Models_standing.back ~clock at
        | None ->
            List.find_map
              (fun (step : step) ->
                match step.refusal, Models_standing.step ~clock settings step with
                | Some _, _ ->
                    Some
                      (Say.make ~ko:"설정이 맞지 않는 모델을 바꾸세요."
                         ~en:"Change the model whose settings do not fit.")
                | None, (Needs_person, words :: _) ->
                    Some (Say.make ~ko:(words.ko ^ ".") ~en:(words.en ^ "."))
                | None, (Needs_person, []) | None, ((Ready | Resting | Off), _) -> None)
              steps
            |> Option.value
                 ~default:
                   (Say.make ~ko:"계정을 손봐야 다시 답합니다." ~en:"Its accounts need you first.")
      in
      Some (Say.concat ~sep:" " [ nobody; then_ ])

let left_out ~clock (settings : Wire_models.t) (job : job) =
  let is_default (o : order) =
    Option.equal String.equal settings.default_order (Some o.name)
  in
  let answers (o : order) = Option.is_some o.answers_now in
  match job.steps, job.answers_now with
  | Followed _, None when List.exists (fun o -> is_default o && answers o) settings.orders ->
      let nobody =
        Say.make ~ko:"지금은 이 순서에 이 작업을 할 수 있는 계정이 없습니다."
          ~en:"No account of that order can do this job right now."
      in
      let then_ =
        match job.resumes_at with
        | Some at -> Models_standing.back ~clock at
        | None -> Say.make ~ko:"이 작업에 쓸 모델을 고르세요." ~en:"Choose a model for it."
      in
      Some (Say.concat ~sep:" " [ nobody; then_ ])
  | (Followed _ | Own _ | No_steps), (None | Some _) -> None

let not_running (settings : Wire_models.t) =
  match settings.default_order with
  | Some _ ->
      Say.make ~ko:"답 길이를 정하지 않아 돌지 않습니다."
        ~en:"It does not run until its answer length is set."
  | None ->
      Say.make ~ko:"부를 모델이 없어 돌지 않습니다."
        ~en:"It does not run until it has a model."

let cut_off (settings : Wire_models.t) =
  let is_left (o : order) =
    Models_rows.walkers settings o.name <> [] && Models_walk.is_cut_off settings o
  in
  match List.filter is_left settings.orders with
  | [] -> None
  | _ :: _ as left ->
      let quoted mark = String.concat ", " (List.map (fun (o : order) -> mark o.name) left) in
      Some
        (Say.make
           ~ko:
             (quoted (Printf.sprintf "「%s」")
             ^ " 순서는 여기로 넘어오지 못합니다. 이 순서의 컨텍스트가 더 좁습니다.")
           ~en:
             (quoted (Printf.sprintf "“%s”")
             ^ " cannot go on to this order, which takes less context."))
