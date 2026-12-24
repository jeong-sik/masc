open Masc_tui_core
open Masc_tui_protocol
open Wire_models

let quoted (text : Say.t) =
  Say.make ~ko:("「" ^ text.ko ^ "」") ~en:("“" ^ text.en ^ "”")

let effort = function
  | None -> Say.make ~ko:"서비스에 맡기기" ~en:"Up to the service"
  | Some effort -> Say.literal (effort_token effort)

let manner ~effort:chosen ~thinking:switch =
  match chosen, switch with
  | Some _, (Some _ | None) -> Some (effort chosen)
  | None, Some false -> Some (Say.make ~ko:"생각 끔" ~en:"thinking off")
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
      named ~ko:"하던 일 적어 두기" ~en:"Working notes"
        ~about_ko:"Keeper가 하던 일을 짧게 적어 둡니다."
        ~about_en:"Notes what a Keeper is doing."
  | "librarian_memory" ->
      named ~ko:"기억 정리" ~en:"Memory"
        ~about_ko:"Keeper가 오래 기억할 것을 고릅니다."
        ~about_en:"Picks what a Keeper remembers."
  | "workspace_memory_curator" ->
      named ~ko:"함께 쓰는 기억 정리" ~en:"Shared memory"
        ~about_ko:"모든 Keeper가 보는 기억을 다듬습니다."
        ~about_en:"Tidies the memory every Keeper reads."
  | "verifier_exact" ->
      named ~ko:"일 검증" ~en:"Checking work"
        ~about_ko:"끝냈다는 일을 다시 확인합니다."
        ~about_en:"Checks that finished work is done."
  | "hitl_auto_judge" ->
      named ~ko:"도구 승인" ~en:"Tool approval"
        ~about_ko:"도구를 써도 되는지 대신 판단합니다."
        ~about_en:"Decides whether a tool may be used."
  | "board_attention_exact" ->
      named ~ko:"게시판 글 전하기" ~en:"Board delivery"
        ~about_ko:"새 글을 어느 Keeper가 볼지 고릅니다."
        ~about_en:"Picks which Keeper should see a new post."
  | "candle_appraiser" ->
      named ~ko:"Candle 보상" ~en:"Candle rewards"
        ~about_ko:"끝난 일의 보상을 매깁니다."
        ~about_en:"Sets the reward for finished work."
  | id -> (
      (* An Add-on declares its own: [<declaration>/<output>]. Only the
         declaration can hold the separator too. *)
      match String.rindex_opt id '/' with
      | Some slash when slash > 0 && slash < String.length id - 1 ->
          let addon = String.sub id 0 slash in
          let output = String.sub id (slash + 1) (String.length id - slash - 1) in
          {
            name = Say.literal output;
            about =
              Some
                (Say.make
                   ~ko:(Printf.sprintf "Add-on 「%s」 작업입니다." addon)
                   ~en:(Printf.sprintf "A job of the Add-on “%s”." addon));
          }
      | Some _ | None -> { name = Say.literal id; about = None })

let seat = function
  | Reads_images ->
      named ~ko:"그림 읽기" ~en:"Reading images"
        ~about_ko:"그림을 못 보는 모델에게 말로 알려 줍니다."
        ~about_en:"Puts an image into words for a model that cannot see it."
  | Makes_images ->
      named ~ko:"그림 만들기" ~en:"Making images"
        ~about_ko:"Keeper가 그림을 그릴 때 부릅니다."
        ~about_en:"Called when a Keeper draws."

let billing = function
  | Subscription -> Say.make ~ko:"구독" ~en:"Subscription"
  | Api_key -> Say.make ~ko:"API 요금" ~en:"Pay per use"
  | Local -> Say.make ~ko:"내 컴퓨터" ~en:"Your machine"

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

let scope_of settings name =
  Option.bind (account_named settings name) (fun (_, (account : account)) -> account.scope_id)

let account settings name =
  Option.fold ~none:name ~some:(fun (_, (a : account)) -> a.label)
    (account_named settings name)

let joined names = String.concat " " (List.map (fun name -> "「" ^ name ^ "」") names)

let spread_over_accounts =
  Say.make ~ko:"Keeper를 이 계정들에 나눠 둡니다." ~en:"Keepers are spread over these accounts."

let key_left account =
  Say.make
    ~ko:
      (Printf.sprintf
         "「%s」 계정의 키는 이 컴퓨터에 남아 있습니다. 다른 곳에서 쓰지 않으면 키를 만든 곳에서 폐기하세요."
         account)
    ~en:
      (Printf.sprintf
         "The key of “%s” is still on this computer. If nothing else uses it, revoke it where \
          it was made."
         account)

let only_where_chosen =
  Say.make ~ko:"이 계정을 직접 고른 칸에서만 부릅니다." ~en:"Only steps that name it call it."

let choose_again =
  Say.make ~ko:"고르던 것이 없어졌습니다. ↑↓ 로 다시 고르세요."
    ~en:"What you had chosen is gone. Choose again with ↑↓."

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
      ~ko:(Printf.sprintf "%d%s 전에" count ko)
      ~en:(Printf.sprintf "%d %s%s ago" count en (if count = 1 then "" else "s"))
  in
  if past < seconds_per_minute then Say.make ~ko:"방금" ~en:"just now"
  else if past < seconds_per_hour then counted seconds_per_minute ~ko:"분" ~en:"minute"
  else if past < seconds_per_day then counted seconds_per_hour ~ko:"시간" ~en:"hour"
  else counted seconds_per_day ~ko:"일" ~en:"day"
