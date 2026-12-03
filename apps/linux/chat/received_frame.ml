type position = {
  seq : int;
  ordinal : int;
}

let compare_position a b =
  match Int.compare a.seq b.seq with
  | 0 -> Int.compare a.ordinal b.ordinal
  | order -> order

let is_digit byte = byte >= '0' && byte <= '9'

(* int_of_string_opt alone also takes a sign, "0x", "_" and leading zeros,
   which the server never writes. *)
let number digits =
  let length = String.length digits in
  if length = 0 || not (String.for_all is_digit digits) then None
  else if digits.[0] = '0' && length > 1 then None
  else int_of_string_opt digits

let position_of_sse_id id =
  match String.split_on_char ':' id with
  | [ seq; ordinal ] -> (
    match (number seq, number ordinal) with
    | Some seq, Some ordinal -> Some { seq; ordinal }
    | None, (Some _ | None) | Some _, None -> None)
  | [] | [ _ ] | _ :: _ :: _ :: _ -> None

type stream_error =
  | Bad_position of string
  | Bad_frame of string

type t = {
  position : position option;
  frame : Keeper_chat_wire_t.frame;
}

let decode data =
  match Keeper_chat_wire_j.frame_of_string data with
  | frame -> Ok frame
  | exception Atdgen_runtime.Oj_run.Error message -> Error (Bad_frame message)
  | exception Yojson.Json_error message -> Error (Bad_frame message)

let of_event (event : Sse.event) =
  let position =
    match event.id with
    | None -> Ok None
    | Some id -> (
      match position_of_sse_id id with
      | Some position -> Ok (Some position)
      | None -> Error (Bad_position id))
  in
  Result.bind position (fun position ->
      Result.map (fun frame -> { position; frame }) (decode event.data))
