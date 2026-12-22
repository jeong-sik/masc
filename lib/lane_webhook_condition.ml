open Result.Syntax

type clause = { pointer : string; tokens : string list; expected : string }
type t = clause list

let always = []
let is_always = function [] -> true | _ :: _ -> false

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
      | '~' -> Error "webhook deliver_when has an invalid ~ escape in a JSON Pointer"
      | char -> Buffer.add_char buffer char; loop (at + 1)
  in
  loop 0

let tokens pointer =
  match String.split_on_char '/' pointer with
  | "" :: (_ :: _ as rest) ->
      List.fold_right (fun token parsed ->
        let* parsed = parsed in
        let+ token = unescape token in
        token :: parsed) rest (Ok [])
  | [] | _ :: _ -> Error "webhook deliver_when keys must be JSON Pointers that start with /"

let parse = function
  | `Assoc [] -> Error "webhook deliver_when must name at least one condition"
  | `Assoc pairs ->
      let pointers = List.map fst pairs in
      if List.length pointers <> List.length (List.sort_uniq String.compare pointers)
      then Error "webhook deliver_when names a JSON Pointer twice"
      else
        List.fold_right (fun (pointer, value) parsed ->
          let* parsed = parsed in
          let* tokens = tokens pointer in
          match value with
          | `String expected -> Ok ({ pointer; tokens; expected } :: parsed)
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
              Error "webhook deliver_when values must be strings") pairs (Ok [])
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "webhook deliver_when must be a table of JSON Pointers to strings"

let to_json clauses =
  `Assoc (List.map (fun { pointer; expected; tokens = _ } -> pointer, `String expected) clauses)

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

let holds clauses payload =
  List.for_all (fun { tokens; expected; pointer = _ } ->
    match resolve tokens payload with
    | Some (`String found) -> String.equal found expected
    | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) | None -> false)
    clauses
