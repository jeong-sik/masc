open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Models_binding

let give_up = close ~ko:"취소" ~en:"Cancel"

(* {1 Choosing a model} *)

let no_context =
  Say.make ~ko:"200k, 1M, 262144처럼 입력해 주세요." ~en:"Enter a value such as 200k, 1M, or 262144."

let no_tools =
  Say.make ~ko:"도구 지원 여부를 Tab으로 선택해 주세요."
    ~en:"Press Tab to choose whether this model supports tools."

let ask_for choice edit = Models_store.ask_from (Some (Models_panel.Model choice)) (Change edit)

(* [save] has a change made. [then_] is what is open where there is nothing to save. *)
let choose settings (choice : Models_choice.t) ~save ~make ~then_ : act =
  match Models_decision.decide settings choice with
  | Save edit -> save edit
  | Make { first; next } -> make ~first ~next
  | Ask_first asked -> show (Model asked)
  | Same_as_now -> quiet then_
  | Nothing_chosen -> tell (Models_decision.why_nothing settings choice)
  | No_window -> tell no_context
  | No_tools ->
      (match choice.question with
       | Some { tools = Some false; _ } ->
           tell (Say.make
             ~ko:"Keeper에 도구 지원이 필요합니다. Tab으로 지원을 확인하거나 다른 모델을 선택하세요."
             ~en:"Keepers require tools. Confirm support with Tab or choose another model.")
       | Some { tools = (Some true | None); _ } | None -> tell no_tools)
  | No_images ->
      tell
        (Say.make ~ko:"이미지를 읽을 수 있는 모델인지 확인한 뒤 ←→로 선택해 주세요."
           ~en:"Confirm image input support with the arrow keys or choose another model.")

let choose_and_save settings choice =
  let make ~first ~next =
    ask_for choice
      (Models_decision.new_order settings ~first ~next ~for_everybody:(Models_choice.for_everybody choice))
  in
  choose settings choice ~save:(ask_for choice) ~make ~then_:Fun.id

let saves settings (choice : Models_choice.t) =
  let ko, en =
    match choice.purpose with
    | Change _ | Describe _ -> ("저장", "Save")
    | Add _ -> ("추가", "Add")
    | New_order { for_everybody = true; _ } -> ("모든 Keeper에 적용", "Apply to all Keepers")
    | New_order { for_everybody = false; _ } -> ("만들기", "Create")
    | Everywhere _ -> ("모두 바꾸기", "Replace all")
  in
  on ~key:Enter "Enter" ~ko ~en (choose_and_save settings choice)

(* The next model goes to the same list. A new order is saved with its last one. *)
let one_more settings (choice : Models_choice.t) =
  let next purpose = Models_panel.Model (Models_choice.start settings purpose) in
  let goes_on ~ko ~en ~then_ =
    let save edit t =
      let t, requests = ask_for choice edit t in
      (then_ t, requests)
    in
    let make ~first ~next:others =
      show (next (New_order { for_everybody = Models_choice.for_everybody choice; chosen = first :: others }))
    in
    [ on "+" ~ko ~en (choose settings choice ~save ~make ~then_) ]
  in
  match choice.purpose, Models_choice.current settings choice with
  | Add ((In_order _ | In_job _) as owner), Some _ ->
      goes_on ~ko:"저장하고 하나 더" ~en:"Save and add another"
        ~then_:(Models_store.show (next (Add owner)))
  | New_order _, Some _ -> goes_on ~ko:"모델 하나 더" ~en:"One more model" ~then_:Fun.id
  | (Add (In_order _ | In_job _) | New_order _), None
  | Add (In_seat _), _
  | (Change _ | Everywhere _ | Describe _), _ ->
      []

let review_remaining choice =
  match Models_choice.remaining_order choice with
  | None -> []
  | Some kept ->
      [ on ~key:Tab "Tab" ~ko:"남은 순서 확인" ~en:"Review remaining order"
          (change (Models_panel.Model kept)) ]

let take_back (choice : Models_choice.t) =
  match choice.purpose, choice.query with
  | New_order { chosen = _ :: _; _ }, "" ->
      [ pair "Backspace" ~ko:"마지막 모델 제거" ~en:"Remove last model" [] ]
  | New_order _, _ | (Change _ | Add _ | Everywhere _ | Describe _), _ -> []

let turns settings (choice : Models_choice.t) line =
  let turn turned = change (Models_panel.Model (turned choice)) in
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
        [ on ~key:Tab "Tab" ~ko:"요청 옵션" ~en:"Request options" (turn Models_choice.turn_values) ]
  in
  manners @ accounts @ values

(* Has the server of the account say which models it has. *)
let look_further (settings : Wire_models.t) choice (account : account) listing =
  let ko, en =
    match (listing : Models_items.listing option) with
    | None -> ("더 찾기", "Find more")
    | Some (Asked _ | Checking_settings _ | Answered _ | Not_answered _) -> ("다시 찾기", "Look again")
  in
  let ask : act =
   fun t ->
    match Models_store.before_listing t with
    | Some wait -> wait
    | None ->
        let request = Wire_model_listing.prepare ~revision:settings.revision ~account:account.name in
        let choice = Models_choice.ask_account settings ~request choice in
        (Models_store.change (Model choice) t, [ Models_request.List_models request ])
  in
  on ~key:Enter "Enter" ~ko ~en ask

let model settings (choice : Models_choice.t) =
  let line = Models_choice.current settings choice in
  match choice.question, Models_choice.under_cursor settings choice with
  | None, Some (More { account; listing; _ }) -> (
      match listing with
      | Some (Asked _) -> [ give_up ]
      | Some (Checking_settings _) ->
          let refresh t = Option.value ~default:(t, []) (Models_store.before_listing t) in
          [ on ~key:Enter "Enter" ~ko:"설정 확인" ~en:"Check settings" refresh; give_up ]
      | Some (Answered _ | Not_answered _) | None ->
          if Option.is_some (Wire_models.unread settings) then [ give_up ]
          else [ look_further settings choice account listing; give_up ])
  | None, (Some (Line _) | None) ->
      List.concat
        [
          [ saves settings choice ];
          Option.fold ~none:[] ~some:(turns settings choice) line;
          one_more settings choice;
          review_remaining choice;
          take_back choice;
          [ give_up ];
        ]
  | Some _, _ ->
      let when_editable (ability : Models_decision.ability option) binding =
        match ability with
        | Some (Not_known | Has_to_have) -> [ binding ]
        | Some Its_own | None -> []
      in
      let known ability = Option.map (ability settings choice) line in
      let tools =
        on ~key:Tab "Tab" ~ko:"도구" ~en:"Tools"
          (change (Model (Models_choice.turn_tools choice)))
      in
      let images =
        let turn by = change (Model (Models_choice.turn_images settings by choice)) in
        pair "←→" ~ko:"이미지 읽기" ~en:"Images" [ (Left, turn (-1)); (Right, turn 1) ]
      in
      let back =
        match choice.purpose with
        | Describe _ -> give_up
        | Change _ | Add _ | New_order _ | Everywhere _ ->
            on ~key:Escape "Esc" ~ko:"다른 모델 선택" ~en:"Choose another model"
              (show (Model (Models_choice.stop_asking choice)))
      in
      List.concat
        [
          [ saves settings choice ];
          when_editable (known Models_decision.tools) tools;
          when_editable (known Models_decision.images) images;
          one_more settings choice;
          [ back ];
        ]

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
        on ~key:Tab "Tab" ~ko:"복수 선택" ~en:"Select multiple"
          (change (Keepers { finder with subject = { order; marked }; chosen }))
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
           saves ~ko:"여기로 옮기고 삭제" ~en:"Move here and delete"
             (Remove_order { order = removed; keepers_to = Some order.name }))

(* {1 A line of the screen} *)

let find settings (finder : Models_find.t) =
  match Models_find.current settings finder with
  | None -> [ give_up ]
  | Some { leads = Goes_to row; _ } ->
      let go t = Models_store.go_to (Line row) (Models_store.close t) in
      [ on ~key:Enter "Enter" ~ko:"여기로 이동" ~en:"Go here" (quiet go); give_up ]
  | Some { leads = Replaces { service; model }; _ } ->
      let replace = Models_choice.start settings (Everywhere { service; model }) in
      [ on ~key:Enter "Enter" ~ko:"이 모델 바꾸기" ~en:"Replace this one" (show (Model replace)); give_up ]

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
        on ~key:Enter "Enter" ~ko:"선택" ~en:"Select" (does settings item);
        close ~ko:"닫기" ~en:"Close";
      ]

let value settings (value : Models_value.t) ~opened_with text =
  let saves =
    match Models_value.read settings value ~opened_with text with
    | Same -> quiet Models_store.close
    | Change edit ->
        Models_store.ask_from (Some (Value { value; text; opened_with })) (Change edit)
    | Unreadable why -> tell why
  in
  [ on ~key:Enter "Enter" ~ko:"저장" ~en:"Save" saves; give_up ]

let bindings store settings : Models_panel.t -> Models_binding.t list = function
  | Model choice -> model settings choice
  | Keepers finder -> keepers settings finder
  | Orders finder -> orders settings finder
  | Find finder -> find settings finder
  | Menu { row; chosen } -> menu settings row chosen
  | Value { value = which; text; opened_with } -> value settings which ~opened_with text
  | Connect connect -> Models_connect_keys.connect settings connect
  | Get_in { entry; behind } -> Models_connect_keys.get_in settings entry ~behind
  | Joining _ -> [ close ~ko:"닫기" ~en:"Close" ]
  | Check check -> Models_check_keys.check store settings check
  | Disconnect { account; cost } -> Models_check_keys.disconnect ~account cost
  | Remove_login { kept; behind; attempt } ->
      Models_connect_keys.remove_login kept ~behind ~attempt

(* {1 Writing and moving} *)

let rewritten settings write (panel : Models_panel.t) : Models_panel.t =
  match panel with
  | Keepers finder ->
      Keepers
        (Models_panel.from_first_keeper settings { finder with query = write finder.query })
  | Orders finder ->
      Orders
        (Models_panel.from_first_order settings { finder with query = write finder.query })
  | Find finder -> Find (Models_find.write settings write finder)
  | Value value -> Value { value with text = write value.text }
  | Model _ | Menu _ | Connect _ | Get_in _ | Joining _ | Check _ | Disconnect _
  | Remove_login _ ->
      panel

let type_text settings text : Models_panel.t -> Models_panel.t = function
  | Model choice -> Model (Models_choice.type_text text choice)
  | Connect connect -> Connect (Models_connect.type_text text connect)
  | Get_in { entry; behind } -> Get_in { entry = Models_entry.type_text text entry; behind }
  | ( Keepers _ | Orders _ | Find _ | Value _ | Menu _ | Joining _ | Check _ | Disconnect _
    | Remove_login _ ) as panel ->
      rewritten settings (fun before -> before ^ text) panel

let paste settings text : Models_panel.t -> Models_panel.t = function
  | Connect connect -> Connect (Models_connect.paste text connect)
  | Get_in { entry; behind } -> Get_in { entry = Models_entry.paste text entry; behind }
  | ( Model _ | Keepers _ | Orders _ | Find _ | Value _ | Menu _ | Joining _ | Check _ | Disconnect _
    | Remove_login _ ) as panel ->
      type_text settings text panel

let backspace settings : Models_panel.t -> Models_panel.t = function
  | Model choice -> Model (Models_choice.backspace choice)
  | Connect connect -> Connect (Models_connect.backspace connect)
  | Get_in { entry; behind } -> Get_in { entry = Models_entry.backspace entry; behind }
  | ( Keepers _ | Orders _ | Find _ | Value _ | Menu _ | Joining _ | Check _ | Disconnect _
    | Remove_login _ ) as panel ->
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
  | Find finder -> Find (Models_find.move settings by finder)
  | Menu { row; chosen } ->
      let items = Models_panel.menu settings row in
      Menu { row; chosen = Models_pick.move Models_panel.item_does by chosen items }
  | Connect connect -> Connect (Models_connect.move settings by connect)
  | Check check -> Check (Models_check.move by check)
  | Disconnect { account; cost = Steps { steps; cursor; is_changed } } ->
      let cursor = Int.max 0 (Int.min (List.length steps - 1) (cursor + by)) in
      Disconnect { account; cost = Steps { steps; cursor; is_changed } }
  | ( Value _ | Get_in _ | Joining _
    | Disconnect { cost = Whole_orders _; _ }
    | Remove_login _ ) as panel ->
      panel
