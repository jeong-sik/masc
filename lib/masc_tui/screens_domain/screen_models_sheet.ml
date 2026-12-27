open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Screen_models_line
open Screen_models_window
module T = Screen_models_text

(* What a change does besides what its name says. *)
let along view edit =
  let loses =
    Models_movers.will_lose view.settings edit
    |> Option.map (fun lost : Models_sentence.t ->
           { urgent = true; says = Models_movers.says Will lost })
    |> Option.to_list
  in
  let others =
    Models_reach.along view.settings edit
    |> List.map (fun says : Models_sentence.t -> { urgent = false; says })
  in
  sentences view ~most:5 (loses @ others)

(* {1 Keepers} *)

let most_reasons = 7
let mark_width = 2

let keepers view (finder : Models_panel.keepers_of Models_panel.finder) =
  let keepers = Models_panel.keepers view.settings finder in
  let names = column ~least:12 ~most:28 (List.map (fun (k : keeper) -> k.name) keepers) in
  let on_none = say view ~ko:"순서 없음" ~en:"no order" in
  let orders =
    column ~least:6 ~most:20
      (List.map (fun (k : keeper) -> Option.value k.order ~default:on_none) keepers)
  in
  let item (keeper : keeper) =
    let is_marked = List.mem keeper.name finder.subject.marked in
    let order =
      match keeper.order with
      | Some order -> T.cell Soft orders order
      | None -> T.cell Resting orders on_none
    in
    let model =
      match keeper.next with
      | None when Option.is_none keeper.order ->
          T.text Bad (say view ~ko:"아직 모델이 없습니다" ~en:"No model yet")
      | None when Option.is_some (Models_rows.halt view.settings) ->
          T.text Bad (say view ~ko:"응답하지 않습니다" ~en:"Does not answer")
      | None -> T.text Bad (say view ~ko:"응답할 수 없습니다" ~en:"Cannot answer")
      | Some { order; step; _ } ->
          let step =
            Option.bind
              (List.find_opt (fun (o : order) -> String.equal o.name order) view.settings.orders)
              (fun (o : order) -> List.nth_opt o.steps step)
          in
          T.text Faint
            (Option.fold ~none:""
               ~some:(fun (s : step) -> Say.resolve view.lang (Models_words.model s.spec))
               step)
    in
    T.line
      [
        T.gap margin;
        T.cell Accent mark_width (if is_marked then Glyph.to_utf8 Check_mark else "");
        T.cell (if is_marked then Bright else Plain) names keeper.name;
        T.gap 2;
        order;
        T.gap 2;
        model;
      ]
  in
  let cursor = Models_pick.index Models_panel.keeper_name finder.chosen keepers in
  let marked = List.length finder.subject.marked in
  let head =
    if marked = 0 then Say.make ~ko:"Keeper 옮기기" ~en:"Move Keepers"
    else
      Say.make
        ~ko:(Printf.sprintf "Keeper %d명을 골랐습니다" marked)
        ~en:(Printf.sprintf "%d chosen" marked)
  in
  let foot =
    match keepers, Option.bind cursor (List.nth_opt keepers) with
    | [], _ ->
        [
          T.line
            [
              T.gap margin;
              T.text Resting (say view ~ko:"일치하는 Keeper가 없습니다." ~en:"No Keeper matches.");
            ];
        ]
    | _ :: _, None -> []
    | _ :: _, Some keeper ->
        sentences view ~most:most_reasons
          (Models_reason.keeper ~clock:view.clock view.settings keeper)
  in
  {
    head =
      [
        title view head;
        written view ~hint:(say view ~ko:"Keeper나 순서 이름" ~en:"Keeper or order name")
          finder.query;
      ];
    items = List.map item keepers;
    cursor;
    foot;
  }

(* {1 Orders} *)

let where_to (settings : Wire_models.t) : Models_panel.orders_for -> Say.t = function
  | Keepers_go [ name ] ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 Keeper를 어느 순서로 이동하시겠습니까?" name)
        ~en:(Printf.sprintf "Which order should “%s” use?" name)
  | Keepers_go names ->
      let count = List.length names in
      Say.make
        ~ko:(Printf.sprintf "Keeper %d명을 어느 순서로 이동하시겠습니까?" count)
        ~en:(Printf.sprintf "Which order should these %d Keepers use?" count)
  | Users_go order -> (
      match
        Models_reach.users
          ~walkers:(List.length (Models_rows.walkers settings order))
          ~followers:(List.length (Models_rows.followers settings order))
      with
      | None ->
          Say.make ~ko:"별도 지정이 없는 Keeper의 기본 순서로 어느 순서를 사용하시겠습니까?"
            ~en:"Which order should be the default from now on?"
      | Some who ->
          Say.make
            ~ko:(Printf.sprintf "%s 「%s」 순서를 사용 중입니다. 어느 순서로 이동하시겠습니까?" who.ko order)
            ~en:(Printf.sprintf "“%s” serves %s. Which order should they use?" order who.en))

let orders view (finder : Models_panel.orders_for Models_panel.finder) =
  let orders = Models_panel.orders view.settings finder in
  let cursor = Models_pick.index Models_panel.order_name finder.chosen orders in
  let foot =
    match orders, Option.bind cursor (List.nth_opt orders), finder.subject with
    | [], _, _ ->
        [
          T.line
            [
              T.gap margin;
              T.text Resting (say view ~ko:"일치하는 순서가 없습니다." ~en:"No order matches.");
            ];
        ]
    | _ :: _, Some order, Keepers_go keepers ->
        along view (Put_keepers { keepers; order = order.name })
    | _ :: _, Some { name; _ }, Users_go order ->
        along view (Remove_order { order; keepers_to = Some name })
    | _ :: _, None, (Keepers_go _ | Users_go _) -> []
  in
  {
    head =
      [
        title view (where_to view.settings finder.subject);
        written view ~hint:(say view ~ko:"순서 이름" ~en:"Order name") finder.query;
      ];
    items = Screen_models_window.orders view orders;
    cursor;
    foot;
  }

(* {1 A line of the screen} *)

let most_known = 3

let find view (finder : Models_find.t) =
  let lines = Models_find.lines view.settings finder in
  let resolve = Say.resolve view.lang in
  let called, hint =
    match finder.aim with
    | Go ->
        ( Say.make ~ko:"검색" ~en:"Find"
        , Say.make ~ko:"순서, 모델, 계정, 내부 작업의 이름" ~en:"Order, model, account or internal job" )
    | Replace ->
        ( Say.make ~ko:"어느 모델을 모두 바꾸시겠습니까?" ~en:"Which model should be replaced everywhere?"
        , Say.make ~ko:"지금 쓰는 모델의 이름" ~en:"A model in use" )
  in
  let names =
    column ~least:12 ~most:36
      (List.map (fun (line : Models_find.line) -> resolve line.name) lines)
  in
  let item ({ name; kind; _ } : Models_find.line) =
    T.line
      [ T.gap margin; T.cell Plain names (resolve name); T.gap 2; T.text Faint (resolve kind) ]
  in
  let foot =
    match lines, Models_find.current view.settings finder with
    | [], _ ->
        [
          T.line
            [
              T.gap margin; T.text Resting (say view ~ko:"일치하는 줄이 없습니다." ~en:"No line matches.");
            ];
        ]
    | _ :: _, None -> []
    | _ :: _, Some { leads = Replaces _; _ } -> []
    | _ :: _, Some { leads = Goes_to row; _ } ->
        Models_about.line ~clock:view.clock view.settings row
        |> List.map (fun says : Models_sentence.t -> { urgent = false; says })
        |> sentences view ~most:most_known
  in
  {
    head =
      [
        title view called;
        written view ~hint:(Say.resolve view.lang hint) finder.query;
      ];
    items = List.map item lines;
    cursor = Models_pick.index Models_find.leads finder.chosen lines;
    foot;
  }

(* {1 A menu and a value} *)

let menu view row chosen =
  let items = Models_panel.menu view.settings row in
  let foot =
    match Models_pick.item Models_panel.item_does chosen items with
    | Some { does = Save edit; _ } -> along view edit
    | Some { does = Write _ | Remove _; _ } | None -> []
  in
  let item ({ words; now; _ } : Models_panel.item) =
    T.line
      [
        T.gap margin;
        T.text Plain (Say.resolve view.lang words);
        T.gap 2;
        T.text Faint now;
      ]
  in
  {
    head = [ title view (Models_panel.menu_title view.settings row) ];
    items = List.map item items;
    cursor = Models_pick.index Models_panel.item_does chosen items;
    foot;
  }

let value view (value : Models_value.t) text =
  let note =
    match Models_value.note view.settings value with
    | None -> []
    | Some says -> sentences view ~most:3 [ { urgent = false; says } ]
  in
  {
    head = [ title view (Models_value.title view.settings value); written view ~hint:"" text ];
    items = [];
    cursor = None;
    foot = note;
  }

let window ~rows view store : Models_panel.t -> Screen_models_window.t = function
  | Model choice -> Screen_models_choice.window ~rows view choice
  | Keepers finder -> keepers view finder
  | Orders finder -> orders view finder
  | Find finder -> find view finder
  | Menu { row; chosen } -> menu view row chosen
  | Value { value = which; text; opened_with = _ } -> value view which text
  | Connect connect -> Screen_models_connect.connect view connect
  | Get_in { entry; behind = _ } -> Screen_models_connect.get_in view entry
  | Joining joining ->
      Screen_models_connect.joining view joining (Models_notice.joining store joining)
  | Check check -> Screen_models_check.window view check
  | Disconnect { account; cost } -> Screen_models_connect.disconnect view ~account cost
  | Remove_login { kept; attempt; behind = _ } ->
      Screen_models_connect.remove_login view kept ~is_sent:(Option.is_some attempt)
