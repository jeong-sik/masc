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

let is_valid_prefix prefix =
  String.length prefix > 0 && not (String.contains prefix ':')

let is_ascii_digit c = c >= '0' && c <= '9'

let is_canonical_non_negative_int s =
  let len = String.length s in
  if len = 0 then false
  else if len = 1 then is_ascii_digit s.[0]
  else s.[0] >= '1' && s.[0] <= '9' && String.for_all is_ascii_digit s

let encode_cursor ~prefix index =
  if index < 0 then invalid_arg "Graphql_relay_connection.encode_cursor: negative index"
  else if not (is_valid_prefix prefix) then
    invalid_arg "Graphql_relay_connection.encode_cursor: invalid prefix"
  else Base64.encode_string (Printf.sprintf "%s:%d" prefix index)

let decode_cursor ~prefix cursor =
  if not (is_valid_prefix prefix) then
    Error "Invalid cursor prefix"
  else
    match Base64.decode cursor with
    | Error _ -> Error "Invalid Base64 cursor"
    | Ok decoded ->
        (match String.index_opt decoded ':' with
         | None -> Error "Cursor missing type separator"
         | Some sep ->
             let actual_prefix = String.sub decoded 0 sep in
             if not (String.equal actual_prefix prefix) then
               Error
                 (Printf.sprintf "Cursor prefix mismatch: expected %S" prefix)
             else
               let digits =
                 String.sub decoded (sep + 1) (String.length decoded - sep - 1)
               in
               if not (is_canonical_non_negative_int digits) then
                 Error "Cursor offset is not a canonical non-negative integer"
               else
                 match int_of_string_opt digits with
                 | Some idx when idx >= 0 -> Ok idx
                 | Some _ | None -> Error "Cursor offset out of range")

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

let decode_optional_cursor ~prefix ~arg_name = function
  | None -> Ok None
  | Some cursor ->
      (match decode_cursor ~prefix cursor with
       | Ok idx -> Ok (Some idx)
       | Error _ ->
           Error (Printf.sprintf "Invalid cursor in argument %S" arg_name))

let decode_optional_key_cursor ~codec ~arg_name = function
  | None -> Ok None
  | Some cursor ->
      (match decode_key_cursor codec cursor with
       | Ok key -> Ok (Some key)
       | Error _ ->
           Error (Printf.sprintf "Invalid cursor in argument %S" arg_name))

let validate_non_negative_arg ~arg_name = function
  | Some n when n < 0 ->
      Error (Printf.sprintf "Argument %S must be a non-negative integer" arg_name)
  | Some _ | None -> Ok ()

let last_opt xs =
  let rec loop = function
    | [] -> None
    | [ x ] -> Some x
    | _ :: rest -> loop rest
  in
  loop xs

let slice ~prefix ?first ?after ?last ?before items =
  let* () = validate_non_negative_arg ~arg_name:"first" first in
  let* () = validate_non_negative_arg ~arg_name:"last" last in
  let* after_idx = decode_optional_cursor ~prefix ~arg_name:"after" after in
  let* before_idx = decode_optional_cursor ~prefix ~arg_name:"before" before in
  let total_count = List.length items in
  let all_indexed =
    List.mapi
      (fun idx node -> (idx, { node; cursor = encode_cursor ~prefix idx }))
      items
  in
  (* Relay Spec §4.3 ApplyCursorsToEdges (monotonic offset semantics) *)
  let after_cursors =
    List.filter
      (fun (idx, _) ->
        let ok_after =
          match after_idx with
          | None -> true
          | Some a -> idx > a
        in
        let ok_before =
          match before_idx with
          | None -> true
          | Some b -> idx < b
        in
        ok_after && ok_before)
      all_indexed
  in
  let after_cursors_len = List.length after_cursors in
  (* Relay Spec §4.2 EdgesToReturn *)
  let after_first =
    match first with
    | None -> after_cursors
    | Some f -> List.take f after_cursors
  in
  let final_indexed =
    match last with
    | None -> after_first
    | Some l ->
        let len = List.length after_first in
        if len > l then List.drop (len - l) after_first else after_first
  in
  let edges = List.map snd final_indexed in
  (* Relay Spec §4.4 HasPreviousPage *)
  let has_previous_page =
    match last, after_idx with
    | Some l, (None | Some _) -> after_cursors_len > l
    | None, Some _ -> total_count > 0
    | None, None -> false
  in
  (* Relay Spec §4.4 HasNextPage *)
  let has_next_page =
    match first, before_idx with
    | Some f, (None | Some _) -> after_cursors_len > f
    | None, Some b -> b < total_count
    | None, None -> false
  in
  let start_cursor =
    match edges with
    | [] -> None
    | first_edge :: _ -> Some first_edge.cursor
  in
  let end_cursor = Option.map (fun e -> e.cursor) (last_opt edges) in
  Ok
    {
      edges;
      page_info =
        { has_next_page; has_previous_page; start_cursor; end_cursor };
      total_count;
    }

let drop_through_after codec after_k edges =
  let rec find_exact = function
    | [] -> None
    | (k, _) :: rest ->
        if codec.equal_key k after_k then Some rest else find_exact rest
  in
  match find_exact edges with
  | Some suffix -> suffix
  | None -> List.filter (fun (k, _) -> codec.compare_key k after_k > 0) edges

let take_before codec before_k edges =
  let rec find_exact acc = function
    | [] -> None
    | ((k, _) as item) :: rest ->
        if codec.equal_key k before_k then Some (List.rev acc)
        else find_exact (item :: acc) rest
  in
  match find_exact [] edges with
  | Some prefix -> prefix
  | None -> List.filter (fun (k, _) -> codec.compare_key k before_k < 0) edges

let slice_by_key ~codec ~key_of ?first ?after ?last ?before items =
  let* () = validate_non_negative_arg ~arg_name:"first" first in
  let* () = validate_non_negative_arg ~arg_name:"last" last in
  let* after_key = decode_optional_key_cursor ~codec ~arg_name:"after" after in
  let* before_key =
    decode_optional_key_cursor ~codec ~arg_name:"before" before
  in
  let total_count = List.length items in
  let all_edges =
    List.map
      (fun node ->
        let key = key_of node in
        (key, { node; cursor = encode_key_cursor codec key }))
      items
  in
  (* Relay Spec §4.3 ApplyCursorsToEdges (identity-anchored with keyset fallback) *)
  let after_edges, removed_before_after =
    match after_key with
    | None -> (all_edges, false)
    | Some after_k ->
        let suffix = drop_through_after codec after_k all_edges in
        (suffix, List.length suffix < total_count)
  in
  let filtered, removed_at_or_after_before =
    match before_key with
    | None -> (after_edges, false)
    | Some before_k ->
        let before_in_all = take_before codec before_k all_edges in
        let removed_any = List.length before_in_all < total_count in
        let before_exists_in_all =
          List.exists (fun (k, _) -> codec.equal_key k before_k) all_edges
        in
        let narrowed =
          if before_exists_in_all then
            let rec find_exact acc = function
              | [] -> []
              | ((k, _) as item) :: rest ->
                  if codec.equal_key k before_k then List.rev acc
                  else find_exact (item :: acc) rest
            in
            find_exact [] after_edges
          else take_before codec before_k after_edges
        in
        (narrowed, removed_any)
  in
  let filtered_len = List.length filtered in
  (* Relay Spec §4.2 EdgesToReturn *)
  let after_first =
    match first with
    | None -> filtered
    | Some f -> List.take f filtered
  in
  let after_first_len = List.length after_first in
  let final_keyed =
    match last with
    | None -> after_first
    | Some l ->
        if after_first_len > l then List.drop (after_first_len - l) after_first
        else after_first
  in
  let edges = List.map snd final_keyed in
  (* Relay Spec §4.4 HasPreviousPage *)
  let has_previous_page =
    match last, after_key with
    | Some l, (None | Some _) -> filtered_len > l
    | None, Some _ -> removed_before_after
    | None, None -> false
  in
  (* Relay Spec §4.4 HasNextPage *)
  let has_next_page =
    match first, before_key with
    | Some f, (None | Some _) -> filtered_len > f
    | None, Some _ -> removed_at_or_after_before
    | None, None -> false
  in
  let start_cursor =
    match edges with
    | [] -> None
    | first_edge :: _ -> Some first_edge.cursor
  in
  let end_cursor = Option.map (fun e -> e.cursor) (last_opt edges) in
  Ok
    {
      edges;
      page_info =
        { has_next_page; has_previous_page; start_cursor; end_cursor };
      total_count;
    }
