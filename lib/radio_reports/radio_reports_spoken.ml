let digits = [| "영"; "일"; "이"; "삼"; "사"; "오"; "육"; "칠"; "팔"; "구" |]
let hours = [| "열두"; "한"; "두"; "세"; "네"; "다섯"; "여섯"; "일곱"; "여덟"; "아홉"; "열"; "열한" |]

let number value =
  if value < 10 then digits.(value)
  else if value = 100 then "백"
  else
    let tens = value / 10 and ones = value mod 10 in
    (if tens > 1 then digits.(tens) else "") ^ "십" ^ if ones > 0 then digits.(ones) else ""

let tenths value =
  let tenth = value mod 10 in
  number (value / 10) ^ if tenth > 0 then " 점 " ^ digits.(tenth) else ""

(* Korea has kept this offset since October 1988, without summer time. *)
let zone = 9 * 3600

type time = {
  hour : int;
  minute : int;
}

let time second =
  let of_the_day = (second + zone) mod 86400 in
  { hour = of_the_day / 3600; minute = of_the_day mod 3600 / 60 }

let on_the_clock hour = hours.(hour mod 12) ^ " 시"

let hour { hour; minute = _ } =
  if hour = 0 then "자정"
  else if hour = 12 then "정오"
  else (if hour < 12 then "오전 " else "오후 ") ^ on_the_clock hour

let hour_and_minute time =
  if time.minute = 0 then hour time
  else
    let hour =
      if time.hour = 0 then "밤 " ^ on_the_clock time.hour
      else if time.hour = 12 then "낮 " ^ on_the_clock time.hour
      else hour time in
    Printf.sprintf "%s %s 분" hour (number time.minute)
