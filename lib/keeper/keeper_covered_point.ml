module Log = Keeper_turn_log
module Store = Keeper_turn_log_store
module Scan = Private_jsonl_scan

type unread_lines =
  | No_reset
  | Reset_at of { offset : int }
  | Not_scanned of { detail : string }

type unresolved =
  | Other_trace of { covered : string }
  | History_shorter of
      { closed_messages : int
      ; in_hand : int
      }
  | History_starts_after of
      { closed_messages : int
      ; first_message : int
      }
  | Reset_unread of { offset : int }
  | Turn_log_unread of { detail : string }

type place =
  | Covered of { end_atom : int }
  | Nothing_read
  | Front_unresolved of unresolved

type t =
  { place : place
  ; working_state : string option
  }

module Front = Librarian_observation_laws.Front

let read_unread_lines ~turns_path ~turn_log ~offset ~covered ~request ~line
    ~(within : Librarian_log.within) =
  let not_scanned fmt = Printf.ksprintf (fun detail -> Not_scanned { detail }) fmt in
  let partial =
    match within with Whole -> false | Item _ | Bound_item _ -> true
  in
  let step reader (_ : int) (scanned : Store.scanned) =
    let kind : Front.row =
      match scanned.line with
      | Error _ | Ok (Log.Log_started _) -> Broken
      | Ok (Log.Opened _) -> Opens
      | Ok (Log.Closed _) -> Closes
      | Ok (Log.Reset _) -> Resets
    in
    match Front.inspect line partial request scanned.at scanned.past kind with
    | Pass when scanned.at = line ->
      (match scanned.line with
       | Ok (Log.Closed { after; _ } | Log.Reset { after; _ }) ->
         let intact =
           partial &&
           Librarian_unread.can_resume reader
             (Librarian_cursor.of_position ~file:turn_log ~offset ~covered (Through { line; within }))
         in
         if Front.joins ( = ) line scanned.past offset covered after partial intact
         then Scan.Continue scanned.past
         else Scan.Stop (not_scanned "the unit at byte %d no longer matches the read end" line)
       | Ok (Log.Log_started _ | Log.Opened _) | Error _ ->
         Scan.Stop (not_scanned "byte %d ends no unit" line))
    | Pass -> Scan.Continue scanned.past
    | Reset -> Scan.Stop (Reset_at { offset = scanned.at })
    | Reject ->
      Scan.Stop (not_scanned "invalid turn log row or boundary at byte %d" scanned.at)
  in
  let from = Front.start line request in
  if from < 0 then not_scanned "negative turn log position %d" from
  else
    match Store.read_for_scan turns_path with
    | Error error -> Not_scanned { detail = Store.read_error_to_string error }
    | Ok None -> not_scanned "the turn log has no start"
    | Ok (Some reader) ->
      let observed = Some reader.start.id in
      if not (Front.anchor Log.Log_id.equal turn_log observed)
      then not_scanned "a different turn log occupies this path"
      else (
        match Store.scan_from reader ~from ~require_row:true ~init:from ~f:(step reader) with
        | Ok (Scan.Stopped found) -> found
        | Ok (Scan.Reached_end past) ->
          let clean = Front.reached line request past in
          (match Front.resolve Log.Log_id.equal (At (turn_log, line, partial)) observed clean with
           | Carry -> No_reset
           | Continue -> not_scanned "the turn log ended at %d before the named positions" past)
        | Error (Scan.Not_a_row_start { from; length }) ->
          not_scanned "byte %d starts no line of the turn log, which is %d bytes long" from length
        | Error (Scan.Scan_failed error) -> Not_scanned { detail = Scan.error_to_string error })
;;

(* The same reading as the turn boundary's ([Keeper_turn_driver_try_provider.
   turn_starts]): a count of closed messages becomes the atom that opens at or
   after it, once the list in hand is known to reach that count on the same
   trace. How far into its last unit the writer read ([Through.within]) is
   already in [covered], which is where the stores ended at that position.
   The turn log is scanned last, and only for a view the two cheap checks
   pass. *)
let place_of ~trace_id ~openings ~unread_lines ~covers_through ~(covered : Log.mark) =
  match (covers_through : Librarian_log.position) with
  | Librarian_log.Before_first -> Nothing_read
  | Librarian_log.Through { line; within } ->
    if not (String.equal covered.trace trace_id)
    then Front_unresolved (Other_trace { covered = covered.trace })
    else (
      match
        Runtime_model_input_tail_window.atom_at_or_after openings ~message:covered.closed_messages
      with
      | Runtime_model_input_tail_window.Past_list ->
        Front_unresolved
          (History_shorter
             { closed_messages = covered.closed_messages
             ; in_hand = Runtime_model_input_tail_window.openings_message_end openings
             })
      | Runtime_model_input_tail_window.Before_list ->
        Front_unresolved
          (History_starts_after
             { closed_messages = covered.closed_messages
             ; first_message = Runtime_model_input_tail_window.openings_first_message openings
             })
      | Runtime_model_input_tail_window.Position end_atom ->
        (match (unread_lines ~line ~within : unread_lines) with
         | Reset_at { offset } -> Front_unresolved (Reset_unread { offset })
         | Not_scanned { detail } -> Front_unresolved (Turn_log_unread { detail })
         | No_reset -> Covered { end_atom }))
;;

let of_view
      ~trace_id
      ~openings
      ~unread_lines
      ({ covers_through; covered; working_state; _ } : Librarian_writer.view)
  =
  { place = place_of ~trace_id ~openings ~unread_lines ~covers_through ~covered; working_state }
;;

let read ~(config : Workspace.config) ~keeper_name ~trace_id ~openings =
  match Keeper_memory_writers.find ~base_path:config.base_path with
  | None -> Error `Writers_not_started
  | Some writers ->
    (match Librarian_writers.view writers keeper_name with
     | Ok view ->
       let turns_path =
         Store.path_for_keepers_dir
           ~keepers_dir:(Workspace.keepers_runtime_dir config)
           ~keeper_id:keeper_name
       in
       let unread_lines = read_unread_lines ~turns_path ~turn_log:view.turn_log
           ~offset:view.turn_log_offset ~covered:view.covered ~request:None in
       Ok (of_view ~trace_id ~openings ~unread_lines view)
     | Error ((`Booting | `Stopped (_ : Librarian_store.stop) | `No_writer) as no_view) ->
       Error no_view)
;;
