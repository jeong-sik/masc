module String_map = Set_util.StringMap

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

let append ~offset ~id ~line row index =
  add id row ~span:(Some { offset; length = String.length line }) index

type source =
  | Copied of span
  | Encoded of string

type rewrite = {
  sources : source list;
  size : int;
}

let source_length = function
  | Copied span -> span.length
  | Encoded line -> String.length line

let plan_rewrite ~id ~encode rows index =
  let source row =
    match String_map.find_opt (id row) index with
    | Some { row = held; span = Some span } when held == row -> Copied span
    | Some _ | None -> Encoded (encode row)
  in
  let place (offset, sources, next) row =
    let source = source row in
    let length = source_length source in
    offset + length, source :: sources, add (id row) row ~span:(Some { offset; length }) next
  in
  let size, sources, next = List.fold_left place (0, [], empty) rows in
  { sources = List.rev sources; size }, next

let rewritten rewrite ~file =
  let bytes = Bytes.create rewrite.size in
  let place offset source =
    (match source with
     | Copied span -> Bytes.blit_string file span.offset bytes offset span.length
     | Encoded line -> Bytes.blit_string line 0 bytes offset (String.length line));
    offset + source_length source
  in
  let (_ : int) = List.fold_left place 0 rewrite.sources in
  (* [bytes] is not written again. *)
  Bytes.unsafe_to_string bytes
