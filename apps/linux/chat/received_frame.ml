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

type unrecognized_name =
  | Kind of string
  | Custom_name of string

type unrecognized = {
  position : position option;
  name : unrecognized_name;
}

type t = {
  position : position option;
  frame : Keeper_chat_wire_t.frame;
}

type read =
  | Frame of t
  | Unrecognized of unrecognized

(* The frame's kind field (Atdgen_runtime.Json_adapter.Type_field, as
   keeper_chat_wire.atd declares for frame) and the custom record's name
   field (keeper_chat_wire.atd [custom]). *)
let kind_field = Atdgen_runtime.Json_adapter.Type_field.Default_param.type_field_name
let custom_name_field = "name"

let knows names name = List.exists (String.equal name) names

let read_frame json =
  match Keeper_chat_wire_j.frame_of_string json with
  | frame -> Ok frame
  | exception Atdgen_runtime.Oj_run.Error message -> Error message
  | exception Yojson.Json_error message -> Error message

(* A known kind that did not read. When its custom name is one this build
   does not know, it reads again with a known name in that place: if it
   then reads, the name was all it lacked. Only custom carries that field
   today (keeper_chat_wire.atd), so this is the CUSTOM frame of a newer
   server. *)
let unknown_custom_name fields =
  match (List.assoc_opt custom_name_field fields, Keeper_chat_wire_open.custom_name) with
  | Some (`String name), known_name :: _ when not (knows Keeper_chat_wire_open.custom_name name) -> (
    let renamed =
      List.map
        (fun (key, value) -> if String.equal key custom_name_field then (key, `String known_name) else (key, value))
        fields
    in
    match read_frame (Yojson.Safe.to_string (`Assoc renamed)) with
    | Ok _ -> Some name
    | Error _ -> None)
  | (Some _ | None), ([] | _ :: _) -> None

type decoded =
  | Read of Keeper_chat_wire_t.frame
  | Not_known of unrecognized_name

let decode data : (decoded, string) result =
  if not (String.is_valid_utf_8 data) then Error "the data is not UTF-8"
  else
    (* Yojson.Safe.from_string takes exactly one value; atdgen's reader
       stops after the first and would drop the rest. *)
    match Yojson.Safe.from_string data with
    | exception Yojson.Json_error message -> Error message
    | json -> (
      let fields =
        match json with
        | `Assoc fields -> fields
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> []
      in
      match List.assoc_opt kind_field fields with
      | Some (`String kind) when not (knows Keeper_chat_wire_open.frame kind) -> Ok (Not_known (Kind kind))
      | Some _ | None -> (
        match read_frame data with
        | Ok frame -> Ok (Read frame)
        | Error message -> (
          match unknown_custom_name fields with
          | Some name -> Ok (Not_known (Custom_name name))
          | None -> Error message)))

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
      match decode event.data with
      | Error message -> Error (Bad_frame message)
      | Ok (Read frame) -> Ok (Frame { position; frame })
      | Ok (Not_known name) -> Ok (Unrecognized { position; name }))
