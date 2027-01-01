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

let for_index = Workspace_memory_terms.for_index

type image = Ledger.fact_ref -> Keeper_memory_commit_notifications.snapshot option

type expansion =
  { question : string
  ; rows : (Ledger.fact_ref * Keeper_memory_commit_notifications.snapshot * string list * int) list
  }

(* A model sees the entire group. Its words for one subject may have
   come from another, even when their owners and statements differ. *)
let retain ~image ~prompt ~selected plans =
  let rec collect rows = function
    | [] -> Some { question = Agent_core_sha256.hex prompt; rows = List.rev rows }
    | (item : Ledger.pending_fact) :: rest ->
      match image item.fact, Ledger.Fact_map.find_opt item.fact plans with
      | Some stamp, Some query when Problems.is_empty query.problems ->
        collect ((item.fact, stamp, query.alternatives, query.per_query) :: rows) rest
      | None, _ | Some _, (None | Some _) -> None
  in
  collect [] selected
;;

let revalidate ~image ~prompt ~selected saved =
  let rec restore plans rows subjects =
    match rows, subjects with
    | [], [] -> Some plans
    | (fact, stamp, alternatives, per_query) :: rest, (item : Ledger.pending_fact) :: more
      when Ledger.compare_fact_ref fact item.fact = 0 && image fact = Some stamp ->
      let query = { original = for_index item.claim; alternatives; per_query; problems = Problems.empty } in
      restore (Ledger.Fact_map.add fact query plans) rest more
    | [], _ :: _ | _ :: _, ([] | _ :: _) -> None
  in
  if String.equal saved.question (Agent_core_sha256.hex prompt)
  then restore Ledger.Fact_map.empty saved.rows selected
  else None
;;

let originals ~because:(first, rest) selected =
  let problems = Problems.of_list (first :: rest) in
  List.fold_left (fun plans (f : Ledger.pending_fact) ->
    let query = { original = for_index f.claim; alternatives = []; per_query = Limits.default_limit; problems } in
    Ledger.Fact_map.add f.fact query plans) Ledger.Fact_map.empty selected
;;

type violation =
  | Wrong_count
  | Wrong_shape
  | Repeated_subject
  | Null_character
  | Alternative_bytes
  | Alternative_words
  | Result_limit

let explain = function
  | Wrong_count -> "wrong number of search subjects"
  | Wrong_shape -> "invalid search response"
  | Repeated_subject -> "repeated search subject"
  | Null_character -> "invalid search terms"
  | Alternative_bytes -> "searches exceed a subject's query allowance"
  | Alternative_words -> "too many words in a subject's searches"
  | Result_limit -> "searches exceed a subject's total result allowance"
;;

(* Charge the raw alternatives against the input limits before coalescing
   equivalent searches for the result allowance. *)
let alternatives items =
  let rec collect bytes left acc = function
    | [] -> Ok (List.rev acc)
    | text :: _ when String.length text > bytes -> Error Alternative_bytes
    | _ :: _ when left <= 0 -> Error Alternative_words
    | text :: rest ->
      if String.contains text '\000'
      then Error Null_character
      else
        let terms = String_util.query_tokens (for_index text) in
        let count = List.length terms in
        if count > left then Error Alternative_words
        else collect (bytes - String.length text) (left - count) (String.concat " " terms :: acc) rest
  in
  collect Limits.max_query_bytes Limits.max_words [] items
;;

let distinct ~searched alternatives =
  let keep (seen, kept) terms =
    let key = Query_key.of_text terms in
    if Queries.mem key seen then seen, kept
    else Queries.add key seen, terms :: kept
  in
  let seen = Queries.of_list (List.map Query_key.of_text searched) in
  List.fold_left keep (seen, []) alternatives |> snd |> List.rev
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
        if Ledger.Fact_map.mem subject.fact plan then Error Repeated_subject else Ok ()
      in
      let* terms = alternatives terms in
      let original = for_index subject.claim in
      let alternatives = distinct ~searched:[original] terms in
      (* The original shares the result allowance with all the probes. *)
      if per_query > Limits.max_limit / (1 + List.length alternatives)
      then Error Result_limit
      else
        let query = { original; per_query; alternatives; problems = Problems.empty } in
        collect (Ledger.Fact_map.add subject.fact query plan) rest
  in
  collect Ledger.Fact_map.empty rows
;;

let key = "searches"

(* LF separates independent searches. Each line costs at least one
   word. Bound the split even for a reply consisting entirely of LFs. *)
let phrases text =
  let open Result.Syntax in
  let length = String.length text in
  let rec collect first left acc =
    if left = 0 then Error "has too many search phrases"
    else
      let stop = Option.value ~default:length (String.index_from_opt text first '\n') in
      let line = String.sub text first (stop - first) in
      let* phrase = Shape.read Shape.text "search phrase" (`String line) in
      if stop = length then Ok (List.rev (phrase :: acc))
      else collect (stop + 1) (left - 1) (phrase :: acc)
  in
  if length = 0 then Ok [] else collect 0 Limits.max_words []
;;

(* A limit on the number of phrases cannot bound the words inside them.
   Offer one spelling with a single space within a phrase and LF between
   phrases. The reader counts the raw bytes and Unicode words independently
   even when the client does not enforce a pattern. *)
let terms_shape =
  let pattern = Printf.sprintf {|^([^\s]+([ \n][^\s]+){0,%d})?$|} (Limits.max_words - 1) in
  Shape.any_text
  |> Shape.checked phrases
  |> Shape.marked ("pattern", `String pattern)
  |> Shape.told
       (Printf.sprintf
          "One phrase per line, or the empty string for no extra searches. \
           Use a single space between words. All lines together may use at most \
           %d words and %d UTF-8 bytes, counting repeats and excluding line breaks."
          Limits.max_words Limits.max_query_bytes)
;;

let alternate_queries ~searched =
  let open Shape in
  closed (
    let+ subject = may "subject" text
    and+ event = may "event" text
    and+ alternative = may "alternative" text in
    List.filter_map Fun.id [subject; event; alternative])
  |> checked (fun queries ->
    alternatives queries |> Result.map_error explain |> Result.map (distinct ~searched))
;;

let depth_shape =
  Shape.whole ~least:1 ~most:Limits.max_limit
  |> Shape.told
       (Printf.sprintf
          "Results per search. Multiply by the number of distinct searches including \
           the original. The product must be at most %d for this row."
          Limits.max_limit)
;;

let proposals ~selected =
  let open Shape in
  match selected with
  | [] -> closed (let+ () = need key nothing_in_it in Ok Ledger.Fact_map.empty)
  | _ :: _ ->
    let size = List.length selected in
    let row = closed (
      let+ subject = need "fact_id" (one_of selected)
      and+ per_query = need "per_query" depth_shape
      and+ terms = need "alternative_lines" terms_shape in
      subject, per_query, terms)
    in
    closed (let+ rows = need key (many ~least:size ~most:size row) in resolve rows)
;;

let response ~selected =
  proposals ~selected |> Shape.checked (Result.map_error explain)
;;

let contract ~selected =
  let shape = proposals ~selected in
  let read json =
    match Shape.read shape "workspace curator search" json with
    | Ok result -> result
    | Error _ ->
      (* The closed reader checks the list length before any row.
         Only distinguish that failure for an otherwise exact envelope.
         Never interpret the error text or read a row again. *)
      match json with
      | `Assoc [name, `List rows]
        when String.equal name key && List.compare_lengths rows selected <> 0 -> Error Wrong_count
      | _ -> Error Wrong_shape
  in
  Shape.schema shape, read
;;

let decode ~selected = Shape.read (response ~selected) "workspace curator search"
