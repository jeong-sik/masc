let days_param = "days"

type window =
  | Day
  | Week
  | Month
[@@deriving enumerate]

let days_of_window = function
  | Day -> 1
  | Week -> 7
  | Month -> 30
;;

let is_decimal_digit = function
  | '0' .. '9' -> true
  | _ -> false
;;

let window_of_query = function
  | None -> Error (Printf.sprintf "%s is required" days_param)
  | Some raw ->
    let named days = List.find_opt (fun window -> Int.equal (days_of_window window) days) all_of_window in
    let read =
      if String.equal raw "" || not (String.for_all is_decimal_digit raw)
      then None
      else Option.bind (int_of_string_opt raw) named
    in
    (match read with
     | Some window -> Ok window
     | None ->
       Error
         (Printf.sprintf
            "%s must be one of %s, got %S"
            days_param
            (String.concat ", " (List.map (fun window -> Int.to_string (days_of_window window)) all_of_window))
            raw))
;;

let cache_key ~base_path window =
  Printf.sprintf "task_loop:%d:%s" (days_of_window window) base_path
;;

let http_json config window ~now =
  let days = days_of_window window in
  let window_start = now -. (Float.of_int days *. Masc_time_constants.day) in
  let window_fields =
    [ "window_days", `Int days
    ; "generated_at", `String (Masc_domain.iso8601_of_unix_seconds now)
    ]
  in
  match Dashboard_task_loop.read config ~window_start ~window_end:now with
  | Ok { loop; unreadable_rows } ->
    `Assoc
      ((("status", `String "ok") :: window_fields)
       @ [ "loop", Dashboard_task_loop.to_json loop; "unreadable_rows", `Int unreadable_rows ])
  | Error error ->
    `Assoc
      ((("status", `String "unreadable") :: window_fields)
       @ [ "error", `String (Dated_jsonl.read_error_to_string error) ])
;;
