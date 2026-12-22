open Masc_tui_core
open Masc_tui_protocol.Wire_models

type t =
  | Part of { name : Say.t; used : float; full_again : float option }
  | Balance of { name : Say.t; left : string }

let minutes_per_hour = 60

(* From here on a bar warns. *)
let nearly_full = 0.8
let is_nearly_full used = used >= nearly_full
let percent used = Float.to_int (Float.round (used *. 100.0))

let name (usage : usage) =
  match usage.window, usage.label with
  | Five_hour, _ -> Say.make ~ko:"5시간" ~en:"5 hours"
  | Seven_day, _ -> Say.make ~ko:"주간" ~en:"Week"
  | Minutes minutes, _ when minutes mod minutes_per_hour = 0 ->
      let hours = minutes / minutes_per_hour in
      Say.make ~ko:(Printf.sprintf "%d시간" hours) ~en:(Printf.sprintf "%d hours" hours)
  | Minutes minutes, _ ->
      Say.make ~ko:(Printf.sprintf "%d분" minutes) ~en:(Printf.sprintf "%d min" minutes)
  | Other_window, Some label -> Say.literal label
  | Other_window, None -> Say.make ~ko:"사용량" ~en:"Usage"

let money amount currency =
  let amount =
    if Float.is_integer amount then Printf.sprintf "%.0f" amount
    else Printf.sprintf "%.2f" amount
  in
  match currency with None -> amount | Some currency -> amount ^ " " ^ currency

let of_account ~now (account : account) =
  List.filter_map
    (fun (usage : usage) ->
      match usage.used_fraction, usage.remaining with
      | Some used, _ ->
          let full_again =
            Option.bind usage.resets_at (fun at -> if at > now then Some at else None)
          in
          Some (Part { name = name usage; used; full_again })
      | None, Some left ->
          Some (Balance { name = name usage; left = money left usage.currency })
      | None, None -> None)
    account.usage

let sentence ~clock = function
  | Balance { name; left } ->
      Say.make
        ~ko:(Printf.sprintf "%s %s 남았습니다." name.ko left)
        ~en:(Printf.sprintf "%s: %s left." name.en left)
  | Part { name; used; full_again } ->
      let used = percent used in
      let back =
        match full_again with
        | None -> Say.literal ""
        | Some at ->
            let at = Models_words.at clock at in
            Say.make ~ko:(Printf.sprintf ", %s에 다시 찹니다" at.ko)
              ~en:(", filled again " ^ at.en)
      in
      Say.make
        ~ko:(Printf.sprintf "%s %d%% 씀%s." name.ko used back.ko)
        ~en:(Printf.sprintf "%s: %d%% used%s." name.en used back.en)
