open Result.Syntax

type clause = { pointer : Json_pointer.t; expected : string }
type t = clause list

let always = []
let is_always = function [] -> true | _ :: _ -> false
let pointers clauses = List.map (fun { pointer; expected = _ } -> pointer) clauses

let parse = function
  | `Assoc [] -> Error "webhook deliver_when must name at least one condition"
  | `Assoc pairs ->
      let pointers = List.map fst pairs in
      if List.length pointers <> List.length (List.sort_uniq String.compare pointers)
      then Error "webhook deliver_when names a JSON Pointer twice"
      else
        List.fold_right (fun (pointer, value) parsed ->
          let* parsed = parsed in
          let* pointer = Json_pointer.parse pointer
            |> Result.map_error (fun reason -> "webhook deliver_when: " ^ reason) in
          match value with
          | `String expected -> Ok ({ pointer; expected } :: parsed)
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
              Error "webhook deliver_when values must be strings") pairs (Ok [])
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "webhook deliver_when must be a table of JSON Pointers to strings"

let to_json clauses =
  `Assoc (List.map (fun { pointer; expected } -> Json_pointer.to_string pointer, `String expected) clauses)

let holds clauses payload =
  List.for_all (fun { pointer; expected } ->
    match Json_pointer.find pointer payload with
    | Some (`String found) -> String.equal found expected
    | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) | None -> false)
    clauses
