module Log = Keeper_turn_log
module Store = Keeper_turn_log_store
module Scan = Private_jsonl_scan

type unread_lines =
  | No_reset of { read_through : int option }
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
module Window = Runtime_model_input_tail_window

(* A comparison needs the full mark only at [line]. Everywhere else it
   needs just the row kind. Recheck the bytes from every locked window,
   never a timestamp, a file size or a writer notification. Retain no raw
   row, task, trace, or verdict. In particular, invalid rows go through
   the decoder again, including its diagnostics. *)
module Recent = struct
  module Hash = Agent_core_sha256
  module Logs = Ephemeron.K1.Make (struct
      type t = Log.Log_id.t

      let equal (a : t) b = a == b
      let hash id = Hashtbl.hash (Log.Log_id.to_string id)
    end)

  type entry = { digest : Hash.t; kind : Front.row }
  type index = (int, entry) Hashtbl.t

  let logs : index Logs.t = Logs.create 16
  let mutex = Stdlib.Mutex.create ()

  (* Keep at most one scan per live log identity. Bound the retained
     digests by one decode chunk. Exhaustion only means decoding again. *)
  let max_entries = Scan.max_chunk_bytes / Hash.digest_size

  let find id = Stdlib.Mutex.protect mutex (fun () -> Logs.find_opt logs id)

  let publish id next =
    Stdlib.Mutex.protect mutex (fun () -> Logs.replace logs id next)
  ;;
end

(* A line that ends a unit: where the stores ended, and the byte the
   [Opened] line of the turn it closed starts at. *)
type unit_line =
  { after : Log.mark
  ; opened : int option
  }

type observation =
  { at : int
  ; past : int
  ; kind : Front.row
  ; ends : unit_line option
  ; entry : Recent.entry option
  }

let classify row : Front.row * unit_line option =
  match Keeper_turn_log_decode.row row with
  | Error _ | Ok (Log.Log_started _) -> Broken, None
  | Ok (Log.Opened _) -> Opens, None
  | Ok (Log.Closed { turn; after; _ }) -> Closes, Some { after; opened = Some turn }
  | Ok (Log.Reset { after; _ }) -> Resets, Some { after; opened = None }
;;

(* What a scan has passed: every line up to byte [reached], and the unit at
   the line it was asked about once that is one of them. *)
type passed =
  { reached : int
  ; named : unit_line option
  }

let scan (reader : Store.reader) ~turn_log ~index_neighbours ~from ~line ~step =
  (* Turn admission does a single scan. Only repeated observations of a
     request build an index, on the caller, and publish it once immutable. *)
  let previous, next =
    if index_neighbours
    then Recent.find turn_log, Some (Hashtbl.create Store.scan_window_rows)
    else None, None
  in
  let decode ~at row =
    let past = at + String.length row + 1 in
    match next with
    | Some _ when at <> line ->
      let digest = Recent.Hash.digest_string row in
      (match Option.bind previous (fun index -> Hashtbl.find_opt index at) with
       | Some (entry : Recent.entry) when Recent.Hash.equal entry.digest digest ->
         { at; past; kind = entry.kind; ends = None; entry = Some entry }
       | None | Some _ ->
         let kind, _ = classify row in
         let entry =
           match kind with
           | Opens | Closes -> Some { Recent.digest; kind }
           | Resets | Broken -> None
         in
         { at; past; kind; ends = None; entry })
    | None | Some _ ->
      let kind, ends = classify row in
      { at; past; kind; ends; entry = None }
  in
  let result =
    Scan.fold_from_decoded reader.path ~prefix:reader.prefix ~require_row:true ~from
      ~rows_per_read:Store.scan_window_rows ~decode ~init:{ reached = from; named = None }
      ~f:(fun passed row ->
        (match next, row.entry with
         | Some index, Some entry when Hashtbl.length index < Recent.max_entries ->
           Hashtbl.add index row.at entry
         | _ -> ());
        step passed row)
  in
  (match result, next with
   | Ok (Scan.Reached_end _), Some index -> Recent.publish turn_log index
   | Ok (Scan.Reached_end _), None | Ok (Scan.Stopped _), _ | Error _, _ -> ());
  result
;;

(* The number of the turn whose [Opened] line starts at byte [at]. That line
   lies before the scan, which only learns of it from the turn's [Closed]. *)
let turn_opened_at (reader : Store.reader) at =
  match
    Scan.fold_from_decoded reader.path ~prefix:reader.prefix ~require_row:true ~from:at
      ~rows_per_read:1
      ~decode:(fun ~at:(_ : int) row -> Keeper_turn_log_decode.row row)
      ~init:()
      ~f:(fun () line -> Scan.Stop line)
  with
  | Ok (Scan.Stopped (Ok (Log.Opened { turn_ref; _ }))) ->
    Some (Ids.Turn_ref.absolute_turn turn_ref)
  | Ok (Scan.Stopped (Ok (Log.Log_started _ | Log.Closed _ | Log.Reset _) | Error _))
  | Ok (Scan.Reached_end ())
  | Error (Scan.Not_a_row_start _ | Scan.Scan_failed _) -> None
;;

let read_unread_lines_with_check ~check ~turns_path ~turn_log ~offset ~covered ~request ~line
    ~(within : Librarian_log.within) =
  let not_scanned fmt = Printf.ksprintf (fun detail -> Not_scanned { detail }) fmt in
  let partial =
    match within with Whole -> false | Item _ | Bound_item _ -> true
  in
  let step reader passed scanned =
    check ();
    match Front.inspect line partial request scanned.at scanned.past scanned.kind with
    | Pass when scanned.at = line ->
      (match scanned.ends with
       | Some { after; opened = (_ : int option) } ->
         let intact =
           partial &&
           Librarian_unread.can_resume_with_check ~check reader
             (Librarian_cursor.of_position ~file:turn_log ~offset ~covered (Through { line; within }))
         in
         if Front.joins ( = ) line scanned.past offset covered after partial intact
         then Scan.Continue { reached = scanned.past; named = scanned.ends }
         else Scan.Stop (not_scanned "the unit at byte %d no longer matches the read end" line)
       | None ->
         Scan.Stop (not_scanned "byte %d ends no unit" line))
    | Pass -> Scan.Continue { passed with reached = scanned.past }
    | Reset -> Scan.Stop (Reset_at { offset = scanned.at })
    | Reject ->
      Scan.Stop (not_scanned "invalid turn log row or boundary at byte %d" scanned.at)
  in
  let read_through reader named =
    let open Option.Syntax in
    let* { opened; after = (_ : Log.mark) } = named in
    let* at = opened in
    let+ turn = turn_opened_at reader at in
    if partial then turn - 1 else turn
  in
  check ();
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
        check ();
        (* Avoid an empty index when only the named unit is expected.
           This hint never shortens the scan, even if an append races it. *)
        let index_neighbours =
          Option.is_some request && (from <> line || reader.length > offset)
        in
        match scan reader ~turn_log ~index_neighbours ~from ~line ~step:(step reader) with
        | Ok (Scan.Stopped found) -> found
        | Ok (Scan.Reached_end { reached; named }) ->
          let clean = Front.reached line request reached in
          (match Front.resolve Log.Log_id.equal (At (turn_log, line, partial)) observed clean with
           | Carry -> No_reset { read_through = read_through reader named }
           | Continue ->
             not_scanned "the turn log ended at %d before the named positions" reached)
        | Error (Scan.Not_a_row_start { from; length }) ->
          not_scanned "byte %d starts no line of the turn log, which is %d bytes long" from length
        | Error (Scan.Scan_failed error) -> Not_scanned { detail = Scan.error_to_string error })
;;

let read_unread_lines = read_unread_lines_with_check ~check:Fun.id

(* The same reading as the turn boundary's ([Keeper_turn_driver_try_provider.
   turn_starts]): a count of closed messages becomes the atom that opens at or
   after it, once the list in hand is known to reach that count on the same
   trace. How far into its last unit the writer read ([Through.within]) is
   already in [covered], which is where the stores ended at that position.
   The rows of official-client turns come after the count. The turn log is
   scanned last, and only for a view the two cheap checks pass. *)
let place_of ~trace_id ~openings ~unread_lines ~covers_through ~(covered : Log.mark) =
  match (covers_through : Librarian_log.position) with
  | Librarian_log.Before_first -> Nothing_read
  | Librarian_log.Through { line; within } ->
    if not (String.equal covered.trace trace_id)
    then Front_unresolved (Other_trace { covered = covered.trace })
    else (
      match Window.atom_at_or_after openings ~message:covered.closed_messages with
      | Window.Past_list ->
        Front_unresolved
          (History_shorter
             { closed_messages = covered.closed_messages
             ; in_hand = Window.openings_message_end openings
             })
      | Window.Before_list ->
        Front_unresolved
          (History_starts_after
             { closed_messages = covered.closed_messages
             ; first_message = Window.openings_first_message openings
             })
      | Window.Position end_atom ->
        (match (unread_lines ~line ~within : unread_lines) with
         | Reset_at { offset } -> Front_unresolved (Reset_unread { offset })
         | Not_scanned { detail } -> Front_unresolved (Turn_log_unread { detail })
         | No_reset { read_through = None } -> Covered { end_atom }
         | No_reset { read_through = Some read_through } ->
           Covered
             { end_atom = Keeper_turn_rows.first_unread openings ~read_through ~from:end_atom }))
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
