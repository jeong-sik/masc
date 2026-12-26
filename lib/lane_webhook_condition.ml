open Result.Syntax

type comparison = Gt | Gte | Lt | Lte
type predicate = Exact of string | Compare of comparison * int
type clause = { pointer : Json_pointer.t; predicate : predicate }
type t = clause list

let always = []
let is_always = function [] -> true | _ :: _ -> false
let pointers clauses = List.map (fun clause -> clause.pointer) clauses

(* The Dashboard reads the declaration and sends it back when another
   field changes. Its JSON numbers must represent the threshold exactly. *)
let max_threshold = (1 lsl 53) - 1

let comparison = function
  | "gt" -> Ok Gt
  | "gte" -> Ok Gte
  | "lt" -> Ok Lt
  | "lte" -> Ok Lte
  | _ -> Error "webhook deliver_when comparison must be gt, gte, lt or lte"

let comparison_name = function Gt -> "gt" | Gte -> "gte" | Lt -> "lt" | Lte -> "lte"

let read_predicate : Yojson.Safe.t -> (predicate, string) result = function
  | `String text -> Ok (Exact text)
  | `Assoc [name, `Int n] ->
      let* op = comparison name in
      if n < -max_threshold || n > max_threshold then
        Error (Printf.sprintf "webhook deliver_when threshold must be between -%d and %d"
                 max_threshold max_threshold)
      else Ok (Compare (op, n))
  | `Assoc _ ->
      Error "webhook deliver_when needs one comparison with an integer threshold per field"
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ ->
      Error "webhook deliver_when values must be strings or integer comparisons"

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
          let* predicate = read_predicate value in
          Ok ({ pointer; predicate } :: parsed)) pairs (Ok [])
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "webhook deliver_when must be a table keyed by JSON Pointer"

let fields ~exact ~integer clauses =
  let field { pointer; predicate } =
    let value = match predicate with
      | Exact text -> exact text
      | Compare (op, n) -> integer (comparison_name op) n in
    Json_pointer.to_string pointer, value in
  List.map field clauses

let to_json clauses =
  `Assoc (fields ~exact:(fun text -> `String text)
            ~integer:(fun name n -> `Assoc [name, `Int n]) clauses)

let matches op order = match op with
  | Gt -> order > 0
  | Gte -> order >= 0
  | Lt -> order < 0
  | Lte -> order <= 0

let accepts predicate (value : Yojson.Safe.t) =
  match predicate with
  | Exact expected ->
      (match value with
       | `String found -> String.equal found expected
       | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ -> false)
  | Compare (op, threshold) ->
      match value with
      | `Int n -> matches op (Int.compare n threshold)
      | `Intlit digits ->
          (* Only the declaration goes through a browser. Large JSON
             integers in the payload still have their original digits. *)
          (try matches op (Z.compare (Z.of_string digits) (Z.of_int threshold))
           with Invalid_argument _ -> false)
      | `Null | `Bool _ | `String _ | `Float _ | `List _ | `Assoc _ -> false

let holds clauses payload =
  List.for_all (fun { pointer; predicate } ->
    Option.fold ~none:false ~some:(accepts predicate) (Json_pointer.find pointer payload))
    clauses
