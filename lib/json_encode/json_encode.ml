let option encode = function
  | Some value -> encode value
  | None -> `Null

let string_opt = function
  | Some value -> `String value
  | None -> `Null

let int_opt = function
  | Some value -> `Int value
  | None -> `Null

let float_opt = function
  | Some value -> `Float value
  | None -> `Null

let bool_opt = function
  | Some value -> `Bool value
  | None -> `Null

let string_list values = `List (List.map (fun value -> `String value) values)
