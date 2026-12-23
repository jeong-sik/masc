type t = Waiting of int | Taken of int | Serving of int

let address port = Printf.sprintf "http://127.0.0.1:%d/" port

let said = function
  | Waiting port -> "unavailable", Printf.sprintf "the screen has not taken port %d yet" port
  | Taken port -> "unavailable", Printf.sprintf "the screen cannot take port %d on 127.0.0.1" port
  | Serving port -> "serving", address port

let row status ~since =
  let state, text = said status in
  Trpg_table.Rows.row ~lane:"trpg/screen" ~subject:"screen" ~title:"Screen" ~at:since
    [ "state", `String state; "text", `String text ]

let most_port = 65535

let widest =
  let length status = String.length (Yojson.Safe.to_string (row status ~since:Trpg_table.Rows.widest_time)) in
  let wider one another = if length one >= length another then one else another in
  row (List.fold_left wider (Waiting most_port) [ Taken most_port; Serving most_port ])
    ~since:Trpg_table.Rows.widest_time
