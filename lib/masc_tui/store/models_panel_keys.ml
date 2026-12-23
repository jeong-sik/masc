open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Models_binding

let close ~ko ~en = on ~key:Escape "Esc" ~ko ~en (quiet Models_store.close)
let give_up = close ~ko:"그만두기" ~en:"Cancel"

(* {1 Choosing a model} *)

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
        let t, requests = Models_store.save_from (Model choice) edit t in
        (then_ t, requests)
  | Ask_first asked -> show (Model asked)
  | Same_as_now -> quiet then_
  | Nothing_chosen -> tell (Models_decision.why_nothing settings choice)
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

let model settings (choice : Models_choice.t) =
  let line = Models_choice.current settings choice in
  match choice.question with
  | None ->
      List.concat
        [
          [ saves settings choice ];
          Option.fold ~none:[] ~some:(turns settings choice) line;
          one_more settings choice;
          [ give_up ];
        ]
  | Some _ ->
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

let keepers (settings : Wire_models.t)
    (finder : Models_panel.keepers_of Models_panel.finder) =
  let { Models_panel.order; marked } = finder.subject in
  let items = Models_panel.keepers settings finder in
  match
    Models_pick.item Models_panel.keeper_name finder.chosen items, marked, settings.orders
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
        let chosen = Models_pick.move Models_panel.keeper_name 1 finder.chosen items in
        on ~key:Tab "Tab" ~ko:"여럿 고르기" ~en:"Choose several"
          (show (Keepers { finder with subject = { order; marked }; chosen }))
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
  match
    Models_pick.item Models_panel.order_name finder.chosen
      (Models_panel.orders settings finder)
  with
  | None -> [ give_up ]
  | Some (order : order) ->
      let saves ~ko ~en edit =
        [
          on ~key:Enter "Enter" ~ko ~en (Models_store.save_from (Orders finder) edit);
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

let menu settings row chosen =
  match
    Models_pick.item Models_panel.item_does chosen (Models_panel.menu settings row)
  with
  | None -> [ close ~ko:"닫기" ~en:"Close" ]
  | Some item ->
      [
        on ~key:Enter "Enter" ~ko:"고르기" ~en:"Choose" (does settings item);
        close ~ko:"닫기" ~en:"Close";
      ]

let value settings (value : Models_value.t) ~opened_with text =
  let saves =
    match Models_value.read settings value ~opened_with text with
    | Same -> quiet Models_store.close
    | Change edit -> Models_store.save_from (Value { value; text; opened_with }) edit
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

let bindings settings : Models_panel.t -> Models_binding.t list = function
  | Model choice -> model settings choice
  | Keepers finder -> keepers settings finder
  | Orders finder -> orders settings finder
  | Menu { row; chosen } -> menu settings row chosen
  | Value { value = which; text; opened_with } -> value settings which ~opened_with text

(* {1 Writing and moving} *)

let rewritten settings write (panel : Models_panel.t) : Models_panel.t =
  match panel with
  | Keepers finder ->
      Keepers
        (Models_panel.from_first_keeper settings { finder with query = write finder.query })
  | Orders finder ->
      Orders
        (Models_panel.from_first_order settings { finder with query = write finder.query })
  | Value value -> Value { value with text = write value.text }
  | Model _ | Menu _ -> panel

let type_text settings text : Models_panel.t -> Models_panel.t = function
  | Model choice -> Model (Models_choice.type_text text choice)
  | (Keepers _ | Orders _ | Value _ | Menu _) as panel ->
      rewritten settings (fun before -> before ^ text) panel

let backspace settings : Models_panel.t -> Models_panel.t = function
  | Model choice -> Model (Models_choice.backspace choice)
  | (Keepers _ | Orders _ | Value _ | Menu _) as panel ->
      rewritten settings Models_words.without_last panel

let move settings by : Models_panel.t -> Models_panel.t = function
  | Model choice -> Model (Models_choice.move settings by choice)
  | Keepers finder ->
      let items = Models_panel.keepers settings finder in
      let chosen = Models_pick.move Models_panel.keeper_name by finder.chosen items in
      Keepers { finder with chosen }
  | Orders finder ->
      let items = Models_panel.orders settings finder in
      let chosen = Models_pick.move Models_panel.order_name by finder.chosen items in
      Orders { finder with chosen }
  | Menu { row; chosen } ->
      let items = Models_panel.menu settings row in
      Menu { row; chosen = Models_pick.move Models_panel.item_does by chosen items }
  | Value _ as value -> value
