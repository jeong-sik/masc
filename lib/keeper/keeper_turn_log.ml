module Digest = Agent_core.Checkpoint_objects

module Log_id = struct
  type t = string

  let length = 32

  let is_lower_hex = function
    | '0' .. '9' | 'a' .. 'f' -> true
    | _ -> false
  ;;

  let of_string text =
    if String.length text = length && String.for_all is_lower_hex text then Some text else None
  ;;

  let to_string id = id
  let fresh () = Random_id.hex ~bytes:(length / 2)
  let equal = String.equal
end

type mark =
  { trace : string
  ; closed_messages : int
  ; session : string
  ; history_bytes : int
  ; internal_bytes : int
  ; chat_bytes : int
  ; external_rows : int
  }

type slice =
  { bundle : Digest.digest
  ; skip : int
  ; take : int
  }

type outcome =
  | Completed
  | Errored
  | Cancelled
  | Save_failed
  | Stale_save
  | Close_missing
  | Process_exited
  | Rolled_over

type announced =
  | Cleared
  | Recovered

type reset_cause =
  | Announced of announced
  | Unannounced

type goal_shown =
  { goal : string
  ; shown : string
  }

type task_evidence =
  | No_task
  | Task_source_unavailable
  | Task of
      { task : Keeper_id.Task_id.t
      ; goals : goal_shown list option
      }

type board_event =
  | Post_created
  | Post_updated
  | Comment_added of { comment : string }
  | Reaction_changed of { by : string }
  | Vote_cast of { by : string }

type board_item =
  { post : string
  ; author : string
  ; event : board_event
  }

type completion_judge =
  | Human_operator of { operator : string }
  | System_agent of { run : string }

type stimulus =
  | Board of board_item
  | Board_routing_pending of board_item
  | Board_attention of
      { candidate : string
      ; item : board_item
      }
  | Bootstrap
  | Tool_result of { receipt : string }
  | Fusion of { run : string }
  | Schedule of
      { schedule : string
      ; occurrence : string
      }
  | Connector of { attention : string }
  | Hitl of { approval : string }
  | Ask of { ask : string }
  | Completion_rejected of
      { task : string
      ; verification : string
      ; judge : completion_judge
      }
  | Completion_approved of
      { task : string
      ; verification : string
      ; judge : completion_judge
      }
  | Task_cancelled of
      { task : string
      ; by : string
      }
  | Workspace_message of
      { request : string
      ; from : string
      }
  | Delegate of
      { operation : string
      ; keeper : string
      }
  | Composition of
      { request : string
      ; tool : string
      }
  | Fork of { fork : string; receipt : string }
  | Owned_job of { job : string }
  | Check_run of { run : string }
  | Patchbay_event of { event : string }

type line =
  | Log_started of
      { id : Log_id.t
      ; at : float
      ; mark : mark
      }
  | Opened of
      { at : float
      ; turn_ref : Ids.Turn_ref.t
      ; runtime : string
      ; task : task_evidence
      ; stimuli : stimulus list
      ; baseline : mark
      }
  | Closed of
      { turn : int
      ; at : float
      ; outcome : outcome
      ; after : mark
      ; unattributed : slice list
      ; own : slice list
      }
  | Reset of
      { at : float
      ; cause : reset_cause
      ; before : mark
      ; after : mark
      ; closed_before : slice list
      }

type boundary =
  | Starts_at of mark
  | Ends_unit of
      { through : mark
      ; next : mark
      }
  | Moves_nothing

let boundary = function
  | Log_started { mark; _ } -> Starts_at mark
  | Closed { after; _ } -> Ends_unit { through = after; next = after }
  | Reset { before; after; _ } -> Ends_unit { through = before; next = after }
  | Opened _ -> Moves_nothing
;;

type position =
  | Nothing_written
  | Between_turns
  | Turn_open of
      { opened : int
      ; reset_since : bool
      }

type order_error =
  | Not_started
  | Started_twice
  | Opened_while_open of { opened : int }
  | Closed_without_open
  | Closed_another_turn of
      { opened : int
      ; closed : int
      }
  | Own_after_reset of { opened : int }

module Laws = Keeper_turn_log_laws

let step position ~offset line =
  let phase =
    match position with
    | Nothing_written -> Laws.Blank
    | Between_turns -> Between
    | Turn_open { opened; reset_since } -> In_turn (opened, reset_since)
  in
  let row =
    match line with
    | Log_started _ -> Laws.Start
    | Opened _ -> Admission offset
    | Closed { turn; own; _ } -> End_turn (turn, not (List.is_empty own))
    | Reset _ -> Reset
  in
  match Laws.advance phase row with
  | Inl Blank -> Ok Nothing_written
  | Inl Between -> Ok Between_turns
  | Inl (In_turn (opened, reset_since)) -> Ok (Turn_open { opened; reset_since })
  | Inr Missing_start -> Error Not_started
  | Inr Duplicate_start -> Error Started_twice
  | Inr (Duplicate_open opened) -> Error (Opened_while_open { opened })
  | Inr Missing_open -> Error Closed_without_open
  | Inr (Wrong_turn (opened, closed)) -> Error (Closed_another_turn { opened; closed })
  | Inr (Claim_after_reset opened) -> Error (Own_after_reset { opened })
;;

let order_error_to_string = function
  | Not_started -> "a line comes before the log's start"
  | Started_twice -> "the log starts twice"
  | Opened_while_open { opened } ->
    Printf.sprintf "a turn opens while the turn opened at %d is open" opened
  | Closed_without_open -> "a turn closes with no turn open"
  | Closed_another_turn { opened; closed } ->
    Printf.sprintf "the turn opened at %d closes while the one opened at %d is open" closed
      opened
  | Own_after_reset { opened } ->
    Printf.sprintf "the turn opened at %d names messages as its own after a reset" opened
;;

let counts_as_restart = function
  | Announced Cleared | Unannounced -> true
  | Announced Recovered -> false
;;
