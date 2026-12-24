type window = { rows : Yojson.Safe.t list; offset : int; total : int }

type t =
  | Value of Yojson.Safe.t
  | Window of window
  | Object of (string * t) list

let ( let* ) = Result.bind

let rows_per_page = 20
let notes_per_page = 100

let window_json ~next { rows; offset; total } : Yojson.Safe.t =
  `Assoc [ "total", `Int total; "offset", `Int offset; "next_offset", next; "items", `List rows ]

let next { rows; offset; total } : Yojson.Safe.t =
  let after = offset + List.length rows in
  if after < total then `Int after else `Null

let rec to_json = function
  | Value value -> value
  | Window window -> window_json ~next:(next window) window
  | Object fields -> `Assoc (List.map (fun (key, value) -> key, to_json value) fields)

let field key = function
  | Object fields -> Option.map to_json (List.assoc_opt key fields)
  | Value (`Assoc fields) -> List.assoc_opt key fields
  | Value _ | Window _ -> None

let window_keys = [ "items"; "next_offset"; "offset"; "total" ]

let rec sent ~row count =
  if count = 0 then Ok []
  else
    let* first = row () in
    let* rest = sent ~row (count - 1) in
    Ok (first :: rest)

let read_window ~row fields =
  let get key = Option.value (List.assoc_opt key fields) ~default:`Null in
  match get "offset", get "total", get "items" with
  | `Int offset, `Int total, (`Int _ | `List _ as items) when offset >= 0 && total >= 0 ->
    let left = Int.max 0 (total - offset) in
    let* rows = match items with
      | `List rows when List.length rows <= left -> Ok rows
      | `Int count when 0 <= count && count <= left -> sent ~row count
      | `Int _ | `List _ -> Error "a list with more rows than it has" in
    Ok (Window { rows; offset; total })
  | _ -> Error "a list without its place"

(* The rows come in the order of the fields. *)
let rec of_json ~row : Yojson.Safe.t -> (t, string) result = function
  | `Assoc fields when List.equal String.equal window_keys (List.sort String.compare (List.map fst fields)) ->
    read_window ~row fields
  | `Assoc fields ->
    let* read = List.fold_left (fun read (key, value) ->
        let* read = read in
        let* value = of_json ~row value in
        Ok ((key, value) :: read)) (Ok []) fields in
    Ok (Object (List.rev read))
  | value -> Ok (Value value)

let rec windows = function
  | Value _ -> []
  | Window window -> [ window ]
  | Object fields -> List.concat_map (fun (_, value) -> windows value) fields

(* [next_offset] is null or less than [total]. *)
let widest_next total : Yojson.Safe.t =
  let number = `Int total in
  if String.length (Yojson.Safe.to_string number) > String.length (Yojson.Safe.to_string `Null) then number else `Null

let rec without_rows = function
  | Value _ as value -> value
  | Window { rows = _; offset; total } ->
    let offset = Int.max offset total in
    Value (window_json ~next:(widest_next total) { rows = []; offset; total })
  | Object fields -> Object (List.map (fun (key, value) -> key, without_rows value) fields)

let shorter counts value =
  let rec cut counts = function
    | Value _ as value -> counts, value
    | Window window ->
      (match counts with
       | count :: counts -> counts, Window { window with rows = List.take count window.rows }
       | [] -> [], Window { window with rows = [] })
    | Object fields ->
      let counts, fields = List.fold_left_map (fun counts (key, value) ->
          let counts, value = cut counts value in
          counts, (key, value)) counts fields in
      counts, Object fields in
  snd (cut counts value)
