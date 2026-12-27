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

(* How many Keepers of an order are called by their names before the rest are counted, where
   there is room for them and where there is less. *)
let names_said = 4
let fewer_names = 2

let order view columns (order : order) =
  let settings = view.settings in
  let walkers = List.map (fun (k : keeper) -> k.name) (Models_rows.walkers settings order.name) in
  let is which = Option.equal String.equal which (Some order.name) in
  let marks =
    List.concat
      [
        (if is settings.default_order then
           [ say view ~ko:"기본 순서" ~en:"Default" ]
         else []);
        (if is settings.spare_order then
           [ say view ~ko:"예비 순서" ~en:"Spare" ]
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
  let who = counted (List.length walkers) Models_reach.keepers in
  let named most =
    match walkers with
    | _ :: _ ->
        Some (T.text Soft (Say.resolve view.lang (Models_reach.keepers_named ~most walkers)))
    | [] when is settings.spare_order ->
        Some
          (T.text Soft
             (say view ~ko:"다른 순서가 모두 막히면 여기로 넘어옵니다"
                ~en:"Used when every model of another order is out"))
    | [] -> None
  in
  let jobs =
    counted (List.length (Models_rows.followers settings order.name)) Models_reach.jobs
  in
  let patches =
    counted (List.length (Models_rows.patches settings order.name)) Models_reach.patches
  in
  let name =
    [ T.gap margin; T.text Bright order.name ]
    @ List.concat_map (fun mark -> [ T.gap 2; T.text Faint mark ]) marks
  in
  let right =
    roomiest_right view name
      [
        [ named names_said; jobs; patches; context ];
        [ named fewer_names; jobs; patches; context ];
        [ who; jobs; patches; context ];
        [ who; patches; context ];
        [ who; patches ];
        [ (if Option.is_some who then who else patches) ];
      ]
  in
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

let without_order view =
  match Models_rows.without_order view.settings with
  | [] -> []
  | _ :: _ as keepers ->
      let names = String.concat ", " (List.map (fun (k : keeper) -> k.name) keepers) in
      let count = Models_reach.keepers (List.length keepers) in
      let title = say view ~ko:"모델이 없는 Keeper" ~en:"Keepers without a model" in
      [
        selectable view Without_order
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
          ("1번부터 호출합니다.", "Number 1 is called first.");
          ( "한도를 다 쓰거나 응답하지 못하면 다음으로 넘어갑니다."
          , "When its allowance is used up or it cannot answer, the next one is called." );
        ]
  in
  let none =
    if settings.orders <> [] then []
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
                    (say view ~ko:"아직 순서가 없습니다." ~en:"There are no orders yet.");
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
            ~holds:(List.map (fun (o : order) -> o.name) unused)
            ~open_:(say view ~ko:"사용 중인 Keeper가 없는 순서 접기" ~en:"Hide unused orders")
            ~closed:
              (say view
                 ~ko:(Printf.sprintf "사용 중인 Keeper가 없는 순서 %d개 보기" count)
                 ~en:
                   (if count = 1 then "Show 1 unused order"
                    else Printf.sprintf "Show %d unused orders" count))
        in
        line :: (if is_open then List.map (order view columns) unused else [])
  in
  head @ between view
  @ spaced view
      (List.concat
         [
           none;
           List.map (order view columns) used;
           without_order view;
           folded;
         ])
