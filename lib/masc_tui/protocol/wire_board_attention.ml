open Json_decode_fields
open Wire_common
open Result.Syntax

let keeper_board_attention_status_path ~keeper =
  Keeper_board_attention_graphql_query.get_path ~keeper:(String.trim keeper)


(** One Keeper's Board-attention judging as the server counts it
    ([Query.keeperBoardAttention]). Read only. *)
type board_attention_waiting = { count : int; oldest_created_at : float }

type board_attention_failed = { count : int; latest_failed_at : float }

(* The partition ledger's own kinds of a record failure that held a root. *)
type board_attention_held_reason =
  | Board_attention_candidate_membership_conflict
  | Board_attention_durable_partition_invariant
  | Board_attention_exact_flow_replayed
  | Board_attention_exact_flow_bookkeeping_failed
  | Board_attention_exact_completion_failed
  | Board_attention_unexpected_worker_failure
  | Board_attention_exact_execution_quarantined

let board_attention_held_reason_to_string = function
  | Board_attention_candidate_membership_conflict ->
      "candidate_membership_conflict"
  | Board_attention_durable_partition_invariant ->
      "durable_partition_invariant"
  | Board_attention_exact_flow_replayed -> "exact_flow_replayed"
  | Board_attention_exact_flow_bookkeeping_failed ->
      "exact_flow_bookkeeping_failed"
  | Board_attention_exact_completion_failed -> "exact_completion_failed"
  | Board_attention_unexpected_worker_failure -> "unexpected_worker_failure"
  | Board_attention_exact_execution_quarantined ->
      "exact_execution_quarantined"

type board_attention_held = {
  reason : board_attention_held_reason;
  count : int;
  latest_blocked_at : float;
}

type board_attention_keeper = {
  keeper_name : string;
  waiting : board_attention_waiting option;
  failed : board_attention_failed option;
  held : board_attention_held list;
}

type board_attention_ledger =
  | Board_attention_candidate_ledger
  | Board_attention_partition_ledger

type board_attention_read_problem =
  | Board_attention_ledger_unavailable
  | Board_attention_rows_unreadable of int

type board_attention_read_error = {
  keeper_name : string;
  ledger : board_attention_ledger;
  problem : board_attention_read_problem;
}

type board_attention_status = {
  keepers : board_attention_keeper list;
  errors : board_attention_read_error list;
}

let board_attention_held_reason_of_wire :
    Keeper_board_attention_graphql_t.held_reason -> board_attention_held_reason =
  function
  | Keeper_board_attention_graphql_t.Held_candidate_membership_conflict ->
      Board_attention_candidate_membership_conflict
  | Keeper_board_attention_graphql_t.Held_durable_partition_invariant ->
      Board_attention_durable_partition_invariant
  | Keeper_board_attention_graphql_t.Held_exact_flow_replayed ->
      Board_attention_exact_flow_replayed
  | Keeper_board_attention_graphql_t.Held_exact_flow_bookkeeping_failed ->
      Board_attention_exact_flow_bookkeeping_failed
  | Keeper_board_attention_graphql_t.Held_exact_completion_failed ->
      Board_attention_exact_completion_failed
  | Keeper_board_attention_graphql_t.Held_unexpected_worker_failure ->
      Board_attention_unexpected_worker_failure
  | Keeper_board_attention_graphql_t.Held_exact_execution_quarantined ->
      Board_attention_exact_execution_quarantined

let board_attention_ledger_of_wire :
    Keeper_board_attention_graphql_t.ledger -> board_attention_ledger =
  function
  | Keeper_board_attention_graphql_t.Ledger_candidate ->
      Board_attention_candidate_ledger
  | Keeper_board_attention_graphql_t.Ledger_partition ->
      Board_attention_partition_ledger

(* A section the server answers as [null] is absent. *)
let decode_board_attention_keeper (k : Keeper_board_attention_graphql_t.keeper)
    : (board_attention_keeper, string) result =
  let* keeper_name =
    required_text ~what:"keeperBoardAttention keeperName" k.keeper_name
  in
  let* waiting =
    match k.waiting with
    | None -> Ok None
    | Some w ->
        let* count =
          nonnegative ~what:"keeperBoardAttention waiting count"
            w.Keeper_board_attention_graphql_t.count
        in
        Ok
          (Some
             ({ count; oldest_created_at = w.oldest_created_at }
               : board_attention_waiting))
  in
  let* failed =
    match k.failed with
    | None -> Ok None
    | Some f ->
        let* count =
          nonnegative ~what:"keeperBoardAttention failed count"
            f.Keeper_board_attention_graphql_t.count
        in
        Ok
          (Some
             ({ count; latest_failed_at = f.latest_failed_at }
               : board_attention_failed))
  in
  let* held =
    map_result
      (fun (h : Keeper_board_attention_graphql_t.held) ->
        let* count =
          nonnegative ~what:"keeperBoardAttention held count"
            h.Keeper_board_attention_graphql_t.count
        in
        Ok
          ({
             reason = board_attention_held_reason_of_wire h.reason;
             count;
             latest_blocked_at = h.latest_blocked_at;
           }
            : board_attention_held))
      k.held
  in
  Ok { keeper_name; waiting; failed; held }

let decode_board_attention_read_error :
    Keeper_board_attention_graphql_t.read_error ->
    (board_attention_read_error, string) result = function
  | Keeper_board_attention_graphql_t.KeeperBoardAttentionLedgerUnavailable e ->
      let* keeper_name =
        required_text ~what:"keeperBoardAttention error keeperName"
          e.Keeper_board_attention_graphql_t.keeper_name
      in
      Ok
        ({
           keeper_name;
           ledger = board_attention_ledger_of_wire e.ledger;
           problem = Board_attention_ledger_unavailable;
         }
          : board_attention_read_error)
  | Keeper_board_attention_graphql_t.KeeperBoardAttentionRowsUnreadable e ->
      let* keeper_name =
        required_text ~what:"keeperBoardAttention error keeperName"
          e.Keeper_board_attention_graphql_t.keeper_name
      in
      let* rows =
        nonnegative ~what:"keeperBoardAttention unreadable rows" e.rows
      in
      Ok
        ({
           keeper_name;
           ledger = board_attention_ledger_of_wire e.ledger;
           problem = Board_attention_rows_unreadable rows;
         }
          : board_attention_read_error)

let decode_board_attention_status json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_board_attention_graphql_t.query_root) =
    try
      Ok
        (Keeper_board_attention_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper Board attention GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper Board attention GraphQL JSON error: " ^ msg)
  in
  let status = root.keeper_board_attention in
  let* keepers = map_result decode_board_attention_keeper status.keepers in
  let* errors = map_result decode_board_attention_read_error status.errors in
  Ok { keepers; errors }
