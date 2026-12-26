open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

let keepers count =
  Say.make
    ~ko:(Printf.sprintf "Keeper %d명" count)
    ~en:(if count = 1 then "1 Keeper" else Printf.sprintf "%d Keepers" count)

let moved_keepers = function
  | [ name ] -> Say.make ~ko:(name ^ " Keeper를") ~en:name
  | names ->
      let who = keepers (List.length names) in
      Say.make ~ko:(who.ko ^ "을") ~en:who.en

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

let step (settings : Wire_models.t) ~elsewhere owner step =
  match owner with
  | In_job name
    when List.exists
           (fun (j : job) -> String.equal j.name name && Models_rows.follows_default j)
           settings.jobs ->
      Some
        (Say.make ~ko:"이 작업은 이제 기본 순서 대신 이 모델만 호출합니다."
           ~en:"This job will call only this model instead of the default order.")
  | In_job _ when elsewhere -> None
  | In_job _ ->
      Some
        (Say.make ~ko:"이 작업이 호출하는 모델만 바뀝니다. Keeper 응답에는 영향이 없습니다."
           ~en:"Only this job's model changes. Keeper responses stay unchanged.")
  | In_seat which -> (Models_words.seat which).about
  | In_order name -> (
      let count = List.length (Models_rows.walkers settings name) in
      let who = keepers count in
      match count, step with
      | 0, _ when Option.equal String.equal settings.spare_order (Some name) ->
          Some
            (Say.make ~ko:"다른 순서의 모델이 모두 실패하면 해당 순서의 Keeper가 여기로 넘어옵니다."
               ~en:"Used as fallback when every model in another order fails.")
      | 0, _ ->
          Some
            (Say.make ~ko:"이 순서를 사용하는 Keeper가 아직 없습니다."
               ~en:"No Keeper uses this order yet.")
      | _, 0 ->
          Some
            (Say.make
               ~ko:(who.ko ^ "이 이 모델을 먼저 호출합니다.")
               ~en:(Printf.sprintf "%s %s this model first." who.en (calls count)))
      | _, _ ->
          Some
            (Say.make
               ~ko:(who.ko ^ "이 앞 모델이 실패할 때 이 모델을 호출합니다.")
               ~en:
                 (Printf.sprintf "%s %s this model when earlier models fail."
                    who.en (calls count))))

let fusion orders =
  match List.concat_map (fun (o : order) -> o.fusion_seats) orders with
  | [] -> []
  | _ :: _ as seats ->
      let seats = Models_fusion.seats seats in
      let these =
        match orders with [] | [ _ ] -> "이 순서를" | _ :: _ :: _ -> "이 순서들을"
      in
      [
        Say.make
          ~ko:(Printf.sprintf "%s에서도 %s 사용합니다." seats.ko these)
          ~en:(Printf.sprintf "Also used by %s." seats.en);
      ]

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
          (Printf.sprintf "%s 제공자 계정은 %s 순서로 호출하도록 설정됩니다." service.label
             (Models_words.joined labels))
        ~en:
          (Printf.sprintf "%s accounts will be called in this order: %s."
             service.label (String.concat ", " labels));
    ]

let jobs_change followers =
  match List.length followers with
  | 0 -> []
  | count ->
      let what = jobs count in
      [
        Say.make ~ko:(what.ko ^ "도 함께 바뀝니다.")
          ~en:
            (Printf.sprintf "%s %s with it." what.en (if count = 1 then "changes" else "change"));
      ]

(* The jobs that go by one of these because it is the default order. *)
let followers settings owners =
  let of_owner = function
    | In_order name -> Models_rows.followers settings name
    | In_job _ | In_seat _ -> []
  in
  jobs_change (List.concat_map of_owner owners)

let replaced settings choice ~service ~model line =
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
  let merged =
    let with_ = Models_decision.replacement_of settings choice line in
    match Models_replacing.made_one settings ~owners ~service ~model with_ with
    | 0 -> []
    | 1 ->
        [
          Say.make ~ko:"중복되는 단계 1개가 하나로 합쳐집니다."
            ~en:"1 duplicate step will be merged.";
        ]
    | count ->
        [
          Say.make
            ~ko:(Printf.sprintf "중복되는 단계 %d개가 하나로 합쳐집니다." count)
            ~en:(Printf.sprintf "%d duplicate steps will be merged." count);
        ]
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
          ~ko:(Printf.sprintf "%s %s이 사용합니다." orders_ko who.ko)
          ~en:
            (Printf.sprintf "%s %s %s." who.en
               (if walkers = 1 then "uses" else "use")
               orders_en);
      ]
  in
  let seats =
    let seats_of (o : order) =
      if List.mem (In_order o.name) owners then o.fusion_seats else []
    in
    match List.concat_map seats_of settings.orders with
    | [] -> []
    | _ :: _ as seats ->
        let seats = Models_fusion.seats seats in
        [
          Say.make
            ~ko:(Printf.sprintf "이 순서를 사용하는 %s 설정도 함께 변경됩니다." seats.ko)
            ~en:(Printf.sprintf "This also updates %s." seats.en);
        ]
  in
  let line_service = Models_items.service_of line in
  let accounts =
    if String.equal line_service.name service then
      Say.make ~ko:"계정 설정은 그대로 유지됩니다." ~en:"Account settings stay unchanged."
    else
      Say.make
        ~ko:(line_service.label ^ " 제공자 계정 순서를 따릅니다.")
        ~en:(Printf.sprintf "Follows the %s account order." line_service.label)
  in
  (where :: merged) @ reach @ seats @ followers settings owners @ [ accounts ]

let left_behind settings choice line =
  let values =
    match Models_choice.left_behind settings choice line with
    | [] -> []
    | _ :: _ as values ->
        let values = Models_words.values values in
        [
          Say.make
            ~ko:(Printf.sprintf "추가 요청 옵션(%s)은 다른 제공자로 옮겨지지 않습니다." values)
            ~en:(Printf.sprintf "Request options (%s) do not carry over to another provider." values);
        ]
  in
  match Models_choice.accounts_left settings choice line with
  | [] -> values
  | _ :: _ as accounts ->
      let accounts = List.map (Models_words.account settings) accounts in
      values
      @ [
          Say.make
            ~ko:
              (Printf.sprintf "단계에 따로 지정한 계정(%s)은 다른 제공자로 옮겨지지 않습니다."
                 (Models_words.joined accounts))
            ~en:
              (Printf.sprintf "Step-specific accounts (%s) do not carry over to another provider."
                 (String.concat ", " accounts));
        ]

(* A replacement can keep effort and clear thinking. The write determines
   which setting goes, including an explicit choice to turn thinking off. *)
let effort_goes settings (choice : Models_choice.t) line =
  match choice.purpose with
  | Everywhere { service; model } ->
      let replacement = Models_decision.replacement_of settings choice line in
      let steps = Models_edit.steps_calling settings ~service ~model in
      let cleared change field ~ko ~en =
        match change with
        | Keep | Put _ -> []
        | Clear ->
            let present (at : Models_edit.at) = Option.is_some (field at.was) in
            let count = List.length (List.filter present steps) in
            if count = 0 then []
            else
              [
                Say.make
                  ~ko:(Printf.sprintf "%d개 단계에서 %s 설정이 삭제됩니다." count ko)
                  ~en:(Printf.sprintf "%s will be cleared in %d %s." en count
                         (if count = 1 then "step" else "steps"));
              ]
      in
      cleared replacement.effort (fun was -> was.effort) ~ko:"추론 강도" ~en:"Reasoning effort"
      @ cleared replacement.thinking (fun was -> was.thinking) ~ko:"사고 모드" ~en:"Thinking"
  | Change _ ->
      Models_choice.manner_lost choice line
      |> Option.map (fun (manner : Say.t) ->
             Say.make
               ~ko:
                 (Printf.sprintf
                    "이 모델은 지금 쓰는 추론 설정(%s)을 지원하지 않습니다. 그 설정은 삭제됩니다."
                    manner.ko)
               ~en:
                 (Printf.sprintf
                    "This model does not support the current reasoning setting (%s). It will be \
                     cleared."
                    manner.en))
      |> Option.to_list
  | Add _ | New_order _ | Describe _ -> []

let released (tense : Models_drop.tense) settings =
  match List.length (Models_edit.set_apart settings) with
  | 0 -> []
  | count ->
      let who = keepers count in
      [
        (match tense with
        | Will ->
            Say.make
              ~ko:(Printf.sprintf "따로 정한 %s의 배정이 풀립니다." who.ko)
              ~en:(who.en ^ " set apart will lose that choice.")
        | Did ->
            Say.make
              ~ko:(Printf.sprintf "따로 정했던 %s의 배정은 풀렸습니다." who.ko)
              ~en:(who.en ^ " set apart lost that choice."));
      ]

let along (settings : Wire_models.t) edit =
  let is_default order = Option.equal String.equal settings.default_order (Some order) in
  let come_here order keepers_moved =
    let is_there (k : keeper) = Option.equal String.equal k.order (Some order) in
    let walkers = List.length (List.filter (fun k -> not (is_there k)) keepers_moved) in
    let followers =
      if is_default order then 0 else List.length (Models_rows.go_by_default settings)
    in
    match users ~walkers ~followers with
    | None -> []
    | Some who ->
        let move = if walkers + followers = 1 then "moves" else "move" in
        [
          Say.make
            ~ko:(who.ko ^ " 이 순서로 이동합니다.")
            ~en:(Printf.sprintf "%s %s to this order." who.en move);
        ]
  in
  match (edit : Models_edit.t) with
  | For_everybody order ->
      let default =
        if is_default order then []
        else
          [ Say.make ~ko:"이 순서가 기본 순서가 됩니다." ~en:"It becomes the default order." ]
      in
      come_here order settings.keepers @ released Will settings @ default
  | Set (Set_default { order }) ->
      come_here order (List.filter (fun (k : keeper) -> k.follows_default) settings.keepers)
  | Put_keepers { keepers; _ } when Models_edit.moves_default settings keepers ->
      [
        Say.make ~ko:"기본 순서를 따르던 Keeper를 모두 이동하므로, 선택한 순서가 기본 순서가 됩니다."
          ~en:"All Keepers following the default move here, so this order becomes the default.";
      ]
      @ jobs_change (Models_rows.go_by_default settings)
  | Keep_aside _ -> [ Models_words.only_where_chosen ]
  | Set (Enable_account { enabled = false; _ }) ->
      [
        Say.make ~ko:"설정은 유지하고 호출만 중지합니다."
          ~en:"Settings are kept, and calls are paused.";
      ]
  | Put_keepers _
  | Set
      ( Rename_order _ | Set_spare _ | Set_context_cap _ | Describe_model _ | Forget_model _
      | Enable_account { enabled = true; _ }
      | Label_account _ | Limit_account _ | Disconnect_account _ | Enable_job _ | Limit_job _ )
  | Add_step _ | Change_step _ | Drop_values _ | Move_step _ | Remove_step _ | New_order _
  | Limit_order _ | Remove_order _ | Replace_model _ | Move_account _ | Put_in_order _
  | Start_from _ | Leave_default _ | Follow_default _ ->
      []

let loses settings choice line =
  left_behind settings choice line @ effort_goes settings choice line

let warnings settings choice line ~room ~height =
  let rec fit left shown = function
    | [] -> List.rev shown, []
    | sentence :: rest as pending ->
        let needed = height sentence in
        if needed > left then List.rev shown, pending
        else fit (left - needed) (sentence :: shown) rest
  in
  fit room []
    (Models_beyond.narrows settings choice line
     @ loses settings choice line
     @ Models_found.not_called settings choice line)

(* {1 A new order} *)

let limits = List.map (fun ({ limit; _ } : Models_choice.chosen) -> limit)

let limited typed =
  Models_choice.limit typed
  |> Option.map (fun count ->
         let count = Models_words.tokens count in
         Say.make
           ~ko:(Printf.sprintf "이 순서는 컨텍스트를 %s까지만 사용합니다." count)
           ~en:(Printf.sprintf "This order uses at most %s of context." count))
  |> Option.to_list

(* The two keys that make it differ only in who uses it. *)
let who_uses (settings : Wire_models.t) name =
  match settings.orders, settings.keepers with
  | [], [] ->
      [
        Say.make
          ~ko:
            "아직 Keeper가 없습니다. 따로 지정하지 않은 Keeper와 내부 작업은 모두 이 순서를 \
             사용하게 됩니다."
          ~en:
            "There is no Keeper yet. Every Keeper and internal job without a custom order \
             will use this order.";
      ]
  | [], _ :: _ ->
      [ Say.make ~ko:"모든 Keeper가 이 순서를 사용합니다." ~en:"Every Keeper uses this order." ]
  | _ :: _, [] -> []
  | _ :: _, _ :: _ ->
      let moved = Say.concat ~sep:" " (along settings (For_everybody name)) in
      [
        Say.make ~ko:"Enter로 만들면 Keeper는 지금 순서를 그대로 사용합니다."
          ~en:"With Enter, Keepers stay on the orders they use now.";
        Say.make ~ko:("*로 만들면 " ^ moved.ko) ~en:("With *, " ^ moved.en);
      ]

let ready settings ~(first : Models_choice.chosen) ~next =
  let name = Models_decision.new_name settings ~first:first.call.spec.model in
  let count = 1 + List.length next in
  limited (limits (first :: next))
  @ [
      Say.make
        ~ko:
          (Printf.sprintf "「%s」 순서를 모델 %d개로 만듭니다. 모델을 더 넣으려면 이름을 입력하세요."
             name count)
        ~en:
          (Printf.sprintf "Creates “%s” with %s. Type a name to add another." name
             (if count = 1 then "1 model" else Printf.sprintf "%d models" count));
    ]
  @ who_uses settings name

let choice settings (choice : Models_choice.t) line =
  let settled =
    match choice.purpose, Models_choice.caller choice line with
    | Describe _, _ | _, Some _ -> []
    | (Change _ | Add _ | New_order _ | Everywhere _), None ->
        settles (Models_items.service_of line)
  in
  let shared = Models_beyond.shared settings choice line in
  let step = step settings ~elsewhere:(shared <> []) in
  let reaches =
    match choice.purpose with
    | Change at ->
        Option.to_list (step at.owner at.step) @ followers settings [ at.owner ]
    | Add owner ->
        let count =
          match Models_edit.steps settings owner with
          | Ok steps -> List.length steps
          | Error _ -> 0
        in
        Option.to_list (step owner count) @ followers settings [ owner ]
    | New_order chosen ->
        let first =
          match chosen with
          | { call; _ } :: _ -> call.spec.model
          | [] -> Models_items.model_of line
        in
        let name = Models_decision.new_name settings ~first in
        let nth = List.length chosen + 1 in
        let becomes =
          Say.make
            ~ko:(Printf.sprintf "「%s」 순서의 %d번이 됩니다." name nth)
            ~en:(Printf.sprintf "Becomes number %d of “%s”." nth name)
        and next = Say.make ~ko:"다음 모델은 +로 추가합니다." ~en:"Add more with +." in
        limited (Models_choice.typed_limit choice line :: limits chosen)
        @ [ (if chosen = [] then Say.concat ~sep:" " [ becomes; next ] else becomes) ]
        @ who_uses settings name
    | Everywhere { service; model } -> replaced settings choice ~service ~model line
    | Describe _ -> []
  in
  shared @ settled @ reaches
