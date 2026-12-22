open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

let keepers count =
  Say.make
    ~ko:(Printf.sprintf "Keeper %d명" count)
    ~en:(if count = 1 then "1 Keeper" else Printf.sprintf "%d Keepers" count)

let jobs count =
  Say.make
    ~ko:(Printf.sprintf "내부 작업 %d개" count)
    ~en:(if count = 1 then "1 internal job" else Printf.sprintf "%d internal jobs" count)

let users ~walkers ~followers =
  let who = keepers walkers and what = jobs followers in
  match walkers, followers with
  | 0, 0 -> None
  | _, 0 -> Some (Say.make ~ko:(who.ko ^ "이") ~en:who.en)
  | 0, _ -> Some (Say.make ~ko:(what.ko ^ "가") ~en:what.en)
  | _, _ ->
      Some
        (Say.make
           ~ko:(Printf.sprintf "%s과 %s가" who.ko what.ko)
           ~en:(Printf.sprintf "%s and %s" who.en what.en))

let calls count = if count = 1 then "calls" else "call"

let step (settings : Wire_models.t) owner step =
  match owner with
  | In_job name
    when List.exists
           (fun (j : job) -> String.equal j.name name && Models_rows.follows_default j)
           settings.jobs ->
      Some
        (Say.make ~ko:"이 작업은 이제 기본 순서 대신 이 모델만 부릅니다."
           ~en:"This job will call only this model, not the default order.")
  | In_job _ ->
      Some
        (Say.make ~ko:"이 작업이 부르는 모델만 바뀝니다. Keeper의 답은 그대로입니다."
           ~en:"Only this job calls it. What answers your Keepers stays the same.")
  | In_seat which -> (Models_words.seat which).about
  | In_order name -> (
      let count = List.length (Models_rows.walkers settings name) in
      let who = keepers count in
      match count, step with
      | 0, _ when Option.equal String.equal settings.spare_order (Some name) ->
          Some
            (Say.make ~ko:"다른 순서가 모두 막혔을 때 부릅니다."
               ~en:"Called when every step of another order fails.")
      | 0, _ ->
          Some
            (Say.make ~ko:"이 순서를 쓰는 Keeper가 아직 없습니다."
               ~en:"No Keeper uses this order yet.")
      | _, 0 ->
          Some
            (Say.make
               ~ko:(who.ko ^ "이 이 모델을 먼저 부릅니다.")
               ~en:(Printf.sprintf "%s %s this model first." who.en (calls count)))
      | _, _ ->
          Some
            (Say.make
               ~ko:(who.ko ^ "이 앞의 모델이 안 될 때 이 모델을 부릅니다.")
               ~en:
                 (Printf.sprintf "%s %s this model when the ones before it fail."
                    who.en (calls count))))

type places = { steps : Models_edit.at list; owners : owner list; walkers : int }

let places (settings : Wire_models.t) ~service ~model =
  let steps = Models_edit.steps_calling settings ~service ~model in
  let owners =
    List.fold_left
      (fun owners ({ owner; _ } : Models_edit.at) ->
        if List.mem owner owners then owners else owners @ [ owner ])
      [] steps
  in
  let walkers =
    List.length
      (List.filter
         (fun (k : keeper) ->
           match k.order with
           | None -> false
           | Some order -> List.mem (In_order order) owners)
         settings.keepers)
  in
  { steps; owners; walkers }

(* The order MASC would give accounts nobody has put in one. *)
let settles (service : service) =
  if not service.undecided then []
  else
    let labels =
      List.filter_map
        (fun (a : account) -> if a.enabled then Some a.label else None)
        service.accounts
    in
    [
      Say.make
        ~ko:
          (Printf.sprintf "%s 계정은 %s 차례로 부르게 정합니다." service.label
             (Models_words.joined labels))
        ~en:
          (Printf.sprintf "The %s accounts will be called in this order: %s."
             service.label (String.concat ", " labels));
    ]

(* The jobs that go by one of these because it is the default order. *)
let followers settings owners =
  let of_owner = function
    | In_order name -> Models_rows.followers settings name
    | In_job _ | In_seat _ -> []
  in
  match List.length (List.concat_map of_owner owners) with
  | 0 -> []
  | count ->
      let what = jobs count in
      [
        Say.make ~ko:(what.ko ^ "도 함께 바뀝니다.")
          ~en:
            (Printf.sprintf "%s %s with it." what.en (if count = 1 then "changes" else "change"));
      ]

let replaced settings ~service ~model line =
  let { steps; owners; walkers } = places settings ~service ~model in
  let names = Say.concat ~sep:", " (List.map Models_words.owner owners) in
  let where =
    match steps with
    | [ _ ] ->
        Say.make ~ko:(names.ko ^ " 한 곳을 바꿉니다.")
          ~en:(Printf.sprintf "Changes one place: %s." names.en)
    | steps ->
        let count = List.length steps in
        Say.make
          ~ko:(Printf.sprintf "%d곳을 한 번에 바꿉니다: %s." count names.ko)
          ~en:(Printf.sprintf "Changes %d places at once: %s." count names.en)
  in
  let is_order = function In_order _ -> true | In_job _ | In_seat _ -> false in
  let who = keepers walkers in
  let reach =
    if walkers = 0 then []
    else
      let orders_ko, orders_en =
        match List.filter is_order owners with
        | [] | [ _ ] -> ("이 순서를", "this order")
        | _ :: _ :: _ -> ("이 순서들을", "these orders")
      in
      [
        Say.make
          ~ko:(Printf.sprintf "%s %s이 씁니다." orders_ko who.ko)
          ~en:
            (Printf.sprintf "%s %s %s." who.en
               (if walkers = 1 then "uses" else "use")
               orders_en);
      ]
  in
  let line_service = Models_choice.service_of line in
  let accounts =
    if String.equal line_service.name service then
      Say.make ~ko:"계정은 그대로 둡니다." ~en:"The accounts stay as they are."
    else
      Say.make
        ~ko:(line_service.label ^ " 계정 순서를 따릅니다.")
        ~en:(Printf.sprintf "The %s accounts answer in their order." line_service.label)
  in
  (where :: reach) @ followers settings owners @ [ accounts ]

let left_behind settings choice line =
  match Models_choice.left_behind settings choice line with
  | [] -> []
  | _ :: _ as values ->
      let values = Models_words.values values in
      [
        Say.make
          ~ko:(Printf.sprintf "함께 보내는 값은 새 서비스로 가져가지 않습니다: %s." values)
          ~en:(Printf.sprintf "What is sent along does not go to the new service: %s." values);
      ]

let choice settings (choice : Models_choice.t) line =
  let settled =
    match choice.purpose, Models_choice.caller choice line with
    | Describe _, _ | _, Some _ -> []
    | (Change _ | Add _ | First_of _ | Everywhere _), None ->
        settles (Models_choice.service_of line)
  in
  let reaches =
    match choice.purpose with
    | Change at ->
        Option.to_list (step settings at.owner at.step) @ followers settings [ at.owner ]
    | Add owner ->
        let count =
          match Models_edit.steps settings owner with
          | Ok steps -> List.length steps
          | Error _ -> 0
        in
        Option.to_list (step settings owner count) @ followers settings [ owner ]
    | First_of named -> (
        let name = Models_decision.new_name settings named line in
        match settings.orders with
        | [] ->
            [
              Say.make
                ~ko:(Printf.sprintf "「%s」 순서의 1번이 됩니다. 모든 Keeper가 이 순서를 씁니다." name)
                ~en:(Printf.sprintf "Becomes number 1 of “%s”. Every Keeper goes by it." name);
            ]
        | _ :: _ ->
            [
              Say.make
                ~ko:(Printf.sprintf "「%s」 순서의 1번이 됩니다. 다음 모델은 + 로 더합니다." name)
                ~en:(Printf.sprintf "Becomes number 1 of “%s”. Add more with +." name);
            ])
    | Everywhere { service; model } -> replaced settings ~service ~model line
    | Describe _ -> []
  in
  left_behind settings choice line @ reaches @ settled
