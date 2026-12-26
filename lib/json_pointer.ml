open Result.Syntax

type t = { text : string; tokens : string list }

let to_string { text; tokens = _ } = text
let equal a b = String.equal a.text b.text
let compare a b = String.compare a.text b.text

(* RFC 6901 §3-4: "~1" is "/" and "~0" is "~"; any other "~" is an error. *)
let unescape token =
  let length = String.length token in
  let buffer = Buffer.create length in
  let rec loop at =
    if at >= length then Ok (Buffer.contents buffer)
    else
      match token.[at] with
      | '~' when at + 1 < length && token.[at + 1] = '0' -> Buffer.add_char buffer '~'; loop (at + 2)
      | '~' when at + 1 < length && token.[at + 1] = '1' -> Buffer.add_char buffer '/'; loop (at + 2)
      | '~' -> Error "a ~ in it is neither ~0 nor ~1"
      | char -> Buffer.add_char buffer char; loop (at + 1)
  in
  loop 0

let parse text =
  let refused reason = Printf.sprintf "'%s' is not a JSON Pointer: %s" text reason in
  match String.split_on_char '/' text with
  | "" :: (_ :: _ as escaped) ->
      let+ tokens = Masc_result_list.map unescape escaped |> Result.map_error refused in
      { text; tokens }
  | [] | _ :: _ -> Error (refused "it must start with /")

(* RFC 6901 §4: an array index is 0, or digits without a leading zero. *)
let array_index token =
  if token <> "" && String.for_all (function '0' .. '9' -> true | _ -> false) token
     && (String.equal token "0" || token.[0] <> '0')
  then int_of_string_opt token
  else None

let rec resolve tokens (json : Yojson.Safe.t) =
  match tokens, json with
  | [], _ -> Some json
  | token :: rest, `Assoc fields -> Option.bind (List.assoc_opt token fields) (resolve rest)
  | token :: rest, `List items ->
      Option.bind (array_index token) (fun at -> Option.bind (List.nth_opt items at) (resolve rest))
  | _ :: _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _) -> None

let find { tokens; text = _ } json = resolve tokens json
