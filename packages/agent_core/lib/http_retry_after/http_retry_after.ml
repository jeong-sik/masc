type t =
  | After of int
  | At of float

let weekdays = [ "Mon,"; "Tue,"; "Wed,"; "Thu,"; "Fri,"; "Sat,"; "Sun," ]

let months =
  [ "Jan"; "Feb"; "Mar"; "Apr"; "May"; "Jun"; "Jul"; "Aug"; "Sep"; "Oct"; "Nov"; "Dec" ]
;;

(* [int_of_string_opt] alone also takes a sign, [0x10] and [1_000]. *)
let whole_number text =
  if String.for_all Char.Ascii.is_digit text then int_of_string_opt text else None
;;

let digits ~len text = if String.length text = len then whole_number text else None

let http_date text =
  let open Option.Syntax in
  match String.split_on_char ' ' text with
  | [ weekday; day; month; year; time; "GMT" ] when List.mem weekday weekdays ->
    (match String.split_on_char ':' time with
     | [ hour; minute; second ] ->
       let* day = digits ~len:2 day in
       let* month = List.find_index (String.equal month) months in
       let* year = digits ~len:4 year in
       let* hour = digits ~len:2 hour in
       let* minute = digits ~len:2 minute in
       let* second = digits ~len:2 second in
       let+ at = Ptime.of_date_time ((year, month + 1, day), ((hour, minute, second), 0)) in
       Ptime.to_float_s at
     | _ -> None)
  | _ -> None
;;

let parse value =
  let value = String.trim value in
  match whole_number value with
  | Some seconds -> Some (After seconds)
  | None -> Option.map (fun at -> At at) (http_date value)
;;

let of_headers headers =
  match
    List.filter
      (fun (name, (_ : string)) ->
         String.equal (String.lowercase_ascii name) "retry-after")
      headers
  with
  | [ (_, value) ] -> parse value
  | [] | _ :: _ :: _ -> None
;;

let seconds ~now = function
  | After seconds -> Float.of_int seconds
  | At time -> Float.max 0. (time -. now)
;;
