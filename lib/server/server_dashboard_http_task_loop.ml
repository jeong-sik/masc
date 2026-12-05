let days_param = "days"

let is_decimal_digit = function
  | '0' .. '9' -> true
  | _ -> false
;;

let window_days_of_query = function
  | None -> Error (Printf.sprintf "%s is required" days_param)
  | Some raw ->
    let refused () =
      Error (Printf.sprintf "%s must be a positive whole number, got %S" days_param raw)
    in
    if String.equal raw "" || not (String.for_all is_decimal_digit raw)
    then refused ()
    else (
      match int_of_string_opt raw with
      | Some days when days > 0 -> Ok days
      | Some _ | None -> refused ())
;;

let cache_key ~base_path ~days = Printf.sprintf "task_loop:%d:%s" days base_path

let http_json config ~days ~now =
  let window_start = now -. (Float.of_int days *. Masc_time_constants.day) in
  let window =
    [ "window_days", `Int days
    ; "generated_at", `String (Masc_domain.iso8601_of_unix_seconds now)
    ]
  in
  match Dashboard_task_loop.read config ~window_start ~window_end:now with
  | Ok { loop; unreadable_rows } ->
    `Assoc
      ((("status", `String "ok") :: window)
       @ [ "loop", Dashboard_task_loop.to_json loop; "unreadable_rows", `Int unreadable_rows ])
  | Error error ->
    `Assoc
      ((("status", `String "unreadable") :: window)
       @ [ "error", `String (Dated_jsonl.read_error_to_string error) ])
;;
