open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store
open Screen_models_line
module T = Screen_models_text

type t = { view : view; names : int; bar : int }

let percent_width = 5
let clock_width = 5
let between = 3

let of_account (view : view) = Models_usage.of_account ~now:view.clock.now

let of_service ~is_short (view : view) (service : Wire_models.service) =
  let name = function
    | Models_usage.Part { name; _ } -> Some (Say.resolve view.lang name)
    | Balance _ -> None
  in
  let names = List.concat_map (fun a -> List.filter_map name (of_account view a)) service.accounts in
  {
    view;
    names = column ~least:4 ~most:24 names;
    bar =
      (match is_wide view, is_short with
       | true, false -> 14
       | true, true | false, false -> 10
       | false, true -> 5);
  }

let slot { names; bar; _ } = names + 1 + bar + percent_width + 1 + clock_width

type when_full = With_day | Same_day

(* One window: its name, how much of it is used, when it is empty again. A
   window that is almost used up warns. *)
let window { view; names; bar } when_full = function
  | Models_usage.Balance { name; left } ->
      [
        T.text Faint (Say.resolve view.lang name);
        T.gap 1;
        T.text Soft (say view ~ko:(left ^ " 남았습니다") ~en:(left ^ " left"));
      ]
  | Part { name; used; full_again } ->
      let ink : T.ink = if Models_usage.is_nearly_full used then Resting else Soft in
      let again =
        Option.map (fun at -> Say.resolve view.lang (Models_words.at view.clock at)) full_again
      in
      let again =
        match again, when_full with
        | Some at, With_day -> [ T.gap 1; T.text Faint at ]
        | Some at, Same_day when Grapheme.display_width at <= clock_width ->
            [ T.gap 1; T.text Faint at ]
        | (Some _ | None), (With_day | Same_day) -> []
      in
      List.concat
        [
          [ T.cell Faint names (Say.resolve view.lang name); T.gap 1 ];
          T.bar ink bar used;
          [ T.number ink percent_width (Printf.sprintf "%d%%" (Models_usage.percent used)) ];
          again;
        ]

let rec side_by_side t when_full = function
  | [] -> []
  | [ last ] -> window t when_full last
  | usage :: rest ->
      let pieces = window t when_full usage in
      let short = Int.max 0 (slot t - T.width pieces) in
      pieces @ (T.gap (short + between) :: side_by_side t when_full rest)

let width t account = T.width (side_by_side t Same_day (of_account t.view account))

type windows = Every | Not_used_up

let from_most t account windows =
  let is_shown = function
    | Models_usage.Part { used; _ } -> (
        match windows with Every -> true | Not_used_up -> used < 1.0)
    | Balance _ -> true
  in
  match List.filter is_shown (of_account t.view account) with
  | [] -> [ [] ]
  | _ :: _ as every ->
      (side_by_side t With_day every
      :: List.map (side_by_side t Same_day) (shorter every))
      @ [ [] ]
