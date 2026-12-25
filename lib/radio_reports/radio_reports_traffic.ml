module Digits = Radio_reports_digits
module Json = Addon_records.Json
module Laws = Radio_reports_laws
module Spoken = Radio_reports_spoken

let ( let* ) = Result.bind

type condition =
  | Smooth
  | Slow
  | Jammed

type speed = {
  tenths : int;
  condition : condition;
}

type t = {
  checked : float;
  city : speed;
  centre : speed;
}

let source = "https://topis.seoul.go.kr/main/selectSpdStat.do"

(* Its clock may be a little ahead of ours. *)
let ahead = 10
let behind = 60

let months = [ "Jan"; "Feb"; "Mar"; "Apr"; "May"; "Jun"; "Jul"; "Aug"; "Sep"; "Oct"; "Nov"; "Dec" ]

(* The one form in which a server writes a date: Fri, 25 Dec 2026 00:31:23 GMT *)
let second_of date =
  let ( let* ) = Option.bind in
  let two = Digits.read ~least:2 ~most:2 in
  match String.split_on_char ' ' date with
  | [ _; day; month; year; time; "GMT" ] ->
    let* day = two day in
    let* month = List.find_index (String.equal month) months in
    let* year = Digits.read ~least:4 ~most:4 year in
    let* time = match String.split_on_char ':' time with
      | [ hour; minute; second ] ->
        let* hour = two hour in
        let* minute = two minute in
        let* second = two second in
        Some (hour, minute, second)
      | [] | _ :: _ -> None in
    let* sent = Ptime.of_date_time ((year, month + 1, day), (time, 0)) in
    Some (int_of_float (Ptime.to_float_s sent))
  | [] | _ :: _ -> None

let condition_of = function
  | "1" -> Some Smooth
  | "2" -> Some Slow
  | "3" -> Some Jammed
  | _ -> None

let speed row number =
  let field name = List.assoc_opt (name ^ string_of_int number) row in
  let read = match field "val", field "trfClsCd" with
    | Some (`String shown), Some (`String code) ->
      (match Digits.tenths shown, condition_of code with
       | Some tenths, Some condition when tenths > 0 -> Some { tenths; condition }
       | (Some _ | None), (Some _ | None) -> None)
    | _ -> None in
  Option.to_result read ~none:"the answer has no speed and condition of a road"

let parse body ~date ~age ~now =
  let* sent = Option.to_result (second_of date) ~none:"the answer does not say when it was sent" in
  let* kept = Option.to_result (Digits.read ~least:1 ~most:3 age) ~none:"the answer has an unknown age" in
  let whole round = int_of_float (round now) in
  if not (Float.is_finite now && Laws.just_sent ahead behind sent kept (whole Float.floor) (whole Float.ceil)) then
    Error "the answer is not from this minute"
  else
    let* answer = Json.of_string body in
    let* () = Result.map_error Json.describe (Json.writable answer) in
    match answer with
    | `Assoc fields ->
      (match List.assoc_opt "rows" fields with
       | Some (`List [ `Assoc row ]) ->
         let* city = speed row 1 in
         let* centre = speed row 2 in
         Ok { checked = now; city; centre }
       | _ -> Error "the answer is not one summary of the traffic")
    | _ -> Error "the answer is not one summary of the traffic"

let said = function
  | Smooth -> "원활"
  | Slow -> "서행"
  | Jammed -> "정체"

let kilometres speed = Printf.sprintf "시속 %s 킬로미터" (Spoken.tenths speed.tenths)

let words { checked; city; centre } =
  let time = Spoken.hour_and_minute (Spoken.time (int_of_float (Float.floor checked))) in
  let opening = Printf.sprintf "%s에 서울시 교통정보센터에서 확인한 평균 통행 속도입니다." time in
  let both = city.condition = centre.condition in
  let speeds =
    if both then
      Printf.sprintf "서울 전체는 %s, 도심은 %s입니다. 두 곳 모두 %s입니다." (kilometres city) (kilometres centre) (said city.condition)
    else
      Printf.sprintf "서울 전체는 %s로 %s입니다. 도심 구간은 %s로 %s입니다." (kilometres city) (said city.condition) (kilometres centre)
        (said centre.condition) in
  opening ^ " " ^ speeds
