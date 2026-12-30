open Result.Syntax

type comparison = Gt | Gte | Lt | Lte
type predicate =
  | Exact of string
  | One_of of string list
  | Boolean of bool
  | Compare of comparison * int
type clause = { pointer : Json_pointer.t; predicate : predicate }
type t = clause list

let always = []
let is_always = function [] -> true | _ :: _ -> false
let pointers clauses = List.map (fun clause -> clause.pointer) clauses

let allowed_strings clauses path =
  match List.find_opt (fun c -> String.equal (Json_pointer.to_string c.pointer) path) clauses with
  | Some { predicate = Exact s; _ } -> [s]
  | Some { predicate = One_of values; _ } -> values
  | Some { predicate = (Boolean _ | Compare _); _ } | None -> []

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

let choice : Yojson.Safe.t -> (string, string) result = function
  | `String text -> Ok text
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
      Error "webhook deliver_when choices must be strings"

let read_predicate : Yojson.Safe.t -> (predicate, string) result = function
  | `String text -> Ok (Exact text)
  | `Bool value -> Ok (Boolean value)
  | `List [] -> Error "webhook deliver_when needs at least one string choice"
  | `List items ->
      let* values = Masc_result_list.map choice items in
      if List.compare_lengths values (List.sort_uniq String.compare values) <> 0
      then Error "webhook deliver_when repeats a string choice"
      else Ok (One_of values)
  | `Assoc [name, `Int n] ->
      let* op = comparison name in
      if n < -max_threshold || n > max_threshold then
        Error (Printf.sprintf "webhook deliver_when threshold must be between -%d and %d"
                 max_threshold max_threshold)
      else Ok (Compare (op, n))
  | `Assoc _ ->
      Error "webhook deliver_when needs one comparison with an integer threshold per field"
  | `Null | `Int _ | `Intlit _ | `Float _ ->
      Error "webhook deliver_when expects a string, string choices, a boolean or an integer comparison"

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

let fields ~exact ~one_of ~boolean ~integer clauses =
  let field { pointer; predicate } =
    let value = match predicate with
      | Exact text -> exact text
      | One_of values -> one_of values
      | Boolean value -> boolean value
      | Compare (op, n) -> integer (comparison_name op) n in
    Json_pointer.to_string pointer, value in
  List.map field clauses

let to_json clauses =
  `Assoc (fields ~exact:(fun text -> `String text)
            ~one_of:(fun values -> `List (List.map (fun text -> `String text) values))
            ~boolean:(fun value -> `Bool value)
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
  | One_of values ->
      (match value with
       | `String found -> List.exists (String.equal found) values
       | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ -> false)
  | Boolean expected ->
      (match value with
       | `Bool found -> Bool.equal found expected
       | `Null | `String _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ -> false)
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
