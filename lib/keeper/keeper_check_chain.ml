module Laws = Failure_progress_laws
module Record = Keeper_check_run_record

type t =
  { task : string
  ; definition_sha256 : Agent_core_sha256.t
  ; artifacts : string list
  }

let of_registration (registration : Record.registration) =
  { task = registration.task
  ; definition_sha256 = registration.definition_sha256
  ; artifacts = registration.artifacts
  }
;;

let equal a b =
  String.equal a.task b.task
  && Agent_core_sha256.equal a.definition_sha256 b.definition_sha256
  && List.equal String.equal a.artifacts b.artifacts
;;

let entry_of_verdict : Keeper_check_ending.verdict -> string Laws.entry = function
  | Passed -> Laws.Cleared
  | Failed { steps; progress = First } -> Laws.entry_of steps Laws.First
  | Failed { steps; progress = Shrunk } -> Laws.entry_of steps Laws.Shrunk
  | Failed { steps; progress = Unread } -> Laws.entry_of steps Laws.Unread
  | Stopped (Not_shrinking { previous; current }) ->
    Laws.entry_of current (Laws.Not_shrinking previous)
  | Stopped (By_check (_ : string)) -> Laws.Uncounted
;;

let entry_of_run (run : Record.run) =
  match run.status with
  | Running -> Laws.Uncounted
  | Ended { outcome = Judged { verdict; status = (_ : Unix.process_status) }; _ } ->
    entry_of_verdict verdict
  | Ended
      { outcome =
          ( Not_judged _
          | Timed_out
          | Box_failed _
          | Command_unreached _
          | Cancelled _
          | Interrupted
          | Run_raised _ )
      ; _
      } -> Laws.Uncounted
;;

let read t record =
  if Record.replay_reached_end record && Record.unreadable_rows record = 0
  then
    Laws.Record_read
      (List.filter_map
         (fun (run : Record.run) ->
            if equal t (of_registration run.registration) then Some (entry_of_run run) else None)
         (Record.runs_in_start_order record))
  else Laws.Record_unread
;;

let verdict t ~record : Keeper_check_verdict.t -> Keeper_check_ending.verdict = function
  | Passed -> Passed
  | Stopped reason -> Stopped (By_check reason)
  | Failed steps ->
    (* A step is its own key. *)
    (match Laws.progress_of Fun.id String.equal (read t record) steps with
     | Laws.First -> Failed { steps; progress = First }
     | Laws.Shrunk -> Failed { steps; progress = Shrunk }
     | Laws.Not_shrinking previous -> Stopped (Not_shrinking { previous; current = steps })
     | Laws.Unread -> Failed { steps; progress = Unread })
;;
