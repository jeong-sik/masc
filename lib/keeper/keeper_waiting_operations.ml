type waiting =
  | Not_waiting
  | Waiting of { queued : int }

let waiting_of_projection ~store_unavailable ~queued_count ~has_claimable_queued =
  if store_unavailable
  then Error "the chat operation store is unavailable; its counts are from the last good read"
  else if queued_count < 0
  then Error (Printf.sprintf "queued chat operation count %d is negative" queued_count)
  else if queued_count = 0
  then
    if has_claimable_queued
    then Error "a claimable chat operation is reported with a zero queued count"
    else Ok Not_waiting
  else if has_claimable_queued
  then Ok (Waiting { queued = queued_count })
  else Ok Not_waiting
;;

let render = function
  | Not_waiting -> None
  | Waiting { queued } ->
    Some
      (String.concat
         "\n"
         [ "--- Chat Requests Waiting ---"
         ; Printf.sprintf
             "%d chat request(s) are queued for you. At least one is eligible and needs \
              this turn to release the slot."
             queued
         ; "At a safe stopping point, record progress and the next check. If only an \
            external wait remains, use a permitted wake or handoff and finish this turn \
            when the assignment allows. Keep outstanding work open."
         ])
;;

type tracker =
  { mutable told : int
  ; mutable awaiting_answer : int option
  }

let create_tracker () = { told = 0; awaiting_answer = None }

let queued_of = function
  | Not_waiting -> 0
  | Waiting { queued } -> queued
;;

let next tracker waiting =
  let queued = queued_of waiting in
  if queued > tracker.told
  then (
    tracker.awaiting_answer <- Some queued;
    Some waiting)
  else (
    tracker.awaiting_answer <- None;
    tracker.told <- queued;
    None)
;;

let confirm tracker =
  Option.iter (fun queued -> tracker.told <- queued) tracker.awaiting_answer;
  tracker.awaiting_answer <- None
;;

let block tracker ~checkpoint_owner ~request_only_context ~read ~on_unavailable =
  (* Only the observation on the request being prepared can be confirmed
     by its answer. A retry can follow an unanswered request. *)
  tracker.awaiting_answer <- None;
  match checkpoint_owner with
  | Runtime_execution.Official_client -> None
  | Runtime_execution.Masc_agent_core ->
    (match read () with
     | Error detail ->
       on_unavailable detail;
       None
     | Ok waiting ->
       if request_only_context then render waiting
       else Option.bind (next tracker waiting) render)
;;
