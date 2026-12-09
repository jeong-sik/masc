type schedule_read =
  | Ledger_unreadable
  | Not_scheduled
  | Not_yet_queued
  | Queued
  | Never_queued

type queue_read =
  | Queue_unreadable
  | Queue_holds_it
  | Queue_lacks_it

let fate ~schedule ~on_its_way ~in_running_turn ~queue :
    Patchbay_wake_guard.wake_fate =
  match schedule with
  | Ledger_unreadable | Not_yet_queued -> Patchbay_wake_guard.Wake_waits
  | Not_scheduled ->
      if on_its_way then Patchbay_wake_guard.Wake_waits
      else Patchbay_wake_guard.Wake_never_sent
  | Never_queued -> Patchbay_wake_guard.Wake_ended_without_turn
  | Queued -> (
      if in_running_turn then Patchbay_wake_guard.Wake_taken
      else
        match queue () with
        | Queue_holds_it | Queue_unreadable -> Patchbay_wake_guard.Wake_waits
        | Queue_lacks_it -> Patchbay_wake_guard.Wake_taken)

let schedule_id_hex_length = 24

let schedule_id ~keeper_name ~wake_id =
  let hex =
    Patchbay_progress.digest_parts [ "patchbay-wake"; keeper_name; wake_id ]
  in
  "patchbay-wake-" ^ String.sub hex 0 schedule_id_hex_length
