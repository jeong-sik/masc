module Inputs = Workspace_memory_inputs
module Counts = Map.Make (String)

type operation = Search | Classify
type receipt =
  | Dispatched
  | Wait_ended of Exact_lane_walk.wait_end * float

type withdrawal =
  | Read_scope_changed
  | Pass_retired
  | Lane_changed
  | Input_committed of Inputs.losses

type walk =
  { dispatched : int
  ; granted : int
  ; stopped : int
  ; wait_ms : float
  }

type t =
  { search : walk
  ; classify : walk
  ; search_reuses : int
  ; search_rejections : int Counts.t
  ; withdrawals : int Counts.t
  ; input_checks : int Counts.t
  ; continuity_checks : int Counts.t
  }

let empty =
  let walk = { dispatched = 0; granted = 0; stopped = 0; wait_ms = 0. } in
  { search = walk; classify = walk; search_reuses = 0
  ; search_rejections = Counts.empty
  ; withdrawals = Counts.empty; input_checks = Counts.empty; continuity_checks = Counts.empty }
;;

let record t operation receipt =
  let add walk = match receipt with
    | Dispatched -> { walk with dispatched = walk.dispatched + 1 }
    | Wait_ended (result, elapsed_ms) ->
      let walk = { walk with wait_ms = walk.wait_ms +. elapsed_ms } in
      match result with
      | Seat_granted -> { walk with granted = walk.granted + 1 }
      | Wait_stopped -> { walk with stopped = walk.stopped + 1 }
  in
  match operation with
  | Search -> { t with search = add t.search }
  | Classify -> { t with classify = add t.classify }
;;

let reuse_search t = { t with search_reuses = t.search_reuses + 1 }

let interruption = function
  | Inputs.Read_unverified -> "read_unverified"
  | Notice_without_proof -> "notice_without_proof"
  | Disconnected_notices -> "disconnected_notices"
  | Read_outside_chain -> "read_outside_chain"
  | Predecessor_mismatch -> "predecessor_mismatch"
;;

(* Only these closed labels can enter the counts. The same projection
   describes a single withdrawal and the history. Each loss is distinct
   in Inputs, but multiple broken proofs still fail one continuity check. *)
let describe = function
  | Read_scope_changed -> "read_scope_changed", [], []
  | Pass_retired -> "pass_retired", [], []
  | Lane_changed -> "lane_changed", [], []
  | Input_committed (first, rest) ->
    let add loss (checks, breaks) =
      let simple code = code :: checks, breaks in
      match loss with
      | Inputs.Subject_affected -> simple "subject"
      | Neighbor_affected -> simple "neighbor"
      | Conflict_unconfirmed -> simple "conflict"
      | Previous_claims_unconfirmed -> simple "previous_claims"
      | Source_bound_committed -> simple "source_bound"
      | Continuity_unconfirmed why ->
        let checks = if List.is_empty breaks then "continuity" :: checks else checks in
        checks, interruption why :: breaks
    in
    let checks, breaks = List.fold_right add (first :: rest) ([], []) in
    "input_committed", checks, breaks
;;

let incr counts code =
  Counts.update code (function None -> Some 1 | Some n -> Some (n + 1)) counts
;;

let reject_search t (reason : Workspace_memory_search_plan.violation) =
  let code = match reason with
    | Wrong_count -> "wrong_count"
    | Wrong_shape -> "wrong_shape"
    | Repeated_subject -> "repeated_subject"
    | Null_character -> "null_character"
    | Alternative_bytes -> "alternative_bytes"
    | Alternative_words -> "alternative_words"
    | Result_limit -> "result_limit"
  in
  { t with search_rejections = incr t.search_rejections code }
;;

let withdraw t why =
  let reason, checks, breaks = describe why in
  { t with withdrawals = incr t.withdrawals reason
         ; input_checks = List.fold_left incr t.input_checks checks
         ; continuity_checks = List.fold_left incr t.continuity_checks breaks }
;;

let withdrawal_json why =
  let reason, checks, breaks = describe why in
  let strings key = function
    | [] -> []
    | codes -> [key, `List (List.map (fun code -> `String code) codes)]
  in
  `Assoc (("kind", `String "withdrawn") :: ("reason", `String reason)
          :: (strings "input_checks" checks @ strings "continuity_checks" breaks))
;;

let to_json ~since t =
  let walk w =
    `Assoc [ "dispatched", `Int w.dispatched
           ; "granted", `Int w.granted
           ; "stopped", `Int w.stopped
           ; "wait_ms", `Float w.wait_ms ]
  in
  let counts labels =
    `Assoc (Counts.bindings labels |> List.map (fun (code, n) -> code, `Int n))
  in
  `Assoc [ "since", `String since
         ; "search", walk t.search
         ; "classify", walk t.classify
         ; "search_reuses", `Int t.search_reuses
         ; "search_rejections", counts t.search_rejections
         ; "withdrawals", counts t.withdrawals
         ; "input_checks", counts t.input_checks
         ; "continuity_checks", counts t.continuity_checks ]
;;
