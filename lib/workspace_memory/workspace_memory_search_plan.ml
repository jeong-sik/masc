module Ledger = Workspace_memory_ledger
module Limits = World_memory_search
module Shape = Argument_shape
module Query_key = Keeper_memory_search_index.Query_key
module Queries = Set.Make (Query_key)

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
  { original : string
  ; alternatives : string list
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

(* Model text uses Unicode White_Space. The index splits ASCII whitespace.
   Translate separators only in the query, keeping the exact statements
   and every other byte for the reader. Most inputs need no copy. *)
let for_index text =
  let bytes = lazy (Bytes.of_string text) in
  let rec walk at =
    if at < String.length text then (
      let decoded = String.get_utf_8_uchar text at in
      let width = Uchar.utf_decode_length decoded in
      if text.[at] <> ' ' && Uucp.White.is_white_space (Uchar.utf_decode_uchar decoded)
      then Bytes.fill (Lazy.force bytes) at width ' ';
      walk (at + width))
  in
  walk 0;
  if Lazy.is_val bytes then Bytes.to_string (Lazy.force bytes) else text
;;

let originals ~because:(first, rest) selected =
  let problems = Problems.of_list (first :: rest) in
  List.fold_left (fun plans (f : Ledger.pending_fact) ->
    let query = { original = for_index f.claim; alternatives = []; per_query = Limits.default_limit; problems } in
    Ledger.Fact_map.add f.fact query plans) Ledger.Fact_map.empty selected
;;

(* Charge the raw alternatives against the input limits before coalescing
   equivalent searches for the result allowance. *)
let alternatives items =
  let rec collect bytes left acc = function
    | [] -> Ok (List.rev acc)
    | text :: rest when String.length text <= bytes && left > 0 ->
      if String.contains text '\000'
      then Error "invalid search terms"
      else
        let terms = String_util.query_tokens (for_index text) in
        let count = List.length terms in
        if count > left then Error "too many words in a subject's searches"
        else collect (bytes - String.length text) (left - count) (String.concat " " terms :: acc) rest
    | _ :: _ -> Error "searches exceed a subject's query allowance"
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

(* The schema and reader restrict each row to a selected subject and
   require exactly as many rows as subjects. Reject a repeated identity
   before it can overwrite a plan, even under a second local name. *)
let resolve rows =
  let open Result.Syntax in
  let rec collect plan = function
    | [] -> Ok plan
    | ((subject : Ledger.pending_fact), per_query, terms) :: rest ->
      let* () =
        if Ledger.Fact_map.mem subject.fact plan then Error "repeated search subject" else Ok ()
      in
      let* terms = alternatives terms in
      let original = for_index subject.claim in
      let alternatives = distinct ~original terms in
      (* The original shares the result allowance with all the probes. *)
      if per_query > Limits.max_limit / (1 + List.length alternatives)
      then Error "searches exceed a subject's total result allowance"
      else
        let query = { original; per_query; alternatives; problems = Problems.empty } in
        collect (Ledger.Fact_map.add subject.fact query plan) rest
  in
  collect Ledger.Fact_map.empty rows
;;

let response ~selected =
  let open Shape in
  match selected with
  | [] -> closed (let+ () = need "searches" nothing_in_it in Ledger.Fact_map.empty)
  | _ :: _ ->
    let size = List.length selected in
    let row = closed (
      let+ subject = need "fact_id" (one_of selected)
      and+ per_query = need "per_query" (whole ~least:1 ~most:Limits.max_limit)
      and+ terms = need "alternatives" (many ~most:Limits.max_words text) in
      subject, per_query, terms)
    in
    closed (need "searches" (many ~least:size ~most:size row))
    |> checked resolve
;;

let decode ~selected = Shape.read (response ~selected) "workspace curator search"
