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

let halted settings =
  match Models_rows.halt settings with
  | None -> []
  | Some Not_read_yet ->
      [
        urgent
          ~ko:"설정 파일은 괜찮은데 서버가 아직 읽지 않아서 Keeper가 답하지 않습니다."
          ~en:
            "The settings file is fine, but the server has not read it yet, so no Keeper \
             answers.";
      ]
  | Some (Not_accepted why) ->
      [
        urgent ~ko:"서버가 이 설정을 받지 않아서 Keeper가 답하지 않습니다."
          ~en:"The server refuses these settings, so no Keeper answers.";
        { urgent = true; says = Say.literal why };
      ]

let everybody (settings : Wire_models.t) =
  let on_order = List.filter (fun (k : keeper) -> Option.is_some k.order) settings.keepers in
  let counted is_one = List.length (List.filter is_one on_order) in
  let count = List.length on_order in
  let apart which = List.length (Models_rows.without_order settings which) in
  let outside = apart Outside_orders in
  (* Before the first order nobody has a model, and the list says that there is
     none. *)
  let without_model = if settings.orders = [] then 0 else apart No_model in
  let comes_to which = counted (fun k -> Models_walk.outlook settings k = which) in
  let stuck = comes_to Stuck and unsure = comes_to Retried and beyond = comes_to Outside in
  let passed_on =
    List.length
      (List.filter
         (fun (o : order) ->
           is_answered_later o && Models_rows.is_awaited settings o.name)
         settings.orders)
  in
  let wanting ~is_it (help : Models_standing.help) =
    let wants (s : service) (a : account) =
      if Models_standing.wants s a = Some help && is_it a then
        Some (Models_words.account_of settings a.name)
      else None
    in
    List.concat_map (fun (s : service) -> List.filter_map (wants s) s.accounts) settings.services
  in
  (* Of the steps that are called: not those of an order nobody uses or of a job
     that is off. *)
  let misfits =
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
    if count = List.length settings.keepers then Say.literal ""
    else Say.make ~ko:"순서를 쓰는 " ~en:" on an order"
  in
  let runs = Option.is_none (Models_rows.halt settings) in
  let unknown =
    if outside = 0 || not runs then []
    else
      [
        urgent
          ~ko:
            (Printf.sprintf "Keeper %d명은 순서를 쓰지 않아 누가 답하는지 여기서는 알 수 없습니다."
               outside)
          ~en:
            (plural outside "1 Keeper is on no order, so who answers it cannot be told here."
               (Printf.sprintf
                  "%d Keepers are on no order, so who answers them cannot be told here."
                  outside));
      ]
  in
  let all =
    if count = 0 || stuck > 0 || unsure > 0 || beyond > 0 || not runs then []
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
    if stuck = 0 || not runs then []
    else
      [
        urgent
          ~ko:
            (Printf.sprintf "%sKeeper %d명 가운데 %d명은 지금 답할 수 없습니다." lead count stuck)
          ~en:
            (Printf.sprintf "%d of %d %s%s cannot answer right now." stuck count keepers tail);
      ]
  in
  let no_model =
    if without_model = 0 then []
    else
      [
        urgent
          ~ko:(Printf.sprintf "Keeper %d명은 아직 모델이 없습니다." without_model)
          ~en:
            (plural without_model "1 Keeper has no model yet."
               (Printf.sprintf "%d Keepers have no model yet." without_model));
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
  let not_told =
    if beyond = 0 || not runs then []
    else
      [
        urgent
          ~ko:
            (Printf.sprintf
               "%sKeeper %d명 가운데 %d명은 순서 밖의 모델까지 불러야 하는데, 그 모델이 답할지는 이 화면이 모릅니다."
               lead count beyond)
          ~en:
            (Printf.sprintf
               "For %d of %d %s%s it is up to a model outside the orders, and this screen \
                does not know whether that one answers."
               beyond count keepers tail);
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
  let of_accounts ?(is_it = fun (_ : account) -> true) help ~one ~many =
    match wanting ~is_it help with
    | [] -> []
    | [ (name : Say.t) ] -> [ one name ]
    | _ :: _ :: _ as names -> [ many (List.length names) ]
  in
  let login =
    of_accounts New_login
      ~one:(fun name ->
        urgent ~ko:(name.ko ^ " 계정에 로그인이 필요합니다.")
          ~en:(Printf.sprintf "You need to sign in to %s." name.en))
      ~many:(fun count ->
        urgent
          ~ko:(Printf.sprintf "계정 %d개에 로그인이 필요합니다." count)
          ~en:(Printf.sprintf "You need to sign in to %d accounts." count))
  in
  let key =
    of_accounts New_key
      ~one:(fun name ->
        urgent ~ko:(name.ko ^ " 계정에 맞는 키를 넣으세요.")
          ~en:(Printf.sprintf "Give %s a key that works." name.en))
      ~many:(fun count ->
        urgent
          ~ko:(Printf.sprintf "계정 %d개에 맞는 키를 넣으세요." count)
          ~en:(Printf.sprintf "Give %d accounts keys that work." count))
  in
  let has_no_key (a : account) =
    Option.bind a.standing (fun (s : Wire_runtime_standing.t) -> s.cause)
    = Some Wire_runtime_standing.Cause_key_missing
  in
  let keyless =
    of_accounts Its_environment ~is_it:has_no_key
      ~one:(fun name ->
        urgent ~ko:(name.ko ^ " 계정에는 맞는 키가 없습니다.")
          ~en:(Printf.sprintf "No key that works: %s." name.en))
      ~many:(fun count ->
        urgent
          ~ko:(Printf.sprintf "계정 %d개에는 맞는 키가 없습니다." count)
          ~en:(Printf.sprintf "No key that works: %d accounts." count))
  in
  let refused =
    of_accounts Its_environment
      ~is_it:(fun a -> not (has_no_key a))
      ~one:(fun name ->
        urgent ~ko:(name.ko ^ " 계정이 거절됐습니다.")
          ~en:(Printf.sprintf "%s was refused." name.en))
      ~many:(fun count ->
        urgent
          ~ko:(Printf.sprintf "계정 %d개가 거절됐습니다." count)
          ~en:(Printf.sprintf "%d accounts were refused." count))
  in
  let absent =
    List.filter
      (fun (s : service) -> List.exists Models_standing.has_no_program s.accounts)
      settings.services
    |> List.map (fun service ->
           let says = Models_standing.not_here service in
           { urgent = true; says = Say.map (fun words -> words ^ ".") says })
  in
  let to_change =
    if misfits = 0 then []
    else
      [
        urgent
          ~ko:(Printf.sprintf "모델 %d개는 설정이 맞지 않습니다. 바꾸세요." misfits)
          ~en:
            (plural misfits "The settings of 1 model do not fit. Change it."
               (Printf.sprintf "The settings of %d models do not fit. Change them." misfits));
      ]
  in
  List.concat
    [
      halted settings; unknown; all; cannot; no_model; may_not; not_told; later; absent; login;
      key; keyless; refused; to_change;
    ]

let stuck ~clock settings (order : order) =
  match order.answers_now, order.steps with
  | Some _, _ | None, [] -> None
  | None, _ :: _ when Option.is_some (Models_rows.halt settings) -> None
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

let nobody_now ~clock (job : job) =
  let nobody =
    Say.make ~ko:"지금은 이 일을 할 수 있는 계정이 없습니다."
      ~en:"No account can do this job right now."
  in
  let then_ =
    match job.resumes_at with
    | Some at -> Models_standing.back ~clock at
    | None ->
        Say.make ~ko:"계정을 손봐야 다시 돌아갑니다." ~en:"Its accounts need you first."
  in
  Say.concat ~sep:" " [ nobody; then_ ]

let idle ~clock (settings : Wire_models.t) (job : job) =
  let default_answers =
    List.exists
      (fun (o : order) ->
        Option.equal String.equal settings.default_order (Some o.name)
        && Option.is_some o.answers_now)
      settings.orders
  in
  match job.lacks, job.steps, job.answers_now with
  | Some Output_limit, _, _ ->
      Some
        (Say.make ~ko:"지금은 돌지 않습니다. 답 길이 한도를 적으면 돕니다."
           ~en:"It does not run now. It will once its answers have a limit.")
  | Some Model, _, _ ->
      Some
        (Say.make ~ko:"모델을 정하면 이 작업이 돌아갑니다." ~en:"It runs once it has a model.")
  | (Some Able_account | None), _, _ when Option.is_some (Models_rows.halt settings) -> None
  | Some Able_account, Followed _, _ ->
      Some
        (Say.make ~ko:"이 순서에는 이 일을 맡을 수 있는 계정이 없습니다."
           ~en:"No account in this order can do this job.")
  | Some Able_account, (Own _ | No_steps), _ ->
      Some
        (Say.make ~ko:"이 일을 맡을 수 있는 계정이 없습니다."
           ~en:"No account can do this job.")
  | None, Own _, None -> Some (nobody_now ~clock job)
  | None, Followed _, None when default_answers -> Some (nobody_now ~clock job)
  | None, (Own _ | Followed _), (Some _ | None) | None, No_steps, _ -> None

let waiting (jobs : job list) =
  match List.length jobs with
  | 0 -> None
  | count ->
      Some
        (Say.make
           ~ko:
             (Printf.sprintf
                "작업 %d개는 모델이 없어 아직 돌지 않습니다. 모든 Keeper가 쓰는 순서를 만들면 \
                 그 순서를 따릅니다."
                count)
           ~en:
             (Printf.sprintf
                "Without a model, %d %s cannot run yet. Make an order for every Keeper, and it \
                 serves %s too."
                count (plural count "job" "jobs") (plural count "the job" "them")))

let cut_off (settings : Wire_models.t) =
  let is_left (o : order) =
    o.spare_unreached <> []
    && (not o.goes_on_to_spare)
    && Models_rows.walkers settings o.name <> []
  in
  let left =
    if Option.is_some (Models_rows.halt settings) then []
    else List.filter is_left settings.orders
  in
  match left with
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
