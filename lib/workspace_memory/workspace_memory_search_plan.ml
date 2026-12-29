module Ledger = Workspace_memory_ledger
module Fields = Json_decode_fields
module Ids = Map.Make (String)
module Terms = Set.Make (String)

open Result.Syntax

type query =
  { alternatives : string list
  ; per_query : int
  }

type t = query Ledger.Fact_map.t

let input selected =
  let subject (id, (item : Ledger.pending_fact)) =
    `Assoc [ "id", `String id; "statement", `String item.claim ]
  in
  `Assoc [ "subjects", `List (List.map subject selected) ]
;;

let text = `Assoc [ "type", `String "string"; "minLength", `Int 1 ]
let array item = `Assoc [ "type", `String "array"; "items", item ]
let properties =
  [ "fact_id", text
  ; "per_query", `Assoc [ "type", `String "integer"; "minimum", `Int 1 ]
  ; "alternatives", array text
  ]

let object_schema fields =
  `Assoc
    [ "type", `String "object"
    ; "properties", `Assoc fields
    ; "required", `List (List.map (fun (name, _) -> `String name) fields)
    ; "additionalProperties", `Bool false
    ]
;;

let output_schema = object_schema [ "searches", array (object_schema properties) ]

(* The index splits plain text on whitespace and quotes each token for FTS5.
   Do the same normalization for deduplication, without generating FTS syntax. *)
let words text = String.concat " " (String_util.query_tokens text)
let alternative = function
  | `String text when String.is_valid_utf_8 text && not (String.contains text '\000') ->
    let terms = words text in
    if String_util.is_blank terms then Error "empty search terms" else Ok terms
  | _ -> Error "expected search text"
;;

let distinct ~original alternatives =
  let keep (seen, kept) terms =
    if Terms.mem terms seen then seen, kept
    else Terms.add terms seen, terms :: kept
  in
  List.fold_left keep (Terms.singleton (words original), []) alternatives |> snd |> List.rev
;;

let decode ~selected json =
  let* _ = Fields.object_fields ~context:"curator search" ~required:[ "searches" ] json in
  let* rows = Fields.required_list_field json "searches" in
  let rec collect remaining plan = function
    | [] ->
      if Ids.is_empty remaining then Ok plan
      else Error "a selected fact has no search plan"
    | row :: rest ->
      let* _ =
        Fields.object_fields ~context:"curator query" ~required:(List.map fst properties) row
      in
      let* id = Fields.required_string_field row "fact_id" in
      let* (subject : Ledger.pending_fact) =
        match Ids.find_opt id remaining with
        | Some fact -> Ok fact
        | None -> Error "unknown or repeated search subject"
      in
      let* per_query = Fields.required_int_field row "per_query" in
      if per_query <= 0 then Error "a search must request a positive result count"
      else
        let* terms = Fields.required_list_field row "alternatives" in
        let* alternatives = Fields.decode_list "alternatives" alternative terms in
        let query = { per_query; alternatives = distinct ~original:subject.claim alternatives } in
        collect (Ids.remove id remaining) (Ledger.Fact_map.add subject.fact query plan) rest
  in
  collect (Ids.of_list selected) Ledger.Fact_map.empty rows
;;
