module Ledger = Workspace_memory_ledger
module Limits = World_memory_search
module Fields = Json_decode_fields
module Ids = Map.Make (String)
module Query_key = Keeper_memory_search_index.Query_key
module Queries = Set.Make (Query_key)

open Result.Syntax

type rejection = Empty_or_partial | Not_json | Invalid_plan

type problem =
  | Template_unavailable
  | Walk_unavailable
  | Walk_stopped
  | No_candidate
  | Http_429
  | Candidate of rejection Exact_lane_slot_outcome.unanswered

module Problems = Set.Make (struct type t = problem let compare = Stdlib.compare end)

type query =
  { alternatives : string list
  ; per_query : int
  ; problems : Problems.t
  }

type t = query Ledger.Fact_map.t

let input selected =
  let subject (id, (item : Ledger.pending_fact)) =
    `Assoc [ "id", `String id; "statement", `String item.claim ]
  in
  let limits = `Assoc
      [ "alternative_bytes", `Int Limits.max_query_bytes
      ; "alternative_words", `Int Limits.max_words
      ; "total_results", `Int Limits.max_limit ]
  in
  `Assoc [ "subjects", `List (List.map subject selected); "limits_per_subject", limits ]
;;

let originals ~because:(first, rest) selected =
  let query =
    { alternatives = []; per_query = Limits.default_limit; problems = Problems.of_list (first :: rest) }
  in
  List.fold_left (fun plans (f : Ledger.pending_fact) -> Ledger.Fact_map.add f.fact query plans)
    Ledger.Fact_map.empty selected
;;

let text = `Assoc [ "type", `String "string"; "minLength", `Int 1 ]
let array item = `Assoc [ "type", `String "array"; "items", item ]
let properties =
  [ "fact_id", text
  ; "per_query", `Assoc [ "type", `String "integer"; "minimum", `Int 1; "maximum", `Int Limits.max_limit ]
  ; "alternatives", `Assoc [ "type", `String "array"; "items", text; "maxItems", `Int Limits.max_words ]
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

(* Charge the raw alternatives against the input limits before coalescing
   equivalent searches for the result allowance. *)
let alternatives items =
  let rec collect bytes left acc = function
    | [] -> Ok (List.rev acc)
    | `String text :: rest when String.length text <= bytes && left > 0 ->
      if not (String.is_valid_utf_8 text) || String.contains text '\000' || String_util.is_blank text
      then Error "invalid search terms"
      else
        let terms = String_util.query_tokens text in
        let count = List.length terms in
        if count > left then Error "too many words in a subject's searches"
        else collect (bytes - String.length text) (left - count) (String.concat " " terms :: acc) rest
    | `String _ :: _ -> Error "searches exceed a subject's query allowance"
    | _ :: _ -> Error "expected search text"
  in
  collect Limits.max_query_bytes Limits.max_words [] items
;;

let distinct ~original alternatives =
  let keep (seen, kept) terms =
    let key = Query_key.of_text terms in
    if Queries.mem key seen then seen, kept
    else Queries.add key seen, terms :: kept
  in
  List.fold_left keep (Queries.singleton (Query_key.of_text original), []) alternatives |> snd |> List.rev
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
        let* terms = alternatives terms in
        let alternatives = distinct ~original:subject.claim terms in
        (* Include the original. Divide before comparing so even [max_int]
           cannot wrap a product of the model's two requested dimensions. *)
        if per_query > Limits.max_limit / (1 + List.length alternatives)
        then Error "searches exceed a subject's total result allowance"
        else
          let query = { per_query; alternatives; problems = Problems.empty } in
          collect (Ids.remove id remaining) (Ledger.Fact_map.add subject.fact query plan) rest
  in
  collect (Ids.of_list selected) Ledger.Fact_map.empty rows
;;
