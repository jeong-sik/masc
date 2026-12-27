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

let halted (settings : Wire_models.t) =
  match Models_rows.halt settings with
  | None -> []
  | Some No_model when settings.services = [] ->
      [
        calm
          ~ko:"아직 모델이 없습니다. 구독이나 API 키를 하나 연결하면 Keeper가 응답합니다."
          ~en:
            "There is no model yet. Connect a subscription or an API key, and your Keepers \
             can respond.";
      ]
  | Some No_model ->
      [
        calm ~ko:"아직 모델 순서가 없습니다. 하나 만들면 Keeper가 응답합니다."
          ~en:"There is no model order yet. Make one, and your Keepers can respond.";
      ]
  | Some Not_read_yet ->
      [
        urgent
          ~ko:"설정 파일은 정상이지만 서버가 아직 불러오지 않아 Keeper가 응답하지 않습니다."
          ~en:
            "The settings file is valid, but the server has not loaded it yet, so Keepers \
             cannot respond.";
      ]
  | Some (Not_accepted why) ->
      [
        urgent ~ko:"서버가 이 설정을 적용하지 못해 Keeper가 응답하지 않습니다."
          ~en:"The server rejected these settings, so Keepers cannot respond.";
        { urgent = true; says = Say.literal why };
      ]

(* The steps with settings the server refuses, of those that are called: not of an
   order nobody uses or of a job that is off. *)
let misfits (settings : Wire_models.t) =
  let of_list owner steps =
    List.mapi (fun step (s : step) -> (s, Models_rows.Number { owner; step })) steps
  in
  List.concat
    [
      List.concat_map
        (fun (o : order) -> of_list (In_order o.name) o.steps)
        (Models_rows.orders settings).used;
      List.concat_map
        (fun (j : job) ->
          if j.enabled then of_list (In_job j.name) (Models_edit.own_steps j) else [])
        settings.jobs;
      List.concat_map
        (fun (m : media) -> of_list (In_seat m.seat) (Option.to_list m.step))
        settings.media;
    ]
  |> List.filter_map (fun ((s : step), spot) ->
         Option.map (fun _ -> spot) s.refusal)

let undone settings = List.filter Models_rows.is_undone (Models_rows.jobs settings).asking

(* Before the first order nobody has a model, and the list says that there is
   none. *)
let without_model (settings : Wire_models.t) =
  if settings.orders = [] then [] else Models_rows.without_order settings

let everybody (settings : Wire_models.t) =
  let on_order = List.filter (fun (k : keeper) -> Option.is_some k.order) settings.keepers in
  let counted is_one = List.length (List.filter is_one on_order) in
  let count = List.length on_order in
  let without_model = List.length (without_model settings) in
  let comes_to which = counted (fun k -> Models_walk.outlook settings k = which) in
  let stuck = comes_to Stuck and unsure = comes_to Retried in
  let passed_on =
    List.filter
      (fun (o : order) -> is_answered_later o && Models_rows.is_awaited settings o.name)
      (Models_rows.in_shown_order settings)
  in
  let wanting ~is_it (help : Models_standing.help) =
    let wants (s : service) (a : account) =
      if Models_standing.wants s a = Some help && is_it a then
        Some (Models_words.account_of settings a.name)
      else None
    in
    List.concat_map (fun (s : service) -> List.filter_map (wants s) s.accounts) settings.services
  in
  let misfits = List.length (misfits settings) in
  let keepers = plural count "Keeper" "Keepers" in
  let runs = Option.is_none (Models_rows.halt settings) in
  let all =
    if count = 0 || stuck > 0 || unsure > 0 || not runs then []
    else
      [
        calm
          ~ko:
            (if count = 1 then "Keeper가 응답할 수 있습니다."
             else Printf.sprintf "Keeper %d명 모두 응답할 수 있습니다." count)
          ~en:
            (if count = 1 then "Your Keeper can respond."
             else Printf.sprintf "All %d Keepers can respond." count);
      ]
  in
  let cannot =
    if stuck = 0 || not runs then []
    else
      [
        urgent
          ~ko:
            (Printf.sprintf "Keeper %d명 중 %d명은 지금 응답할 수 없습니다." count stuck)
          ~en:(Printf.sprintf "%d of %d %s cannot respond right now." stuck count keepers);
      ]
  in
  let no_model =
    if without_model = 0 then []
    else
      [
        urgent
          ~ko:(Printf.sprintf "Keeper %d명은 아직 배정된 모델이 없습니다." without_model)
          ~en:
            (plural without_model "1 Keeper has no model assigned yet."
               (Printf.sprintf "%d Keepers have no model assigned yet." without_model));
      ]
  in
  let may_not =
    if unsure = 0 then []
    else
      [
        urgent
          ~ko:
            (Printf.sprintf
               "Keeper %d명 중 %d명은 직전에 응답하지 못한 계정만 남아 응답이 오지 않을 수 있습니다."
               count unsure)
          ~en:
            (Printf.sprintf
               "Only accounts that failed to respond last time remain for %d of %d %s, so \
                responses may fail."
               unsure count keepers);
      ]
  in
  let later =
    match passed_on with
    | [] -> []
    | first :: rest ->
        let order = Models_words.owner (In_order first.name) in
        let those =
          match rest with
          | [] -> order
          | [ second ] ->
              let name (o : order) = Models_words.quoted (Say.literal o.name) in
              let first = name first and second = name second in
              Say.make
                ~ko:(Printf.sprintf "%s, %s 순서" first.ko second.ko)
                ~en:(Printf.sprintf "%s and %s" first.en second.en)
          | _ :: _ :: _ ->
              let also = List.length rest in
              Say.make
                ~ko:(Printf.sprintf "%s 외 %d개" order.ko also)
                ~en:(Printf.sprintf "%s and %d other orders" order.en also)
        in
        [
          calm
            ~ko:(those.ko ^ "는 첫 모델이 응답하지 못해 다음 모델이 대신 응답합니다.")
            ~en:
              (Printf.sprintf
                 "In %s, the first model cannot respond, so a fallback model is used." those.en);
        ]
  in
  let idle_jobs =
    match List.length (undone settings) with
    | 0 -> []
    | _ when not runs -> []
    | idle ->
        [
          urgent
            ~ko:(Printf.sprintf "내부 작업 %d개는 지금 돌지 않습니다." idle)
            ~en:
              (Printf.sprintf "%d internal %s cannot run right now." idle
                 (plural idle "job" "jobs"));
        ]
  in
  let waiting_jobs =
    match List.length (Models_rows.with_the_default settings) with
    | 0 -> []
    | _ when not runs -> []
    | waiting ->
        [
          calm
            ~ko:
              (Printf.sprintf "기본 순서가 지금 응답하지 못해 내부 작업 %d개도 기다립니다."
                 waiting)
            ~en:
              (Printf.sprintf
                 "No model in the default order can respond right now, so %d internal %s too."
                 waiting
                 (plural waiting "job waits" "jobs wait"));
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
          ~en:(Printf.sprintf "Sign-in required for %s." name.en))
      ~many:(fun count ->
        urgent
          ~ko:(Printf.sprintf "계정 %d개에 로그인이 필요합니다." count)
          ~en:(Printf.sprintf "Sign-in required for %d accounts." count))
  in
  let has_no_key (a : account) =
    Option.bind a.standing (fun (s : Wire_runtime_standing.t) -> s.cause)
    = Some Wire_runtime_standing.Cause_key_missing
  in
  let key =
    of_accounts New_key ~is_it:has_no_key
      ~one:(fun name ->
        urgent ~ko:(name.ko ^ " 계정에 API 키를 입력하세요.")
          ~en:(Printf.sprintf "Enter an API key for %s." name.en))
      ~many:(fun count ->
        urgent
          ~ko:(Printf.sprintf "계정 %d개에 API 키를 입력하세요." count)
          ~en:(Printf.sprintf "Enter API keys for %d accounts." count))
    @ of_accounts New_key
        ~is_it:(fun a -> not (has_no_key a))
        ~one:(fun name ->
          urgent ~ko:(name.ko ^ " 계정의 API 키를 교체하세요.")
            ~en:(Printf.sprintf "Replace the API key of %s." name.en))
        ~many:(fun count ->
          urgent
            ~ko:(Printf.sprintf "계정 %d개의 API 키를 교체하세요." count)
            ~en:(Printf.sprintf "Replace the API keys of %d accounts." count))
  in
  let keyless =
    of_accounts Its_environment ~is_it:has_no_key
      ~one:(fun name ->
        urgent ~ko:(name.ko ^ " 계정에 유효한 API 키가 없습니다.")
          ~en:(Printf.sprintf "No valid API key for %s." name.en))
      ~many:(fun count ->
        urgent
          ~ko:(Printf.sprintf "계정 %d개에 유효한 API 키가 없습니다." count)
          ~en:(Printf.sprintf "No valid API key for %d accounts." count))
  in
  let refused =
    of_accounts Its_environment
      ~is_it:(fun a -> not (has_no_key a))
      ~one:(fun name ->
        urgent ~ko:(name.ko ^ " 계정의 인증이 거절되었습니다.")
          ~en:(Printf.sprintf "Authentication rejected for %s." name.en))
      ~many:(fun count ->
        urgent
          ~ko:(Printf.sprintf "계정 %d개의 인증이 거절되었습니다." count)
          ~en:(Printf.sprintf "Authentication rejected for %d accounts." count))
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
          ~ko:(Printf.sprintf "모델 %d개의 설정이 유효하지 않습니다. 수정하세요." misfits)
          ~en:
            (plural misfits "1 model has invalid settings. Update it."
               (Printf.sprintf "%d models have invalid settings. Update them." misfits));
      ]
  in
  (* Settings that the server does not run can be without an order that is still there. *)
  let astray =
    match if runs then Models_rows.patches_astray settings else [] with
    | [] -> []
    | first :: rest ->
        let patches = Models_words.some_patches first rest in
        [
          urgent
            ~ko:
              (patches.ko
              ^ "에 적힌 순서가 없습니다. 대시보드의 패치베이에서 다른 순서를 고르세요.")
            ~en:
              (Printf.sprintf
                 "The order written in %s is gone. Choose another one in the dashboard's \
                  Patchbay."
                 patches.en);
        ]
  in
  List.concat
    [
      halted settings; all; cannot; no_model; may_not; later; idle_jobs; waiting_jobs;
      absent; login;
      key; keyless; refused; to_change; astray;
    ]

let places (settings : Wire_models.t) =
  let of_service (s : service) =
    let line (a : account) = Models_rows.Line (Account { service = s.name; account = a.name }) in
    let waits a = Option.is_some (Models_standing.wants s a) in
    (* Installing the program once does for all of them. *)
    let without_program = List.find_opt Models_standing.has_no_program s.accounts in
    List.map line (Option.to_list without_program @ List.filter waits s.accounts)
  in
  let of_work : Models_rows.work -> Models_rows.spot = function
    | Internal job -> Line (Job job.name)
    | Image_seat { seat; _ } -> Number { owner = In_seat seat; step = 0 }
  in
  let runs = Option.is_none (Models_rows.halt settings) in
  List.concat
    [
      misfits settings;
      (if without_model settings = [] then [] else [ Models_rows.Line Without_order ]);
      List.concat_map of_service settings.services;
      (if runs then List.map of_work (undone settings) else []);
    ]

let stuck ~clock settings (order : order) =
  match order.answers_now, order.steps with
  | Some _, _ | None, [] -> None
  | None, _ :: _ when Option.is_some (Models_rows.halt settings) -> None
  | None, (_ :: _ as steps) ->
      let nobody =
        Say.make ~ko:"지금은 이 순서로 응답할 수 없습니다."
          ~en:"No model in this order can respond right now."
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
                      (Say.make ~ko:"설정이 맞지 않는 모델을 수정하세요."
                         ~en:"Update the model with invalid settings.")
                | None, (Needs_person, words :: _) ->
                    Some (Say.make ~ko:(words.ko ^ ".") ~en:(words.en ^ "."))
                | None, (Needs_person, []) | None, ((Ready | Resting | Off), _) -> None)
              steps
            |> Option.value
                 ~default:
                   (Say.make ~ko:"계정 문제를 해결해야 다시 응답합니다."
                      ~en:"Resolve the account issue to resume responses.")
      in
      Some (Say.concat ~sep:" " [ nobody; then_ ])

let nobody_now ~clock (job : job) =
  let nobody =
    Say.make ~ko:"지금은 이 작업을 실행할 수 있는 계정이 없습니다."
      ~en:"No account can run this job right now."
  in
  let then_ =
    match job.resumes_at with
    | Some at -> Models_standing.back ~clock at
    | None ->
        Say.make ~ko:"계정 문제를 해결해야 다시 실행됩니다."
          ~en:"Resolve the account issue to resume."
  in
  Say.concat ~sep:" " [ nobody; then_ ]

let idle ~clock (settings : Wire_models.t) (job : job) =
  match job.lacks, job.steps, job.answers_now with
  | Some Output_limit, _, _ ->
      Some
        (Say.make ~ko:"지금은 실행되지 않습니다. 출력 길이 한도를 설정하면 실행됩니다."
           ~en:"Not running. Set a max output length to enable it.")
  | Some (Model | Table), _, _ ->
      Some
        (Say.make ~ko:"모델을 지정하면 이 작업이 실행됩니다." ~en:"Assign a model to run this job.")
  | (Some Able_account | None), _, _ when Option.is_some (Models_rows.halt settings) -> None
  | Some Able_account, Followed _, _ ->
      Some
        (Say.make ~ko:"이 순서에는 이 작업을 실행할 수 있는 계정이 없습니다."
           ~en:"No account in this order can run this job.")
  | Some Able_account, (Own _ | No_steps), _ ->
      Some
        (Say.make ~ko:"이 작업을 실행할 수 있는 계정이 없습니다."
           ~en:"No account can run this job.")
  | None, Own _, None -> Some (nobody_now ~clock job)
  | None, Followed _, None when Models_rows.default_answers settings -> Some (nobody_now ~clock job)
  | None, (Own _ | Followed _), (Some _ | None) | None, No_steps, _ -> None

let waiting (jobs : job list) =
  match List.length jobs with
  | 0 -> None
  | count ->
      Some
        (Say.make
           ~ko:
             (Printf.sprintf
                "작업 %d개는 모델이 없어 아직 실행되지 않습니다. 모든 Keeper가 사용하는 순서를 \
                 만들면 그 순서를 따릅니다."
                count)
           ~en:
             (Printf.sprintf
                "%d %s cannot run without a model yet. Create an order for all Keepers, and it \
                 will serve %s too."
                count (plural count "job" "jobs") (plural count "this job" "them")))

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
             ^ " 순서는 여기로 넘어올 수 없습니다. 이 순서의 컨텍스트가 더 좁습니다.")
           ~en:
             (quoted (Printf.sprintf "“%s”")
             ^ " cannot fall back to this order because its context limit is smaller."))
