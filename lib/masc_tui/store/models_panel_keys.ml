open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Models_binding

let give_up = close ~ko:"그만두기" ~en:"Cancel"

(* {1 Choosing a model} *)

let no_model = Say.make ~ko:"맞는 모델이 없습니다." ~en:"No model matches."

let no_context =
  Say.make ~ko:"200k, 1M, 262144 처럼 적어 주세요." ~en:"Write it like 200k, 1M or 262144."

let no_tools =
  Say.make ~ko:"도구를 쓰는 모델인지 Tab으로 골라 주세요."
    ~en:"Press Tab to say whether it uses tools."

(* Saves what was chosen. [then_] is what is open after it. *)
let choose settings (choice : Models_choice.t) ~then_ : act =
  match Models_decision.decide settings choice with
  | Save edit ->
      fun t ->
        let t, requests =
          Models_store.ask_from (Some (Model choice)) (Change edit) t
        in
        (then_ t, requests)
  | Ask_first asked -> show (Model asked)
  | Same_as_now -> quiet then_
  | Nothing_chosen -> tell no_model
  | No_window -> tell no_context
  | No_tools -> tell no_tools

(* The list the next model goes to, when one more can follow this one. *)
let next_owner settings (choice : Models_choice.t) =
  match choice.purpose, Models_choice.current settings choice with
  | Add (In_order _ | In_job _ as owner), Some _ -> Some owner
  | First_of named, Some line ->
      Some (Wire_models_write.In_order (Models_decision.new_name settings named line))
  | (Add (In_order _ | In_job _) | First_of _), None
  | Add (In_seat _), _
  | (Change _ | Everywhere _ | Describe _), _ ->
      None

let saves settings (choice : Models_choice.t) =
  let ko, en =
    match choice.purpose with
    | Change _ | Describe _ -> ("저장", "Save")
    | Add _ -> ("더하기", "Add")
    | First_of _ -> ("만들기", "Make it")
    | Everywhere _ -> ("모두 바꾸기", "Replace all")
  in
  on ~key:Enter "Enter" ~ko ~en (choose settings choice ~then_:Fun.id)

let one_more settings choice =
  match next_owner settings choice with
  | None -> []
  | Some owner ->
      let next = Models_panel.Model (Models_choice.start settings (Add owner)) in
      [
        on "+" ~ko:"저장하고 하나 더" ~en:"Save and add another"
          (choose settings choice ~then_:(Models_store.show next));
      ]

let turns settings (choice : Models_choice.t) line =
  let turn change = show (Models_panel.Model (change choice)) in
  let manners =
    match Models_choice.manners choice line with
    | [] | [ _ ] -> []
    | _ :: _ :: _ as manners ->
        let { Say.ko; en } = Models_choice.names_manner manners in
        [
          pair "←→" ~ko ~en
            [
              (Left, turn (Models_choice.turn_manner settings (-1)));
              (Right, turn (Models_choice.turn_manner settings 1));
            ];
        ]
  in
  let accounts =
    match Models_choice.callers choice line with
    | [] | [ _ ] -> []
    | _ :: _ :: _ ->
        [
          pair "Tab" ~ko:"계정" ~en:"Account"
            [
              (Tab, turn (Models_choice.turn_accounts settings 1));
              (Back_tab, turn (Models_choice.turn_accounts settings (-1)));
            ];
        ]
  in
  let values =
    match Models_choice.values settings choice line with
    | [] -> []
    | _ :: _ ->
        [ on ~key:Tab "Tab" ~ko:"보내는 값" ~en:"Sent along" (turn Models_choice.turn_values) ]
  in
  manners @ accounts @ values

(* Has the server of the account say which models it has. *)
let look_further settings choice (account : account) listing =
  let ko, en =
    match (listing : Models_items.listing option) with
    | None -> ("더 찾기", "Find more")
    | Some (Asked | Answered _ | Not_answered _) -> ("다시 찾기", "Look again")
  in
  let ask : act =
   fun t ->
    let choice = Models_choice.ask_account settings ~account:account.name choice in
    ( Models_store.show (Model choice) t
    , [ Models_request.List_models { account = account.name } ] )
  in
  on ~key:Enter "Enter" ~ko ~en ask

let model settings (choice : Models_choice.t) =
  let line = Models_choice.current settings choice in
  match choice.question, Models_choice.under_cursor settings choice with
  | None, Some (More { account; listing; _ }) ->
      [ look_further settings choice account listing; give_up ]
  | None, (Some (Line _) | None) ->
      List.concat
        [
          [ saves settings choice ];
          Option.fold ~none:[] ~some:(turns settings choice) line;
          one_more settings choice;
          [ give_up ];
        ]
  | Some _, _ ->
      let tools =
        match Option.map (Models_decision.tools settings choice) line with
        | Some Not_known ->
            [
              on ~key:Tab "Tab" ~ko:"도구" ~en:"Tools"
                (show (Model (Models_choice.turn_tools choice)));
            ]
        | Some (Its_own | Has_to_have) | None -> []
      in
      let back =
        match choice.purpose with
        | Describe _ -> give_up
        | Change _ | Add _ | First_of _ | Everywhere _ ->
            on ~key:Escape "Esc" ~ko:"다른 모델 고르기" ~en:"Choose another model"
              (show (Model (Models_choice.stop_asking choice)))
      in
      (saves settings choice :: tools) @ one_more settings choice @ [ back ]

(* {1 Keepers and orders} *)

let current items cursor =
  let last = List.length items - 1 in
  List.nth_opt items (Int.max 0 (Int.min last cursor))

let keepers (settings : Wire_models.t)
    (finder : Models_panel.keepers_of Models_panel.finder) =
  let { Models_panel.order; marked } = finder.subject in
  match
    current (Models_panel.keepers settings finder) finder.cursor, marked, settings.orders
  with
  | None, [], _ | _, _, [] -> [ close ~ko:"닫기" ~en:"Close" ]
  | keeper, marked, _ :: _ ->
      let names =
        match marked, keeper with
        | [], Some (keeper : keeper) -> [ keeper.name ]
        | marked, _ -> marked
      in
      let mark (keeper : keeper) =
        let is_marked = List.mem keeper.name marked in
        let marked =
          if is_marked then List.filter (fun name -> not (String.equal name keeper.name)) marked
          else marked @ [ keeper.name ]
        in
        let cursor = finder.cursor + 1 in
        on ~key:Tab "Tab" ~ko:"여럿 고르기" ~en:"Choose several"
          (show (Keepers { finder with subject = { order; marked }; cursor }))
      in
      List.concat
        [
          [
            on ~key:Enter "Enter" ~ko:"다른 순서로 옮기기" ~en:"Move to another order"
              (show (Models_panel.find_order settings ~from:order (Keepers_go names)));
          ];
          Option.to_list (Option.map mark keeper);
          [ close ~ko:"닫기" ~en:"Close" ];
        ]

let orders settings (finder : Models_panel.orders_for Models_panel.finder) =
  match current (Models_panel.orders settings finder) finder.cursor with
  | None -> [ give_up ]
  | Some (order : order) ->
      let saves ~ko ~en edit =
        [
          on ~key:Enter "Enter" ~ko ~en
            (Models_store.ask_from (Some (Orders finder)) (Change edit));
          give_up;
        ]
      in
      (match finder.subject with
       | Keepers_go keepers ->
           saves ~ko:"여기로 옮기기" ~en:"Move here"
             (Put_keepers { keepers; order = order.name })
       | Users_go removed ->
           saves ~ko:"여기로 옮기고 지우기" ~en:"Move here and remove"
             (Remove_order { order = removed; keepers_to = Some order.name }))

(* {1 A menu and a value} *)

let does settings (item : Models_panel.item) : act =
  match item.does with
  | Save edit -> fun t -> save edit (Models_store.close t)
  | Write value -> show (Models_panel.write settings value)
  | Remove order -> fun t -> remove_order settings order (Models_store.close t)

let menu settings row cursor =
  match current (Models_panel.menu settings row) cursor with
  | None -> [ close ~ko:"닫기" ~en:"Close" ]
  | Some item ->
      [
        on ~key:Enter "Enter" ~ko:"고르기" ~en:"Choose" (does settings item);
        close ~ko:"닫기" ~en:"Close";
      ]

let value settings (value : Models_value.t) text =
  let saves =
    match Models_value.read settings value text with
    | Same -> quiet Models_store.close
    | Change edit -> Models_store.ask_from (Some (Value { value; text })) (Change edit)
    | Named named -> show (Model (Models_choice.start settings (First_of named)))
    | Unreadable why -> tell why
  in
  let ko, en =
    match value with
    | Name_of_new_order -> ("첫 모델 고르기", "Choose its first model")
    | Name_of_order _ | Context_of_order _ | Context_of_every_order
    | Label_of_account _ | Calls_of_account _ | Answer_of_job _ ->
        ("저장", "Save")
  in
  [ on ~key:Enter "Enter" ~ko ~en saves; give_up ]

let bindings store settings : Models_panel.t -> Models_binding.t list = function
  | Model choice -> model settings choice
  | Keepers finder -> keepers settings finder
  | Orders finder -> orders settings finder
  | Menu { row; cursor } -> menu settings row cursor
  | Value { value = which; text } -> value settings which text
  | Connect connect -> Models_connect_keys.connect settings connect
  | Get_in { entry; behind } -> Models_connect_keys.get_in settings entry ~behind
  | Check check -> Models_check_keys.check store settings check
  | Disconnect { account; cost } -> Models_check_keys.disconnect ~account cost
  | Remove_login { kept; behind; is_sent } ->
      Models_connect_keys.remove_login kept ~behind ~is_sent

(* {1 Writing and moving} *)

let on_query (finder : 'a Models_panel.finder) query =
  { finder with query; cursor = 0 }

let type_text text : Models_panel.t -> Models_panel.t = function
  | Model choice -> Model (Models_choice.type_text text choice)
  | Keepers finder -> Keepers (on_query finder (finder.query ^ text))
  | Orders finder -> Orders (on_query finder (finder.query ^ text))
  | Value { value; text = before } -> Value { value; text = before ^ text }
  | Connect connect -> Connect (Models_connect.type_text text connect)
  | Get_in { entry; behind } -> Get_in { entry = Models_entry.type_text text entry; behind }
  | (Menu _ | Check _ | Disconnect _ | Remove_login _) as panel -> panel

let backspace : Models_panel.t -> Models_panel.t = function
  | Model choice -> Model (Models_choice.backspace choice)
  | Keepers finder -> Keepers (on_query finder (Models_words.without_last finder.query))
  | Orders finder -> Orders (on_query finder (Models_words.without_last finder.query))
  | Value { value; text } -> Value { value; text = Models_words.without_last text }
  | Connect connect -> Connect (Models_connect.backspace connect)
  | Get_in { entry; behind } -> Get_in { entry = Models_entry.backspace entry; behind }
  | (Menu _ | Check _ | Disconnect _ | Remove_login _) as panel -> panel

let move settings by : Models_panel.t -> Models_panel.t =
  let within items cursor =
    Int.max 0 (Int.min (List.length items - 1) (cursor + by))
  in
  function
  | Model choice -> Model (Models_choice.move settings by choice)
  | Keepers finder ->
      let items = Models_panel.keepers settings finder in
      Keepers { finder with cursor = within items finder.cursor }
  | Orders finder ->
      let items = Models_panel.orders settings finder in
      Orders { finder with cursor = within items finder.cursor }
  | Menu { row; cursor } ->
      Menu { row; cursor = within (Models_panel.menu settings row) cursor }
  | Connect connect -> Connect (Models_connect.move settings by connect)
  | Check check -> Check (Models_check.move by check)
  | (Value _ | Get_in _ | Disconnect _ | Remove_login _) as panel -> panel
