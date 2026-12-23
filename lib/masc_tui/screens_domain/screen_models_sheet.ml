open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Screen_models_line
open Screen_models_choice
module T = Screen_models_text

let title view says = T.line [ T.gap margin; T.text Title (Say.resolve view.lang says) ]

(* Each starts a line. One that no longer fits is left out whole, with those
   after it. *)
let sentences view ~most says =
  let rec shown room = function
    | [] -> []
    | ({ urgent; says } : Models_sentence.t) :: later ->
        let ink : T.ink = if urgent then Resting else Soft in
        let lines =
          T.wrap ~width:(view.width - margin - 1) (Say.resolve view.lang says)
          |> List.map (fun words -> T.line [ T.gap margin; T.text ink words ])
        in
        let left = room - List.length lines in
        if left < 0 then [] else lines @ shown left later
  in
  shown most says

(* What a change does besides what its name says. *)
let along view edit =
  Models_reach.along view.settings edit
  |> List.map (fun says -> { Models_sentence.urgent = false; says })
  |> sentences view ~most:3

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
      | None when Option.is_none keeper.order && not keeper.outside_orders ->
          T.text Bad (say view ~ko:"아직 모델이 없습니다" ~en:"No model yet")
      | None when Option.is_some (Models_rows.halt view.settings) ->
          T.text Bad (say view ~ko:"답하지 않습니다" ~en:"Does not answer")
      | None when keeper.outside_orders && Option.is_some keeper.order ->
          T.text Resting
            (say view ~ko:"순서 밖의 모델을 부릅니다" ~en:"Calls a model outside the orders")
      | None when keeper.outside_orders ->
          T.text Resting (say view ~ko:"누가 답하는지 모릅니다" ~en:"Who answers is not known")
      | None -> T.text Bad (say view ~ko:"답할 수 없습니다" ~en:"Cannot answer")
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
              T.text Resting (say view ~ko:"맞는 Keeper가 없습니다." ~en:"No Keeper matches.");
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
        ~ko:(Printf.sprintf "「%s」 Keeper를 어느 순서로 옮길까요?" name)
        ~en:(Printf.sprintf "Which order should “%s” use?" name)
  | Keepers_go names ->
      let count = List.length names in
      Say.make
        ~ko:(Printf.sprintf "Keeper %d명을 어느 순서로 옮길까요?" count)
        ~en:(Printf.sprintf "Which order should these %d Keepers use?" count)
  | Users_go order -> (
      match
        Models_reach.users
          ~walkers:(List.length (Models_rows.walkers settings order))
          ~followers:(List.length (Models_rows.followers settings order))
      with
      | None ->
          Say.make ~ko:"따로 정하지 않은 Keeper는 이제 어느 순서를 쓸까요?"
            ~en:"Which order should be the default from now on?"
      | Some who ->
          Say.make
            ~ko:(Printf.sprintf "%s 「%s」 순서를 씁니다. 어느 순서로 옮길까요?" who.ko order)
            ~en:(Printf.sprintf "“%s” serves %s. Which order should they use?" order who.en))

let orders view (finder : Models_panel.orders_for Models_panel.finder) =
  let orders = Models_panel.orders view.settings finder in
  let names = column ~least:12 ~most:28 (List.map (fun (o : order) -> o.name) orders) in
  let item (order : order) =
    let models = List.map (fun (s : step) -> s.spec.model) order.steps in
    let walkers = List.length (Models_rows.walkers view.settings order.name) in
    let who =
      if walkers = 0 then []
      else [ T.text Faint (Say.resolve view.lang (Models_reach.keepers walkers)); T.gap 1 ]
    in
    T.line ~right:who
      [
        T.gap margin;
        T.cell Plain names order.name;
        T.gap 2;
        T.text Faint (String.concat " → " models);
      ]
  in
  let cursor = Models_pick.index Models_panel.order_name finder.chosen orders in
  let foot =
    match orders, Option.bind cursor (List.nth_opt orders), finder.subject with
    | [], _, _ ->
        [
          T.line
            [
              T.gap margin;
              T.text Resting (say view ~ko:"맞는 순서가 없습니다." ~en:"No order matches.");
            ];
        ]
    | _ :: _, Some order, Keepers_go keepers ->
        along view (Put_keepers { keepers; order = order.name })
    | _ :: _, Some _, Users_go _ | _ :: _, None, (Keepers_go _ | Users_go _) -> []
  in
  {
    head =
      [
        title view (where_to view.settings finder.subject);
        written view ~hint:(say view ~ko:"순서 이름" ~en:"Order name") finder.query;
      ];
    items = List.map item orders;
    cursor;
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

let sheet view : Models_panel.t -> Screen_models_choice.sheet = function
  | Model choice -> Screen_models_choice.sheet view choice
  | Keepers finder -> keepers view finder
  | Orders finder -> orders view finder
  | Menu { row; chosen } -> menu view row chosen
  | Value { value = which; text; opened_with = _ } -> value view which text
