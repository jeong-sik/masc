open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Screen_models_line
module T = Screen_models_text

(* The first of these that leaves the name whole, or else the last. *)
let rec roomiest_right view name = function
  | [] -> []
  | said :: shorter ->
      let right =
        match List.filter_map Fun.id said with
        | [] -> []
        | first :: rest -> first :: List.concat_map (fun piece -> [ T.then_; piece ]) rest
      in
      if shorter = [] || T.fits ~width:view.width (T.line ~right name) then right
      else roomiest_right view name shorter

let order view columns (order : order) =
  let settings = view.settings in
  let walkers = List.length (Models_rows.walkers settings order.name) in
  let is which = Option.equal String.equal which (Some order.name) in
  let marks =
    List.concat
      [
        (if is settings.default_order then
           [ say view ~ko:"따로 정하지 않은 Keeper" ~en:"Default" ]
         else []);
        (if is settings.spare_order then
           [ say view ~ko:"다른 순서가 막혔을 때" ~en:"When another order fails" ]
         else []);
      ]
  in
  let context =
    Option.map
      (fun window ->
        let tokens = Models_words.tokens window in
        T.text Faint (say view ~ko:("컨텍스트 " ^ tokens) ~en:("Context " ^ tokens)))
      order.window
  in
  let counted count of_count =
    if count = 0 then None else Some (T.text Soft (Say.resolve view.lang (of_count count)))
  in
  let who = counted walkers Models_reach.keepers in
  let jobs =
    counted (List.length (Models_rows.followers settings order.name)) Models_reach.jobs
  in
  let name =
    [ T.gap margin; T.text Bright order.name ]
    @ List.concat_map (fun mark -> [ T.gap 2; T.text Faint mark ]) marks
  in
  let right = roomiest_right view name [ [ who; jobs; context ]; [ who; context ]; [ who ] ] in
  let stuck = Models_headline.stuck ~clock:view.clock settings order in
  let cut_off = if is settings.spare_order then Models_headline.cut_off settings else None in
  List.concat
    [
      selectable view (Order order.name) (T.line ~right name);
      List.concat_map (note view) (List.filter_map Fun.id [ stuck; cut_off ]);
      Screen_models_steps.steps view columns (In_order order.name)
        ~answers_now:(Models_rows.answers_in settings order)
        ~is_awaited:(Models_rows.is_awaited settings order.name)
        order.steps;
    ]

let without_order view (apart : Models_rows.apart) =
  match Models_rows.without_order view.settings apart with
  | [] -> []
  | _ :: _ as keepers ->
      let names = String.concat ", " (List.map (fun (k : keeper) -> k.name) keepers) in
      let count = Models_reach.keepers (List.length keepers) in
      let title =
        match apart with
        | No_model -> say view ~ko:"모델이 없는 Keeper" ~en:"Keepers without a model"
        | Outside_orders -> say view ~ko:"순서를 쓰지 않는 Keeper" ~en:"Keepers on no order"
      in
      [
        selectable view (Without_order apart)
          (T.line
             ~right:[ T.text Soft (Say.resolve view.lang count) ]
             [ T.gap margin; T.text Resting title; T.gap 2; T.text Soft names ]);
      ]

let lines view =
  let settings = view.settings in
  let columns = Screen_models_steps.columns view in
  let { Models_rows.used; unused } = Models_rows.orders settings in
  let cap =
    match settings.context_cap with
    | None -> say view ~ko:"기본 컨텍스트 상한 없음" ~en:"No default context limit"
    | Some cap ->
        let cap = Models_words.tokens cap in
        say view ~ko:("기본 컨텍스트 상한 " ^ cap) ~en:("Default context limit " ^ cap)
  in
  let head =
    title view ~row:Context_cap ~right:[ T.text Soft cap ] ~ko:"순서" ~en:"Order"
      ~about:
        [
          ("1번부터 부릅니다.", "Number 1 is called first.");
          ( "한도를 다 쓰거나 답하지 못하면 다음으로 넘어갑니다."
          , "When its allowance is used up or it cannot answer, the next one is called." );
        ]
  in
  let none =
    if settings.orders <> [] then []
    else if Models_edit.keeps_old_ways settings then
      let line words = { row = None; text = T.line [ T.gap margin; T.text Soft words ] } in
      let lines says =
        T.wrap ~width:(view.width - margin - 1) (Say.resolve view.lang says) |> List.map line
      in
      [ List.concat_map lines (Models_about.old_ways settings) ]
    else
      [
        [
          {
            row = None;
            text =
              T.line
                [
                  T.gap margin;
                  T.text Soft
                    (say view ~ko:"아직 순서가 없습니다. n 을 눌러 첫 순서를 만드세요."
                       ~en:"There is no order yet. Press n to make the first one.");
                ];
          };
        ];
      ]
  in
  let folded =
    match unused with
    | [] -> []
    | _ :: _ ->
        let count = List.length unused in
        let is_open = view.folds.unused in
        let line =
          fold view Unused_orders ~is_open
            ~open_:(say view ~ko:"쓰는 Keeper가 없는 순서 접기" ~en:"Hide the orders nobody uses")
            ~closed:
              (say view
                 ~ko:(Printf.sprintf "쓰는 Keeper가 없는 순서 %d개 보기" count)
                 ~en:
                   (if count = 1 then "Show 1 order nobody uses"
                    else Printf.sprintf "Show %d orders nobody uses" count))
        in
        line :: (if is_open then List.map (order view columns) unused else [])
  in
  head @ between view
  @ spaced view
      (List.concat
         [
           none;
           List.map (order view columns) used;
           without_order view No_model;
           without_order view Outside_orders;
           folded;
         ])
