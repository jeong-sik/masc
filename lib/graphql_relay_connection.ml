let ( let* ) = Result.bind

type page_info = {
  has_next_page : bool;
  has_previous_page : bool;
  start_cursor : string option;
  end_cursor : string option;
}

type 'a edge = {
  node : 'a;
  cursor : string;
}

type 'a connection = {
  edges : 'a edge list;
  page_info : page_info;
  total_count : int;
}

type 'k key_codec = {
  prefix : string;
  encode_key : 'k -> string;
  decode_key : string -> ('k, string) result;
  equal_key : 'k -> 'k -> bool;
  compare_key : 'k -> 'k -> int;
}

let encode_float_bits_hex (value : float) : string =
  let normalized = if value = 0.0 then 0.0 else value in
  Printf.sprintf "%016Lx" (Int64.bits_of_float normalized)

let is_lower_hex_char = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false

let decode_float_bits_hex (hex : string) : (float, string) result =
  if String.length hex <> 16 || not (String.for_all is_lower_hex_char hex) then
    Error "Invalid float cursor timestamp"
  else
    match Int64.of_string_opt ("0x" ^ hex) with
    | None -> Error "Invalid float cursor timestamp"
    | Some bits ->
        let value = Int64.float_of_bits bits in
        if not (Float.is_finite value) then
          Error "Non-finite float cursor timestamp"
        else if value = 0.0 && not (String.equal hex "0000000000000000") then
          Error "Non-canonical negative zero cursor timestamp"
        else Ok value

let is_valid_prefix prefix =
  String.length prefix > 0 && not (String.contains prefix ':')

let encode_key_cursor codec key =
  if not (is_valid_prefix codec.prefix) then
    invalid_arg "Graphql_relay_connection.encode_key_cursor: invalid prefix"
  else
    let payload = codec.encode_key key in
    Base64.encode_string (codec.prefix ^ ":" ^ payload)

let decode_key_cursor codec cursor =
  if not (is_valid_prefix codec.prefix) then
    Error "Invalid cursor prefix"
  else
    match Base64.decode cursor with
    | Error _ -> Error "Invalid Base64 cursor"
    | Ok decoded ->
        if not (String.equal (Base64.encode_string decoded) cursor) then
          Error "Non-canonical Base64 cursor"
        else
          (match String.index_opt decoded ':' with
           | None -> Error "Cursor missing type separator"
           | Some sep ->
               let actual_prefix = String.sub decoded 0 sep in
               if not (String.equal actual_prefix codec.prefix) then
                 Error
                   (Printf.sprintf "Cursor prefix mismatch: expected %S"
                      codec.prefix)
               else
                 let payload =
                   String.sub decoded (sep + 1)
                     (String.length decoded - sep - 1)
                 in
                 codec.decode_key payload)

let offset_codec prefix =
  let encode_key index =
    if index < 0 then invalid_arg "Graphql_relay_connection.encode_cursor: negative index";
    string_of_int index
  in
  let decode_key digits =
    match int_of_string_opt digits with
    | Some index when index >= 0 && String.equal (string_of_int index) digits -> Ok index
    | Some _ | None -> Error "Cursor offset is not a canonical non-negative integer"
  in
  { prefix; encode_key; decode_key; equal_key = Int.equal; compare_key = Int.compare }

let encode_cursor ~prefix index = encode_key_cursor (offset_codec prefix) index
let decode_cursor ~prefix cursor = decode_key_cursor (offset_codec prefix) cursor

let bounds codec ~first ~last ~after ~before =
  let validate arg = function
    | Some n when n < 0 ->
        Error (Printf.sprintf "Argument %S must be a non-negative integer" arg)
    | Some _ | None -> Ok ()
  in
  let decode arg = function
    | None -> Ok None
    | Some cursor ->
        (match decode_key_cursor codec cursor with
         | Ok key -> Ok (Some key)
         | Error _ -> Error (Printf.sprintf "Invalid cursor in argument %S" arg))
  in
  let* () = validate "first" first in
  let* () = validate "last" last in
  let* lower = decode "after" after in
  let* upper = decode "before" before in
  Ok (lower, upper)

(* A window is a prefix of [rows]. Offset and keyset cursors differ only in
   how they locate it. Relay applies [first] before [last], but both page
   flags use the length before either cut. *)
type 'a window = {
  rows : 'a list;
  length : int;
  removed_before : bool;
  removed_after : bool;
}

let page_info ~has_next_page ~has_previous_page edges =
  let rec last_cursor = function
    | [] -> None
    | [edge] -> Some edge.cursor
    | _ :: rest -> last_cursor rest
  in
  { has_next_page
  ; has_previous_page
  ; start_cursor = (match edges with [] -> None | edge :: _ -> Some edge.cursor)
  ; end_cursor = last_cursor edges
  }

let page ~first ~last ~total_count ~cursor window =
  let limit size = function None -> size | Some n -> min size n in
  let front = limit window.length first in
  let size = limit front last in
  let skip = front - size in
  let[@tail_mod_cons] rec emit index = function
    | [] -> []
    | _ :: _ when index = front -> []
    | node :: rest ->
        let cursor = cursor index node in
        { node; cursor } :: emit (index + 1) rest
  in
  let edges = emit skip (List.drop skip window.rows) in
  let has_more removed = function
    | None -> removed
    | Some n -> window.length > n
  in
  let page_info =
    page_info
      ~has_next_page:(has_more window.removed_after first)
      ~has_previous_page:(has_more window.removed_before last) edges
  in
  { edges; page_info; total_count }

let slice ~prefix ?first ?after ?last ?before items =
  let codec = offset_codec prefix in
  let* lower, upper = bounds codec ~first ~last ~after ~before in
  let total_count = List.length items in
  let start =
    match lower with
    | None -> 0
    | Some n -> if n >= total_count then total_count else n + 1
  in
  let stop = match upper with None -> total_count | Some n -> min total_count n in
  let window =
    { rows = List.drop start items
    ; length = max 0 (stop - start)
    ; removed_before = start > 0
    ; removed_after = stop < total_count
    }
  in
  let cursor index _ = encode_key_cursor codec (start + index) in
  Ok (page ~first ~last ~total_count ~cursor window)

type 'k keyset = {
  codec : 'k key_codec;
  first : int option;
  last : int option;
  lower : 'k option;
  upper : 'k option;
}

let prepare_keyset ~codec ?first ?after ?last ?before () =
  let* lower, upper = bounds codec ~first ~last ~after ~before in
  Ok { codec; first; last; lower; upper }

let after_key selection = selection.lower

let apply_keyset { codec; first; last; lower; upper } ~key_of items =
  let total_count = List.length items in
  let matches anchor node = codec.equal_key (key_of node) anchor in
  let rows, count =
    match lower with
    | None -> items, total_count
    | Some anchor ->
        let rec seek remaining = function
          | [] ->
              let rows = List.filter (fun n -> codec.compare_key (key_of n) anchor > 0) items in
              rows, List.length rows
          | node :: rest ->
              if matches anchor node then rest, remaining - 1
              else seek (remaining - 1) rest
        in
        seek total_count items
  in
  let removed_before = count < total_count in
  let window =
    match upper with
    | None -> { rows; length = count; removed_before; removed_after = false }
    | Some anchor ->
        let exact = matches anchor in
        (match List.find_index exact rows with
         | Some length -> { rows; length; removed_before; removed_after = true }
         | None when removed_before && List.exists exact items ->
             (* The lower bound already excluded the exact upper anchor. *)
             { rows = []; length = 0; removed_before; removed_after = true }
         | None ->
             (* Only an evicted anchor uses the codec order. Insertion order
                within a tie can differ from that order, so filter every row. *)
             let precedes n = codec.compare_key (key_of n) anchor < 0 in
             let rows = List.filter precedes rows in
             let removed_after = List.exists (fun n -> not (precedes n)) items in
             { rows; length = List.length rows; removed_before; removed_after })
  in
  let cursor _ node = encode_key_cursor codec (key_of node) in
  page ~first ~last ~total_count ~cursor window

let slice_by_key ~codec ~key_of ?first ?after ?last ?before items =
  let* selection = prepare_keyset ~codec ?first ?after ?last ?before () in
  Ok (apply_keyset selection ~key_of items)
