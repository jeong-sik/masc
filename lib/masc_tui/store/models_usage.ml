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

(* [None] for one that is known by its label alone. *)
let length : usage_window -> Say.t option = function
  | Five_hour -> Some (Say.make ~ko:"5시간" ~en:"5 hours")
  | Seven_day -> Some (Say.make ~ko:"주간" ~en:"Week")
  | Minutes minutes when minutes mod minutes_per_hour = 0 ->
      let hours = minutes / minutes_per_hour in
      Some (Say.make ~ko:(Printf.sprintf "%d시간" hours) ~en:(Printf.sprintf "%d hours" hours))
  | Minutes minutes ->
      Some (Say.make ~ko:(Printf.sprintf "%d분" minutes) ~en:(Printf.sprintf "%d min" minutes))
  | Five_hour_extra -> Some (Say.make ~ko:"5시간 추가 한도" ~en:"5-hour extra limit")
  | Seven_day_extra -> Some (Say.make ~ko:"7일 추가 한도" ~en:"7-day extra limit")
  | Month -> Some (Say.make ~ko:"월간" ~en:"Month")
  | Whole_plan -> Some (Say.make ~ko:"구독 전체" ~en:"Whole plan")
  | Current -> Some (Say.make ~ko:"현재 한도 주기" ~en:"Current window")
  | Key_credit -> Some (Say.make ~ko:"키 한도" ~en:"Key limit")
  | Key_spend -> Some (Say.make ~ko:"키 누적 사용액" ~en:"Key spend so far")
  | Session -> Some (Say.make ~ko:"세션 한도" ~en:"Session limit")
  | Included_credit -> Some (Say.make ~ko:"포함된 크레딧" ~en:"Included credit")
  | Purchased_credit -> Some (Say.make ~ko:"구매한 크레딧" ~en:"Purchased credit")
  | Balance -> Some (Say.make ~ko:"잔액" ~en:"Balance")
  | Extra_credit -> Some (Say.make ~ko:"추가 사용 크레딧" ~en:"Extra usage credit")
  | Free_requests -> Some (Say.make ~ko:"무료 모델 일일 요청" ~en:"Daily free-model requests")
  | Tool_calls -> Some (Say.make ~ko:"도구 호출 한도" ~en:"Tool call limit")
  | Other_window -> None

(* The server labels a window where an account has several limits: two of them can be
   of the same length. *)
let name (usage : usage) =
  match length usage.window, Option.map Say.literal usage.label with
  | None, None -> Say.make ~ko:"사용량" ~en:"Usage"
  | Some name, None | None, Some name -> name
  | Some length, Some label ->
      Say.concat ~sep:Masc_tui_ui.Typography.sep_dot [ length; label ]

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

let tightest ~now (account : account) =
  let is_current (usage : usage) =
    Option.fold ~none:true ~some:(fun at -> at > now) usage.resets_at
  in
  let share (usage : usage) = Option.map (fun used -> (name usage, used)) usage.used_fraction in
  let fuller most ((_, used) as one) =
    match most with
    | Some (_, other) when other >= used -> most
    | Some _ | None -> Some one
  in
  List.filter is_current account.usage |> List.filter_map share |> List.fold_left fuller None

let sentence ~clock = function
  | Balance { name; left } ->
      Say.make
        ~ko:(Printf.sprintf "%s %s 남았습니다." name.ko left)
        ~en:(Printf.sprintf "%s: %s remaining." name.en left)
  | Part { name; used; full_again } -> (
      let used = percent used in
      match full_again with
      | None ->
          Say.make
            ~ko:(Printf.sprintf "%s %d%% 사용했습니다." name.ko used)
            ~en:(Printf.sprintf "%s: %d%% used." name.en used)
      | Some at ->
          let at = Models_words.at clock at in
          Say.make
            ~ko:(Printf.sprintf "%s %d%% 사용했습니다 (%s 초기화)." name.ko used at.ko)
            ~en:(Printf.sprintf "%s: %d%% used (resets %s)." name.en used at.en))

let heard ~clock (account : account) =
  let is_said (usage : usage) =
    Option.is_some usage.used_fraction || Option.is_some usage.remaining
  in
  let said = List.filter is_said account.usage in
  let is_earlier (usage : usage) = not (Models_words.is_today clock usage.observed_at) in
  let at (usage : usage) = Models_words.at clock usage.observed_at in
  let rec by_time = function
    | [] -> []
    | first :: _ as usages ->
        let at_once, others =
          List.partition (fun usage -> Say.equal (at usage) (at first)) usages
        in
        (at first, at_once) :: by_time others
  in
  let says ((at : Say.t), usages) =
    if List.compare_lengths usages said = 0 then
      Say.make ~ko:(at.ko ^ " 기준") ~en:("As of " ^ at.en)
    else
      let names = Say.concat ~sep:", " (List.map name usages) in
      Say.make
        ~ko:(Printf.sprintf "%s 기준: %s" at.ko names.ko)
        ~en:(Printf.sprintf "As of %s: %s" at.en names.en)
  in
  List.map says (by_time (List.filter is_earlier said))
