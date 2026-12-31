open Masc_tui_core
open Masc_tui_protocol
open Wire_models

let quoted (text : Say.t) =
  Say.make ~ko:("「" ^ text.ko ^ "」") ~en:("“" ^ text.en ^ "”")

let effort = function
  | None -> Say.make ~ko:"제공자 기본값" ~en:"Provider default"
  | Some effort -> Say.literal (effort_token effort)

let manner ~effort:chosen ~thinking:switch =
  match chosen, switch with
  | Some _, (Some _ | None) -> Some (effort chosen)
  | None, Some false -> Some (Say.make ~ko:"사고 끔" ~en:"thinking off")
  | None, (Some true | None) -> None

let model (spec : spec) =
  match manner ~effort:spec.effort ~thinking:spec.thinking with
  | None -> Say.literal spec.model
  | Some manner -> Say.concat ~sep:" " [ Say.literal spec.model; manner ]

let values request =
  let value (name, json) = name ^ " " ^ Yojson.Safe.to_string json in
  String.concat ", " (List.map value request)

type named = { name : Say.t; about : Say.t option }

let named ~ko ~en ~about_ko ~about_en =
  { name = Say.make ~ko ~en; about = Some (Say.make ~ko:about_ko ~en:about_en) }

let job id =
  match id with
  | "librarian_exact" ->
      named ~ko:"작업 요약 기록" ~en:"Working notes"
        ~about_ko:"Keeper의 진행 상황을 짧게 요약해 기록합니다."
        ~about_en:"Summarizes what a Keeper is currently working on."
  | "librarian_memory" ->
      named ~ko:"기억 정리" ~en:"Memory"
        ~about_ko:"Keeper가 오래 유지할 기억을 선별합니다."
        ~about_en:"Selects what a Keeper retains in long-term memory."
  | "workspace_memory_curator" ->
      named ~ko:"공유 기억 정리" ~en:"Shared memory"
        ~about_ko:"모든 Keeper가 함께 보는 공유 기억을 정리합니다."
        ~about_en:"Organizes the shared memory used by all Keepers."
  | "workspace_memory_reader" ->
      named ~ko:"공유 기억 질문" ~en:"Shared memory questions"
        ~about_ko:"공유 기억을 모두 모델에 보내, Keeper의 질문에 도움이 되는 것을 고릅니다."
        ~about_en:"Sends all shared memory to a model, to pick what helps a Keeper."
  | "verifier_exact" ->
      named ~ko:"작업 검증" ~en:"Work verification"
        ~about_ko:"완료 보고된 작업을 다시 검증합니다."
        ~about_en:"Verifies completed work before marking it done."
  | "hitl_auto_judge" ->
      named ~ko:"도구 승인" ~en:"Tool approval"
        ~about_ko:"도구 실행 승인 여부를 자동으로 판단합니다."
        ~about_en:"Automatically decides whether to approve a tool call."
  | "board_attention_exact" ->
      named ~ko:"Board 글 전달" ~en:"Board delivery"
        ~about_ko:"새 Board 글을 어떤 Keeper에게 전달할지 정합니다."
        ~about_en:"Picks which Keeper should receive a new Board post."
  | "candle_appraiser" ->
      named ~ko:"Candle 보상" ~en:"Candle rewards"
        ~about_ko:"완료된 작업의 Candle 보상을 산정합니다."
        ~about_en:"Calculates Candle rewards for completed work."
  | id ->
      (* An Add-on's job goes by the whole id, [<declaration>/<output>]: two of
         them can name an output alike. *)
      {
        name = Say.literal id;
        about =
          (if String.contains id '/' then
             Some (Say.make ~ko:"Add-on이 하는 작업입니다." ~en:"A job of an Add-on.")
           else None);
      }

let about_job (it : Wire_models.job) =
  Option.to_list (Option.map Say.literal it.description) @ Option.to_list (job it.name).about

let seat = function
  | Reads_images ->
      named ~ko:"이미지 읽기" ~en:"Image reading"
        ~about_ko:"이미지를 읽지 못하는 모델에게 내용을 텍스트로 설명합니다."
        ~about_en:"Describes images in text for models without vision support."
  | Makes_images ->
      named ~ko:"이미지 만들기" ~en:"Image generation"
        ~about_ko:
          "Keeper가 이미지를 생성할 때 호출합니다. Keeper의 모델이 직접 만들 수 있으면 그 모델이 먼저입니다."
        ~about_en:
          "Called when a Keeper generates images. The Keeper's own model comes first when it can make them."

let billing = function
  | Subscription -> Say.make ~ko:"구독" ~en:"Subscription"
  | Api_key -> Say.make ~ko:"API 요금" ~en:"Pay per use"
  | Local -> Say.make ~ko:"로컬" ~en:"Local"

let work name =
  let name = quoted name in
  Say.make ~ko:(name.Say.ko ^ " 작업") ~en:name.Say.en

let owner = function
  | Wire_models_write.In_order name ->
      let name = quoted (Say.literal name) in
      Say.make ~ko:(name.Say.ko ^ " 순서") ~en:name.Say.en
  | In_job id -> work (job id).name
  | In_seat which -> work (seat which).name

let step_of which step =
  let list = owner which in
  match which with
  | Wire_models_write.In_seat _ -> list
  | In_order _ | In_job _ ->
      Say.make
        ~ko:(Printf.sprintf "%s %d번" list.ko (step + 1))
        ~en:(Printf.sprintf "number %d of %s" (step + 1) list.en)

let lone_step : Wire_models_write.lone_step -> Say.t = function
  | In_an_order { order; step } -> step_of (In_order order) step
  | In_a_job { job; step } -> step_of (In_job job) step
  | In_a_seat seat -> owner (In_seat seat)

let place ({ owner = which; step } : Wire_models_answer.place) =
  match which, step with
  | None, _ -> None
  | Some which, None -> Some (owner which)
  | Some which, Some step -> Some (step_of which step)

(* As many as a person still reads one by one. *)
let most_places = 3

let places ?(most = most_places) all =
  let count = List.length all in
  let said = if count > most then List.take (most - 1) all else all in
  let names = Say.concat ~sep:", " said in
  match count - List.length said with
  | 0 -> names
  | rest ->
      Say.make
        ~ko:(Printf.sprintf "%s 외 %d곳" names.ko rest)
        ~en:(Printf.sprintf "%s and %d more" names.en rest)

let service (settings : Wire_models.t) name =
  List.find_map
    (fun (s : service) -> if String.equal s.name name then Some s.label else None)
    settings.services
  |> Option.value ~default:name

let account_named (settings : Wire_models.t) name =
  List.find_map
    (fun (s : service) ->
      Option.map
        (fun account -> (s, account))
        (List.find_opt (fun (a : account) -> String.equal a.name name) s.accounts))
    settings.services

let account settings name =
  Option.fold ~none:name ~some:(fun (_, (a : account)) -> a.label)
    (account_named settings name)

let joined names = String.concat " " (List.map (fun name -> "「" ^ name ^ "」") names)

let some_patches first rest =
  match List.length rest with
  | 0 ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 패치" first)
        ~en:(Printf.sprintf "the patch “%s”" first)
  | more ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 외 패치 %d개" first more)
        ~en:(Printf.sprintf "the patch “%s” and %d more" first more)

let spread_over_accounts =
  Say.make ~ko:"Keeper를 이 계정들에 분산 배정합니다." ~en:"Keepers are distributed across these accounts."

let key_left account =
  Say.make
    ~ko:
      (Printf.sprintf
         "「%s」 계정의 키가 이 컴퓨터에 남아 있습니다. 다른 곳에서 사용하지 않으면 키 발급 페이지에서 폐기하세요."
         account)
    ~en:
      (Printf.sprintf
         "The key for “%s” is still stored on this machine. If nothing else uses it, revoke it on \
          the provider's API key page."
         account)

let only_where_chosen =
  Say.make ~ko:"이 계정을 직접 지정한 항목에서만 호출합니다."
    ~en:"Called only by steps that select this account explicitly."

let choose_again =
  Say.make ~ko:"선택한 항목이 사라졌습니다. ↑↓로 다시 선택하세요."
    ~en:"The selected item is no longer available. Use ↑↓ to select another."

let contains text word =
  let last = String.length text - String.length word in
  let rec from index =
    index <= last
    && (String.equal (String.sub text index (String.length word)) word
       || from (index + 1))
  in
  from 0

let account_of settings name =
  match account_named settings name with
  | None -> quoted (Say.literal name)
  | Some (service, account) ->
      let label = quoted (Say.literal account.label) in
      if contains account.label service.label then label
      else Say.concat ~sep:" " [ Say.literal service.label; label ]

let matches ~query texts =
  let text = String.lowercase_ascii (String.concat " " texts) in
  List.for_all (contains text)
    (String.split_on_char ' ' (String.lowercase_ascii query))

let each_word text =
  List.filter (fun word -> not (String.equal word "")) (String.split_on_char ' ' text)

let without_last text =
  let rec start index =
    if index <= 0 then 0
    else if Char.code text.[index] land 0xC0 = 0x80 then start (index - 1)
    else index
  in
  if String.equal text "" then "" else String.sub text 0 (start (String.length text - 1))

let thousand = 1_000
let million = 1_000_000

let tokens count =
  if count >= million then
    let text = Printf.sprintf "%.2f" (Float.of_int count /. Float.of_int million) in
    (* 1.05 keeps its digits, 1.50 and 1.00 drop their zeros. *)
    let rec trimmed text =
      match text.[String.length text - 1] with
      | '0' -> trimmed (String.sub text 0 (String.length text - 1))
      | '.' -> String.sub text 0 (String.length text - 1)
      | _ -> text
    in
    trimmed text ^ "M"
  else if count >= thousand then
    Printf.sprintf "%.0fk" (Float.of_int count /. Float.of_int thousand)
  else string_of_int count

(* The particle goes by how the last letter is read. *)
let to_tokens count =
  if count >= million then tokens count ^ "으로"
  else if count >= thousand then tokens count ^ "로"
  else tokens count ^ " 토큰으로"

let rec without_last_zeros digits =
  let last = String.length digits - 1 in
  if last >= 0 && Char.equal digits.[last] '0' then
    without_last_zeros (String.sub digits 0 last)
  else digits

(* The point moves over the digits as they are written. Multiplied as a float,
   2.01M would not be a whole number. *)
let read_tokens text =
  let text = String.trim text in
  let text = String.concat "" (String.split_on_char ',' text) in
  let last = String.length text - 1 in
  let number, places =
    if last < 0 then (text, 0)
    else
      match text.[last] with
      | 'k' | 'K' -> (String.sub text 0 last, 3)
      | 'm' | 'M' -> (String.sub text 0 last, 6)
      | _ -> (text, 0)
  in
  let whole, part =
    match String.index_opt number '.' with
    | None -> (number, "")
    | Some point ->
        ( String.sub number 0 point
        , without_last_zeros
            (String.sub number (point + 1) (String.length number - point - 1)) )
  in
  let digits = whole ^ part in
  let zeros = places - String.length part in
  let is_digit = function '0' .. '9' -> true | _ -> false in
  if zeros < 0 || not (String.for_all is_digit digits) then None
  else
    match int_of_string_opt (digits ^ String.make zeros '0') with
    | Some count when count > 0 -> Some count
    | Some _ | None -> None

let exact_tokens count =
  let short = tokens count in
  if read_tokens short = Some count then short else string_of_int count

type clock = { now : float; tz_offset_sec : int }

let seconds_per_minute = 60.0
let seconds_per_hour = 3_600.0
let seconds_per_day = 86_400.0

let english_months =
  [| "Jan"; "Feb"; "Mar"; "Apr"; "May"; "Jun"; "Jul"; "Aug"; "Sep"; "Oct"; "Nov"; "Dec" |]

let local { tz_offset_sec; _ } unix = unix +. Float.of_int tz_offset_sec

(* 0 for a time today, -1 for one yesterday. *)
let days_ahead clock time =
  let day unix = Float.to_int (Float.floor (local clock unix /. seconds_per_day)) in
  day time - day clock.now

let is_today clock time = Int.equal (days_ahead clock time) 0

let at clock time =
  let days = days_ahead clock time in
  let target = Unix.gmtime (local clock time) in
  let clock = Printf.sprintf "%02d:%02d" target.tm_hour target.tm_min in
  match days with
  | 0 -> Say.literal clock
  | 1 -> Say.make ~ko:("내일 " ^ clock) ~en:("tomorrow " ^ clock)
  | -1 -> Say.make ~ko:("어제 " ^ clock) ~en:("yesterday " ^ clock)
  | _ ->
      Say.make
        ~ko:(Printf.sprintf "%d월 %d일 %s" (target.tm_mon + 1) target.tm_mday clock)
        ~en:
          (Printf.sprintf "%s %d %s"
             english_months.(target.tm_mon)
             target.tm_mday clock)

let ago { now; _ } time =
  let past = now -. time in
  let counted unit ~ko ~en =
    let count = Float.to_int (past /. unit) in
    Say.make
      ~ko:(Printf.sprintf "%d%s 전" count ko)
      ~en:(Printf.sprintf "%d %s%s ago" count en (if count = 1 then "" else "s"))
  in
  if past < seconds_per_minute then Say.make ~ko:"방금" ~en:"just now"
  else if past < seconds_per_hour then counted seconds_per_minute ~ko:"분" ~en:"minute"
  else if past < seconds_per_day then counted seconds_per_hour ~ko:"시간" ~en:"hour"
  else counted seconds_per_day ~ko:"일" ~en:"day"
