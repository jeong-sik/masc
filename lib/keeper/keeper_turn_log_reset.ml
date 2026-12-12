module Laws = Keeper_turn_log_laws
module Closing = Keeper_turn_log_closing
module Recorder = Keeper_turn_log_recorder
module Writer = Keeper_turn_log_writer

type line =
  | No_line
  | Announce of
      { cause : Keeper_turn_log.announced
      ; after : Keeper_turn_log.mark -> Keeper_turn_log.mark
      }
  | Drop of { after : Keeper_turn_log.mark -> Keeper_turn_log.mark }

type 'refused refusal =
  | Path_refused of 'refused
  | Open_not_closed of Closing.not_closed
  | Line_not_written of Recorder.not_recorded
  | Line_not_planned

let run ~at ~new_log_id place ~prepare ~line ~change =
  let checked () = Result.map_error (fun refused -> Path_refused refused) (prepare ()) in
  let written recorded plan =
    match recorded with
    | Error error -> Error (Line_not_written error)
    | Ok Recorder.Nothing_to_append -> Error Line_not_planned
    | Ok (Recorder.Appended { lines = (_ : Keeper_turn_log.line list); at = (_ : Keeper_turn_log_store.appended) })
      -> Ok (change plan)
  in
  (* Keep the append suspended. If sealing moved the checkpoint, even
     the kind of line can change when the path prepares again. *)
  let requirement plan =
    match line plan with
    | No_line -> Laws.Unchanged
    | Drop { after } ->
      Remove (fun () -> Recorder.record_drop ~at ~new_log_id place ~after)
    | Announce { cause; after } ->
      Shrink (fun () -> Recorder.record ~at ~new_log_id place (Writer.Reset { cause; after }))
  in
  let rec prepare ~closed =
    Result.bind (checked ()) (fun plan ->
      drive (Laws.prepare_change closed plan (requirement plan)))
  and drive = function
    | Laws.Recheck -> prepare ~closed:true
    | Install plan -> Ok (change plan)
    | Write_line (plan, append) -> written (append ()) plan
    | Seal (plan, append) ->
      (match Closing.close_open place with
       | Nothing_open -> drive (Laws.sealed plan append false)
       | Closed_open _ -> drive (Laws.sealed plan append true)
       | Not_closed error -> Error (Open_not_closed error))
  in
  prepare ~closed:false
;;

let refusal_to_string refused_to_string = function
  | Path_refused refused -> refused_to_string refused
  | Open_not_closed error ->
    "the head's open messages were not closed: " ^ Closing.not_closed_to_string error
  | Line_not_written error ->
    "the turn log line was not written: " ^ Recorder.not_recorded_to_string error
  | Line_not_planned -> "the turn log planned no reset line"
;;
