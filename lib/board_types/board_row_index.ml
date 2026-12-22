module String_map = Set_util.StringMap
module Content = Fs_compat.Private_jsonl_content

type span = {
  offset : int;
  length : int;
}

type 'row entry = {
  row : 'row;
  span : span option;
}

type 'row t = 'row entry String_map.t

let empty = String_map.empty
let add id row ~span index = String_map.add id { row; span } index
let find id index = Option.map (fun entry -> entry.row) (String_map.find_opt id index)
let fold f index acc = String_map.fold (fun id entry acc -> f id entry.row acc) index acc
let for_all f index = String_map.for_all (fun id entry -> f id entry.row) index
let cardinal = String_map.cardinal

let append content ~id ~line row index =
  let span = { offset = Content.length content; length = String.length line } in
  Content.append content line, add id row ~span:(Some span) index

type source =
  | Copied of span
  | Encoded of string

let source_length = function
  | Copied span -> span.length
  | Encoded line -> String.length line

let rewrite content ~id ~encode rows index =
  let source row =
    match String_map.find_opt (id row) index with
    | Some { row = held; span = Some span } when held == row -> Copied span
    | Some _ | None -> Encoded (encode row)
  in
  let planned = List.map (fun row -> row, source row) rows in
  let bytes =
    Bytes.create (List.fold_left (fun sum (_, source) -> sum + source_length source) 0 planned)
  in
  let place (offset, index) (row, source) =
    let length = source_length source in
    (match source with
     | Copied span ->
       Content.blit content ~src_offset:span.offset bytes ~dst_offset:offset ~len:length
     | Encoded line -> Bytes.blit_string line 0 bytes offset length);
    offset + length, add (id row) row ~span:(Some { offset; length }) index
  in
  let _, index = List.fold_left place (0, empty) planned in
  (* [bytes] is not written again. *)
  Bytes.unsafe_to_string bytes, index
