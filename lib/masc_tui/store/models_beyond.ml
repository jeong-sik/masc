open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

(* {1 What is written down of the model} *)

type fact = Size | Tools | Efforts | Images

let said_anew settings choice line =
  match Models_decision.facts settings choice line with
  | None -> []
  | Some ({ size; uses_tools; takes_efforts; reads_images } : Models_decision.facts) ->
      let model = Models_items.model_of line in
      let offer =
        List.find_opt
          (fun (o : offer) -> String.equal o.model model)
          (Models_items.service_of line).offers
      in
      let now says = Option.bind offer says in
      let is_new fact said now = if Option.is_some said && said <> now then [ fact ] else [] in
      List.concat
        [
          (* While it is asked for, it is about to be another one. *)
          (if Option.is_none size then [ Size ]
           else is_new Size size (now (fun (o : offer) -> o.window)));
          is_new Tools uses_tools (now (fun (o : offer) -> Some o.takes_tools));
          is_new Efforts takes_efforts (now (fun (o : offer) -> o.efforts));
          is_new Images reads_images (now (fun (o : offer) -> o.takes_images));
        ]

let named = function
  | Size -> Say.make ~ko:"컨텍스트 크기" ~en:"context size"
  | Tools -> Say.make ~ko:"도구 쓰기" ~en:"tools"
  | Efforts -> Say.make ~ko:"받는 추론 강도" ~en:"the efforts it takes"
  | Images -> Say.make ~ko:"그림 읽기" ~en:"images"

let places steps =
  Models_words.places
    (List.map (fun ({ owner; step; _ } : Models_edit.at) -> Models_words.step_of owner step) steps)

let shared settings (choice : Models_choice.t) line =
  let service = (Models_items.service_of line).name and model = Models_items.model_of line in
  let steps = Models_edit.steps_calling settings ~service ~model in
  let go_along steps =
    match said_anew settings choice line, steps with
    | [], _ | _ :: _, [] -> []
    | (_ :: _ as facts), _ :: _ ->
        let facts = Say.concat ~sep:", " (List.map named facts) and places = places steps in
        [
          Say.make
            ~ko:
              (Printf.sprintf "%s 모델에 적는 값(%s)은 %s에도 들어갑니다." model facts.ko places.ko)
            ~en:
              (Printf.sprintf "What is written down of %s (%s) goes for %s too." model facts.en
                 places.en);
        ]
  in
  match choice.purpose with
  | Add _ | First_of _ -> go_along steps
  | Change here ->
      let is_here (at : Models_edit.at) =
        at.owner = here.owner && Models_edit.place settings here = Some at.step
      in
      go_along (List.filter (fun at -> not (is_here at)) steps)
  (* All of them change, and the choice says so. *)
  | Everywhere given_up
    when String.equal given_up.service service && String.equal given_up.model model ->
      []
  | Everywhere _ -> go_along steps
  | Describe _ -> (
      match steps with
      | [] -> []
      | _ :: _ ->
          let places = places steps in
          [
            Say.make
              ~ko:(Printf.sprintf "이 모델을 부르는 %s에 들어갑니다." places.ko)
              ~en:(Printf.sprintf "It goes for %s, which call this model." places.en);
          ])

(* {1 How much an order reads at once} *)

type narrowed = { order : string; from : int; to_ : int }

(* Every digit makes another number, and only the last one is meant. *)
let is_being_typed (choice : Models_choice.t) line =
  match choice.question with
  | None -> false
  | Some { window; _ } ->
      not (String.equal window (Models_choice.said_so_far choice line).window)

let size_of settings choice (line : Models_items.line) =
  if is_being_typed choice line then None
  else
    match Models_decision.facts settings choice line, line with
    | Some ({ size; _ } : Models_decision.facts), _ -> size
    | None, Offered { offer; _ } -> offer.window
    | None, Listed { model; _ } -> model.window
    | None, Written _ -> None

(* The server makes nothing of an account that is off, so a step that calls none
   that is on has no size and holds its order back by nothing. *)
let is_called (service : service) accounts =
  let asked = Option.value ~default:(Models_edit.account_order service) accounts in
  List.exists (fun (a : account) -> a.enabled && List.mem a.name asked) service.accounts

let limit_of (settings : Wire_models.t) (order : order) =
  match order.context_limit with
  | Some _ as its_own -> its_own
  | None -> settings.context_cap

let within settings order size =
  Option.fold ~none:size ~some:(Int.min size) (limit_of settings order)

let least = function
  | [] -> None
  | first :: rest -> Some (List.fold_left Int.min first rest)

let drop_to (order : order) windows =
  match order.window, least (List.filter_map Fun.id windows) with
  | Some from, Some to_ when to_ < from -> Some { order = order.name; from; to_ }
  | (Some _ | None), (Some _ | None) -> None

let narrowed (settings : Wire_models.t) (choice : Models_choice.t) line =
  let service = Models_items.service_of line and model = Models_items.model_of line in
  let calls ~service ~model (step : step) =
    String.equal step.spec.service service && String.equal step.spec.model model
  in
  let size = size_of settings choice line in
  let is_new_size = List.mem Size (said_anew settings choice line) in
  let caller = Models_choice.caller choice line in
  let of_order (order : order) =
    let chosen accounts =
      if is_called service accounts then Option.map (within settings order) size else None
    in
    let is_here owner = owner = In_order order.name in
    let afterwards index (step : step) =
      match choice.purpose with
      | Change at when is_here at.owner && Models_edit.place settings at = Some index ->
          chosen caller
      | Everywhere given_up when calls ~service:given_up.service ~model:given_up.model step ->
          (* The accounts of a step stay while the service does. *)
          chosen
            (if String.equal given_up.service service.name then step.spec.accounts else None)
      | Change _ | Everywhere _ | Add _ | First_of _ | Describe _ ->
          if is_new_size && calls ~service:service.name ~model step then
            chosen step.spec.accounts
          else step.window
    in
    let added =
      match choice.purpose with
      | Add owner when is_here owner -> [ chosen caller ]
      | Add _ | Change _ | First_of _ | Everywhere _ | Describe _ -> []
    in
    drop_to order (List.mapi afterwards order.steps @ added)
  in
  List.filter_map of_order settings.orders

let order_named (settings : Wire_models.t) name =
  List.find_opt (fun (o : order) -> String.equal o.name name) settings.orders

let narrowed_by_adding settings ~order ~size =
  Option.bind (order_named settings order) (fun (o : order) ->
      let windows = List.map (fun (step : step) -> step.window) o.steps in
      drop_to o (Option.map (within settings o) size :: windows))

let narrowed_since (before : Wire_models.t) (settings : Wire_models.t) =
  let of_order (order : order) =
    Option.bind (order_named before order.name) (fun was -> drop_to was [ order.window ])
  in
  List.filter_map of_order settings.orders

let shows { from; to_; order = _ } =
  not (String.equal (Models_words.tokens from) (Models_words.tokens to_))

let drop { from; to_; order = _ } =
  Say.make
    ~ko:(Printf.sprintf "%s에서 %s" (Models_words.tokens from) (Models_words.to_tokens to_))
    ~en:(Printf.sprintf "from %s to %s" (Models_words.tokens from) (Models_words.tokens to_))

type tense = Will | Did

let fall tense ~is_many =
  match tense with
  | Will -> Say.make ~ko:"줄어듭니다" ~en:(if is_many then "drop" else "drops")
  | Did -> Say.make ~ko:"줄었습니다" ~en:"dropped"

let one tense ~(who : Say.t) it =
  let drop = drop it and fall = fall tense ~is_many:false in
  Say.make
    ~ko:(Printf.sprintf "%s의 컨텍스트가 %s %s." who.ko drop.ko fall.ko)
    ~en:(Printf.sprintf "%s %s %s of context." who.en fall.en drop.en)

let whole tense = one tense ~who:(Say.make ~ko:"순서 전체" ~en:"The whole order")

let in_words tense ~is_here narrowed =
  let here, others =
    List.partition (fun it -> is_here it.order) (List.filter shows narrowed)
  in
  let named it = Models_words.quoted (Say.literal it.order) in
  let others =
    match others with
    | [] -> []
    | [ it ] ->
        let name = named it in
        [ one tense ~who:(Say.make ~ko:(name.ko ^ " 순서") ~en:name.en) it ]
    | _ :: _ :: _ ->
        let count = List.length others and fall = fall tense ~is_many:true in
        let each =
          Models_words.places
            (List.map (fun it -> Say.concat ~sep:" " [ named it; drop it ]) others)
        in
        [
          Say.make
            ~ko:(Printf.sprintf "순서 %d개의 컨텍스트가 %s: %s." count fall.ko each.ko)
            ~en:(Printf.sprintf "%d orders %s in context: %s." count fall.en each.en);
        ]
  in
  List.map (whole tense) here @ others

let narrows_by_adding settings ~order ~size =
  narrowed_by_adding settings ~order ~size
  |> Option.to_list |> List.filter shows
  |> List.map (whole Will)

let narrows settings (choice : Models_choice.t) line =
  let is_here order =
    match choice.purpose with
    | Change { owner; _ } | Add owner -> owner = In_order order
    | First_of _ | Everywhere _ | Describe _ -> false
  in
  in_words Will ~is_here (narrowed settings choice line)

(* Whoever writes a size down knows that the order reads as much. *)
let is_as_written (edit : Models_edit.t) order =
  match edit with
  | Limit_order { order = limited; tokens = Some _ } -> String.equal limited order
  | Set (Set_context_cap { tokens = Some _ }) -> true
  | Set
      ( Set_context_cap { tokens = None }
      | Rename_order _ | Set_default _ | Set_spare _ | Describe_model _ | Forget_model _
      | Enable_account _ | Label_account _ | Limit_account _ | Disconnect_account _
      | Enable_job _ | Limit_job _ )
  | Limit_order { tokens = None; _ }
  | Add_step _ | Change_step _ | Drop_values _ | Move_step _ | Remove_step _ | New_order _
  | Remove_order _ | Put_keepers _ | For_everybody _ | Replace_model _ | Move_account _
  | Keep_aside _ | Put_in_order _ | Start_from _ | Leave_default _ | Follow_default _ ->
      false

let has_narrowed (edit : Models_edit.t) ~before settings =
  let is_here order =
    match edit with
    | Add_step { owner; _ } | Change_step { at = { owner; _ }; _ } -> owner = In_order order
    | Set _ | Drop_values _ | Move_step _ | Remove_step _ | New_order _ | Limit_order _
    | Remove_order _ | Put_keepers _ | For_everybody _ | Replace_model _ | Move_account _
    | Keep_aside _ | Put_in_order _ | Start_from _ | Leave_default _ | Follow_default _ ->
        false
  in
  narrowed_since before settings
  |> List.filter (fun it -> not (is_as_written edit it.order))
  |> in_words Did ~is_here

let narrowed_by_an_account ~before settings =
  in_words Did ~is_here:(fun _ -> false) (narrowed_since before settings)
