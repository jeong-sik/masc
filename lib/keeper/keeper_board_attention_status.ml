(* See keeper_board_attention_status.mli. *)

module Candidate = Keeper_board_attention_candidate
module Partition = Keeper_board_attention_partition

type waiting =
  { count : int
  ; oldest_created_at : float
  }

type failed =
  { count : int
  ; latest_failed_at : float
  }

type held_reason =
  | Candidate_membership_conflict
  | Durable_partition_invariant
  | Exact_flow_replayed
  | Exact_flow_bookkeeping_failed
  | Exact_completion_failed
  | Unexpected_worker_failure
  | Exact_execution_quarantined
[@@deriving enumerate]

let held_reason_of_blocked : Partition.blocked_reason -> held_reason = function
  | Partition.Candidate_membership_conflict _ -> Candidate_membership_conflict
  | Partition.Durable_partition_invariant _ -> Durable_partition_invariant
  | Partition.Exact_flow_replayed _ -> Exact_flow_replayed
  | Partition.Exact_flow_bookkeeping_failed _ -> Exact_flow_bookkeeping_failed
  | Partition.Exact_completion_failed _ -> Exact_completion_failed
  | Partition.Unexpected_worker_failure _ -> Unexpected_worker_failure
  | Partition.Exact_execution_quarantined _ -> Exact_execution_quarantined
;;

let held_reason_to_string = function
  | Candidate_membership_conflict -> "candidate_membership_conflict"
  | Durable_partition_invariant -> "durable_partition_invariant"
  | Exact_flow_replayed -> "exact_flow_replayed"
  | Exact_flow_bookkeeping_failed -> "exact_flow_bookkeeping_failed"
  | Exact_completion_failed -> "exact_completion_failed"
  | Unexpected_worker_failure -> "unexpected_worker_failure"
  | Exact_execution_quarantined -> "exact_execution_quarantined"
;;

type held =
  { reason : held_reason
  ; count : int
  ; latest_blocked_at : float
  }

type keeper_status =
  { keeper_name : string
  ; waiting : waiting option
  ; failed : failed option
  ; held : held list
  }

type ledger =
  | Candidate_ledger
  | Partition_ledger

type read_problem =
  | Ledger_unavailable
  | Rows_unreadable of int

type read_error =
  { keeper_name : string
  ; ledger : ledger
  ; problem : read_problem
  }

type t =
  { keepers : keeper_status list
  ; errors : read_error list
  }

let waiting_of partitions =
  List.fold_left
    (fun (waiting : waiting option) (partition : Partition.t) ->
       match partition.state with
       | Partition.Ready ->
         (match waiting with
          | None -> Some { count = 1; oldest_created_at = partition.created_at }
          | Some waiting ->
            Some
              { count = waiting.count + 1
              ; oldest_created_at = Float.min waiting.oldest_created_at partition.created_at
              })
       | Partition.Running _
       | Partition.Completed _
       | Partition.Failed _
       | Partition.Settled _
       | Partition.Blocked _ -> waiting)
    None
    partitions
;;

let failed_at (candidate : Candidate.candidate) =
  match candidate.status with
  | Candidate.Judgment_failed { failure; _ }
  | Candidate.Consumed { resolution = Candidate.Failed_and_delivered { failure; _ }; _ } ->
    Some failure.failed_at
  | Candidate.Pending _
  | Candidate.Judged _
  | Candidate.Consumed { resolution = Candidate.Judged_and_delivered _; _ } -> None
;;

let failed_of candidates =
  List.fold_left
    (fun (failed : failed option) candidate ->
       match failed_at candidate, failed with
       | None, _ -> failed
       | Some at, None -> Some { count = 1; latest_failed_at = at }
       | Some at, Some failed ->
         Some
           { count = failed.count + 1
           ; latest_failed_at = Float.max failed.latest_failed_at at
           })
    None
    candidates
;;

let blocked_at_for reason (partition : Partition.t) =
  match partition.state with
  | Partition.Blocked { reason = blocked; blocked_at } when held_reason_of_blocked blocked = reason ->
    Some blocked_at
  | Partition.Blocked _
  | Partition.Ready
  | Partition.Running _
  | Partition.Completed _
  | Partition.Failed _
  | Partition.Settled _ -> None
;;

let held_of partitions =
  List.filter_map
    (fun reason ->
       match List.filter_map (blocked_at_for reason) partitions with
       | [] -> None
       | first :: rest as times ->
         Some
           { reason
           ; count = List.length times
           ; latest_blocked_at = List.fold_left Float.max first rest
           })
    all_of_held_reason
;;

let of_ledgers ~keeper_name ~partitions ~candidates =
  { keeper_name
  ; waiting = waiting_of partitions
  ; failed = failed_of candidates
  ; held = held_of partitions
  }
;;

(* A Keeper whose ledger could not be read is left out of [keepers]: an absent
   section there means "none", and an unread ledger is not none. *)
let read_keeper ~base_path keeper_name =
  (* The answer names the ledger; the log keeps why it could not be read. *)
  let unavailable ledger detail =
    Log.Keeper.warn
      ~keeper_name
      "Board attention status: %s ledger unreadable: %s"
      (match ledger with
       | Candidate_ledger -> "candidate"
       | Partition_ledger -> "partition")
      detail;
    { keeper_name; ledger; problem = Ledger_unavailable }
  in
  match
    ( Partition.load ~base_path ~keeper_name
    , Candidate.load_candidates_with_rejections ~base_path ~keeper_name )
  with
  | Error partition_detail, Error candidate_detail ->
    ( None
    , [ unavailable Candidate_ledger candidate_detail
      ; unavailable Partition_ledger partition_detail
      ] )
  | Error detail, Ok _ -> None, [ unavailable Partition_ledger detail ]
  | Ok _, Error detail -> None, [ unavailable Candidate_ledger detail ]
  | Ok partitions, Ok (candidates, rejected) ->
    let errors =
      match rejected with
      | [] -> []
      | _ :: _ ->
        [ { keeper_name
          ; ledger = Candidate_ledger
          ; problem = Rows_unreadable (List.length rejected)
          }
        ]
    in
    Some (of_ledgers ~keeper_name ~partitions ~candidates), errors
;;

let read ~base_path ~keeper_names =
  let keepers, errors =
    List.fold_left
      (fun (keepers, errors) keeper_name ->
         let status, keeper_errors = read_keeper ~base_path keeper_name in
         ( (match status with
            | Some status -> status :: keepers
            | None -> keepers)
         , List.rev_append keeper_errors errors ))
      ([], [])
      keeper_names
  in
  { keepers = List.rev keepers; errors = List.rev errors }
;;

let ledger_to_string = function
  | Candidate_ledger -> "candidate"
  | Partition_ledger -> "partition"
;;

let read_error_to_string (error : read_error) =
  let problem =
    match error.problem with
    | Ledger_unavailable -> "unavailable"
    | Rows_unreadable rows -> Printf.sprintf "%d unreadable row(s)" rows
  in
  Printf.sprintf
    "Keeper %s Board-attention %s ledger: %s"
    error.keeper_name
    (ledger_to_string error.ledger)
    problem
;;

let read_problem_to_yojson = function
  | Ledger_unavailable -> `Assoc [ "kind", `String "ledger_unavailable" ]
  | Rows_unreadable rows ->
    `Assoc [ "kind", `String "rows_unreadable"; "rows", `Int rows ]
;;

let option_to_yojson to_yojson = function
  | None -> `Null
  | Some value -> to_yojson value
;;

let keeper_status_to_yojson (status : keeper_status) =
  `Assoc
    [ "keeper_name", `String status.keeper_name
    ; ( "waiting"
      , option_to_yojson
          (fun (waiting : waiting) ->
             `Assoc
               [ "count", `Int waiting.count
               ; "oldest_created_at", `Float waiting.oldest_created_at
               ])
          status.waiting )
    ; ( "failed"
      , option_to_yojson
          (fun (failed : failed) ->
             `Assoc
               [ "count", `Int failed.count
               ; "latest_failed_at", `Float failed.latest_failed_at
               ])
          status.failed )
    ; ( "held"
      , `List
          (List.map
             (fun (held : held) ->
                `Assoc
                  [ "reason", `String (held_reason_to_string held.reason)
                  ; "count", `Int held.count
                  ; "latest_blocked_at", `Float held.latest_blocked_at
                  ])
             status.held) )
    ]
;;

let read_error_to_yojson (error : read_error) =
  `Assoc
    [ "keeper_name", `String error.keeper_name
    ; "ledger", `String (ledger_to_string error.ledger)
    ; "problem", read_problem_to_yojson error.problem
    ]
;;

let to_yojson status =
  `Assoc
    [ "keepers", `List (List.map keeper_status_to_yojson status.keepers)
    ; "errors", `List (List.map read_error_to_yojson status.errors)
    ]
;;
