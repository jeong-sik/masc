(* Turns carried across a runtime switch. See [keeper_turn_bridge.mli] for
   the contract. *)

open Result.Syntax

let bridged_turn_ref_metadata_key = Keeper_turn_ref_metadata.bridged_key
let client_turns_filename = "client-turns.jsonl"

type session_key =
  { client_kind : Keeper_semantic_execution.official_client_kind
  ; runtime_id : string
  ; session_id : string
  }

type client_turn =
  { turn_ref : Ids.Turn_ref.t
  ; session : session_key option
  }

type turn_log_refusal =
  | Log_unread of Private_jsonl_scan.error
  | Line_undecodable of
      { offset : int
      ; reason : Keeper_turn_log_store.undecodable
      }
  | Line_out_of_order of
      { offset : int
      ; error : Keeper_turn_log.order_error
      }

type bridge_load_error =
  | Turn_log_refused of turn_log_refusal
  | Ledger_unreadable of string
  | Ledger_line_unreadable of
      { line : int
      ; detail : string
      }
  | Cursor_turn_not_in_log of Ids.Turn_ref.t
  | Fragment_store_unreadable of
      { trace_id : string
      ; file : Keeper_turn_fragments.file
      ; detail : string
      }
  | Fragment_line_unreadable of
      { trace_id : string
      ; file : Keeper_turn_fragments.file
      ; offset : int
      ; error : Keeper_turn_fragments.read_error
      }

let fragment_file_label = function
  | Keeper_turn_fragments.Main -> "history.jsonl"
  | Keeper_turn_fragments.Internal -> "history.internal.jsonl"
;;

let turn_log_refusal_to_string = function
  | Log_unread error -> "turn log unread: " ^ Private_jsonl_scan.error_to_string error
  | Line_undecodable { offset; reason = Not_json } ->
    Printf.sprintf "turn log line at %d is not JSON" offset
  | Line_undecodable { offset; reason = Malformed error } ->
    Printf.sprintf
      "turn log line at %d does not decode: %s"
      offset
      (Keeper_memory_os_types.wire_error_to_string error)
  | Line_out_of_order { offset; error } ->
    Printf.sprintf
      "turn log line at %d is out of order: %s"
      offset
      (Keeper_turn_log.order_error_to_string error)
;;

let bridge_load_error_to_string = function
  | Turn_log_refused refusal -> turn_log_refusal_to_string refusal
  | Ledger_unreadable detail -> "official-client turn ledger unreadable: " ^ detail
  | Ledger_line_unreadable { line; detail } ->
    Printf.sprintf "official-client turn ledger line %d unreadable: %s" line detail
  | Cursor_turn_not_in_log turn_ref ->
    Printf.sprintf
      "the turn log has no turn %s, the resumed session's last turn"
      (Ids.Turn_ref.to_string turn_ref)
  | Fragment_store_unreadable { trace_id; file; detail } ->
    Printf.sprintf
      "fragment store %s for trace %s unreadable: %s"
      (fragment_file_label file)
      trace_id
      detail
  | Fragment_line_unreadable { trace_id; file; offset; error } ->
    Printf.sprintf
      "fragment line at %d in %s for trace %s unreadable: %s"
      offset
      (fragment_file_label file)
      trace_id
      (Keeper_turn_fragments.read_error_to_string error)
;;

let bridged_turn_ref_of_message (msg : Agent_core.Types.message) =
  List.find_map
    (fun (key, value) ->
       if String.equal key bridged_turn_ref_metadata_key
       then
         match value with
         | `String raw -> Ids.Turn_ref.of_string raw
         | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ -> None
       else None)
    msg.Agent_core.Types.metadata
;;

let stamp_bridged_turn_ref turn_ref (msg : Agent_core.Types.message) =
  let cleaned =
    List.filter
      (fun (key, _) -> not (String.equal key bridged_turn_ref_metadata_key))
      msg.Agent_core.Types.metadata
  in
  { msg with
    metadata =
      (bridged_turn_ref_metadata_key, `String (Ids.Turn_ref.to_string turn_ref))
      :: cleaned
  }
;;

(* ---- The ledger of turns an official client answered ---- *)

let client_turns_path ~base_path ~keeper_name =
  Result.map
    (fun directory -> Filename.concat directory client_turns_filename)
    (Keeper_official_client_paths.state_dir ~base_path ~keeper_name)
;;

let session_key_equal (key : session_key) ~client_kind ~runtime_id ~session_id =
  key.client_kind = client_kind
  && String.equal key.runtime_id runtime_id
  && String.equal key.session_id session_id
;;

let validate_session = function
  | None -> Ok ()
  | Some { client_kind = (_ : Keeper_semantic_execution.official_client_kind); runtime_id; session_id }
    ->
    if String.equal (String.trim runtime_id) ""
    then Error "runtime_id must not be blank"
    else if String.equal (String.trim session_id) ""
    then Error "session_id must not be blank"
    else Ok ()
;;

let client_turn_to_json { turn_ref; session } =
  let session_json =
    match session with
    | None -> `Null
    | Some { client_kind; runtime_id; session_id } ->
      `Assoc
        [ ( "client_kind"
          , `String (Keeper_semantic_execution.official_client_kind_to_string client_kind) )
        ; "runtime_id", `String runtime_id
        ; "session_id", `String session_id
        ]
  in
  `Assoc [ "session", session_json; "turn_ref", `String (Ids.Turn_ref.to_string turn_ref) ]
;;

let sorted_fields fields =
  List.sort (fun (left, _) (right, _) -> String.compare left right) fields
;;

let session_of_json : Yojson.Safe.t -> (session_key option, string) result = function
  | `Null -> Ok None
  | `Assoc fields ->
    (match sorted_fields fields with
     | [ "client_kind", `String kind_raw
       ; "runtime_id", `String runtime_id
       ; "session_id", `String session_id
       ] ->
       (match Keeper_semantic_execution.official_client_kind_of_string kind_raw with
        | None -> Error ("unknown client_kind: " ^ kind_raw)
        | Some client_kind ->
          let session = Some { client_kind; runtime_id; session_id } in
          let* () = validate_session session in
          Ok session)
     | _ -> Error "session fields are not exact")
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "session is neither an object nor null"
;;

let client_turn_of_row row =
  match Yojson.Safe.from_string row with
  | exception Yojson.Json_error message -> Error ("not JSON: " ^ message)
  | `Assoc fields ->
    (match sorted_fields fields with
     | [ "session", session_json; "turn_ref", `String turn_ref_raw ] ->
       let* session = session_of_json session_json in
       (match Ids.Turn_ref.of_string turn_ref_raw with
        | Some turn_ref -> Ok { turn_ref; session }
        | None -> Error ("invalid turn_ref: " ^ turn_ref_raw))
     | _ -> Error "fields are not exact")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "not a JSON object"
;;

module Turn_ref_set = Set.Make (String)

(* The ledger as its readers ask it: which turns it names, and its lines in
   order, whose last one for a session is that session's cursor. *)
type client_turns =
  { answered : Turn_ref_set.t
  ; in_order : client_turn list
  }

(* [rows] ends with the line break of its last row: what follows that break
   is no row. A torn tail after it is not handed over by the read, and the
   next append cuts it. *)
let client_turns_of_rows rows =
  let complete =
    match List.rev (String.split_on_char '\n' rows) with
    | [] -> []
    | (_ : string) :: reversed -> List.rev reversed
  in
  let rec decode answered entries_rev line = function
    | [] -> Ok { answered; in_order = List.rev entries_rev }
    | row :: rest ->
      (match client_turn_of_row row with
       | Ok entry ->
         let answered = Turn_ref_set.add (Ids.Turn_ref.to_string entry.turn_ref) answered in
         decode answered (entry :: entries_rev) (line + 1) rest
       | Error detail -> Error (Ledger_line_unreadable { line; detail }))
  in
  decode Turn_ref_set.empty [] 1 complete
;;

let read_client_turns ~base_path ~keeper_name =
  let* path =
    client_turns_path ~base_path ~keeper_name
    |> Result.map_error (fun detail -> Ledger_unreadable detail)
  in
  let of_rows = function
    | Fs_compat.Private_jsonl_rows.Rows_missing ->
      Ok { answered = Turn_ref_set.empty; in_order = [] }
    | Fs_compat.Private_jsonl_rows.Rows_present
        { rows; rows_end = (_ : int); end_offset = (_ : int) } ->
      client_turns_of_rows rows
  in
  let settled cleanup_failure =
    Log.Keeper.warn
      ~keeper_name
      "official-client turn ledger read; descriptor settlement failed path=%s: %s"
      path
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
  in
  let unreadable error =
    Error (Ledger_unreadable (Fs_compat.Private_jsonl_rows.error_to_string error))
  in
  match Fs_compat.read_private_jsonl_rows_locked_result path with
  | Fs_compat.Private_file_succeeded rows -> of_rows rows
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
    settled cleanup_failure;
    of_rows value
  | Fs_compat.Private_file_failed error -> unreadable error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    settled cleanup_failure;
    unreadable error
;;

let record_client_turn ~base_path ~keeper_name client_turn =
  let* () = validate_session client_turn.session in
  let* path = client_turns_path ~base_path ~keeper_name in
  let* () =
    try
      let (_ : string) = Keeper_fs.ensure_dir (Filename.dirname path) in
      Ok ()
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn -> Error (Printexc.to_string exn)
  in
  let line = Yojson.Safe.to_string (client_turn_to_json client_turn) ^ "\n" in
  let failed message =
    Error (Printf.sprintf "official-client turn ledger append failed path=%s: %s" path message)
  in
  match Fs_compat.append_private_jsonl_durable_locked_result path line with
  | Fs_compat.Private_file_succeeded () -> Ok ()
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = (); cleanup_failure } ->
    Log.Keeper.warn
      ~keeper_name
      "official-client turn ledger append committed; descriptor settlement failed path=%s: %s"
      path
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
    Ok ()
  | Fs_compat.Private_file_failed error ->
    failed (Fs_compat.private_jsonl_append_error_to_string error)
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    failed
      (Printf.sprintf
         "%s; descriptor settlement also failed: %s"
         (Fs_compat.private_jsonl_append_error_to_string error)
         (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure))
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception Sys_error message -> failed message
  | exception Unix.Unix_error (code, fn, arg) ->
    failed (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
;;

let client_answered answered turn_ref =
  Turn_ref_set.mem (Ids.Turn_ref.to_string turn_ref) answered
;;

let last_settled_turn ~client_kind ~runtime_id ~session_id entries =
  List.fold_left
    (fun last { turn_ref; session } ->
       match session with
       | Some key when session_key_equal key ~client_kind ~runtime_id ~session_id ->
         Some turn_ref
       | Some (_ : session_key) | None -> last)
    None
    entries
;;

(* ---- The turn log, read as the turns of one trace ---- *)

(* A turn the log closed. Every history line it still has lies after
   [opened_at]. That is the mark its [Opened] line took, before the turn
   dispatched, unless its session was deleted while it was open. *)
type closed_turn =
  { turn_ref : Ids.Turn_ref.t
  ; opened_at : Keeper_turn_log.mark
  ; outcome : Keeper_turn_log.outcome
  ; owns_messages : bool
  }

type turn_event =
  | Turn_opened of Ids.Turn_ref.t
  | Turn_closed of
      { turn : closed_turn
      ; after : Keeper_turn_log.mark
      }
  | History_reset of { trace_id : string }
  | History_recovered of { trace_id : string }

type turn_scan =
  { position : Keeper_turn_log.position
  ; open_turn : (Ids.Turn_ref.t * Keeper_turn_log.mark) option
  ; events_rev : turn_event list
  ; point : Keeper_turn_log.mark option
  (** Where the next unit starts: the mark of the last line that ends a
      unit, as the writer reads it. *)
  }

let turn_scan_start position = { position; open_turn = None; events_rev = []; point = None }

let scan_point scan (line : Keeper_turn_log.line) =
  match Keeper_turn_log.boundary line with
  | Starts_at mark | Ends_unit { next = mark; through = (_ : Keeper_turn_log.mark) } -> Some mark
  | Moves_nothing -> scan.point
;;

(* A deleted session starts its files again. What a turn that is open writes
   afterwards lies before the bytes it opened at. *)
let lines_lie_after ~(opened_at : Keeper_turn_log.mark) (reset_to : Keeper_turn_log.mark) =
  if String.equal opened_at.session reset_to.session
  then
    { opened_at with
      history_bytes = Int.min opened_at.history_bytes reset_to.history_bytes
    ; internal_bytes = Int.min opened_at.internal_bytes reset_to.internal_bytes
    }
  else opened_at
;;

(* A [Closed] closes the turn [open_turn] names: {!Keeper_turn_log.step}
   accepts no other. *)
let turn_scan_step scan (line : Keeper_turn_log.line) =
  let scan = { scan with point = scan_point scan line } in
  match line with
  | Log_started _ -> scan
  | Opened { turn_ref; baseline; _ } ->
    { scan with
      open_turn = Some (turn_ref, baseline)
    ; events_rev = Turn_opened turn_ref :: scan.events_rev
    }
  | Closed { outcome; own; after; _ } ->
    let owns_messages =
      match own with
      | [] -> false
      | (_ : Keeper_turn_log.slice) :: _ -> true
    in
    (match scan.open_turn with
     | None -> scan
     | Some (turn_ref, opened_at) ->
       let turn = { turn_ref; opened_at; outcome; owns_messages } in
       { scan with
         open_turn = None
       ; events_rev = Turn_closed { turn; after } :: scan.events_rev
       })
  | Reset { cause; after; _ } ->
    let reset =
      if Keeper_turn_log.counts_as_restart cause
      then History_reset { trace_id = after.trace }
      else History_recovered { trace_id = after.trace }
    in
    { scan with
      open_turn =
        Option.map
          (fun (turn_ref, opened_at) -> turn_ref, lines_lie_after ~opened_at after)
          scan.open_turn
    ; events_rev = reset :: scan.events_rev
    }
;;

(* What the turn that opens at the first of [lines] did: its events and those
   that follow it, up to the next [Opened] line. *)
let events_of_first_turn = function
  | (_, (Keeper_turn_log.Opened _ as opened)) :: later ->
    let rec through scan = function
      | [] | (_, Keeper_turn_log.Opened _) :: _ -> scan.events_rev
      | (_, ((Keeper_turn_log.Log_started _ | Closed _ | Reset _) as line)) :: later ->
        through (turn_scan_step scan line) later
    in
    through (turn_scan_step (turn_scan_start Between_turns) opened) later
  | (_, (Keeper_turn_log.Log_started _ | Closed _ | Reset _)) :: _ | [] -> []
;;

let refused refusal = Error (Turn_log_refused refusal)

let turn_log_path ~base_path ~keeper_name =
  Keeper_turn_log_store.path_for_keepers_dir
    ~keepers_dir:(Common.keepers_runtime_dir_of_base ~base_path)
    ~keeper_id:keeper_name
;;

(* The turn log and where it ends now. *)
let open_turn_log ~base_path ~keeper_name =
  match Keeper_turn_log_store.read_for_scan (turn_log_path ~base_path ~keeper_name) with
  | Ok log -> Ok log
  | Error (Read_failed { path; detail }) ->
    refused (Log_unread (Private_jsonl_scan.Read_failed { path; detail }))
  | Error Moved_while_reading -> refused (Log_unread Private_jsonl_scan.Moved)
  | Error (Row_undecodable { offset; reason }) -> refused (Line_undecodable { offset; reason })
  | Error Log_start_missing -> refused (Line_out_of_order { offset = 0; error = Not_started })
;;

(* The lines of [log] from the last turn with an event [settles] takes to the
   end, or every line when no turn has one. [settles] takes an event when
   nothing before its turn opened changes what the caller makes of the
   events, so the lines before are not read. *)
let lines_since log ~settles =
  match
    Keeper_turn_log_store.scan_back log ~init:[]
      ~f:(fun later (scanned : Keeper_turn_log_store.scanned) ->
        match scanned.line with
        | Error reason ->
          Private_jsonl_scan.Stop (refused (Line_undecodable { offset = scanned.at; reason }))
        | Ok line ->
          let lines = (scanned.at, line) :: later in
          if List.exists settles (events_of_first_turn lines)
          then Private_jsonl_scan.Stop (Ok lines)
          else Private_jsonl_scan.Continue lines)
  with
  | Ok (Private_jsonl_scan.Reached_end lines) -> Ok lines
  | Ok (Private_jsonl_scan.Stopped stopped) -> stopped
  | Error error -> refused (Log_unread error)
;;

(* A line that is read and does not decode or breaks the order refuses the
   read. *)
let read_turn_scan log ~settles =
  match log with
  | None -> Ok (turn_scan_start Nothing_written)
  | Some log ->
    let* lines = lines_since log ~settles in
    let rec through scan = function
      | [] -> Ok scan
      | (offset, line) :: later ->
        (match Keeper_turn_log.step scan.position ~offset line with
         | Error error -> refused (Line_out_of_order { offset; error })
         | Ok position -> through (turn_scan_step { scan with position } line) later)
    in
    let before : Keeper_turn_log.position =
      match lines with
      | [] | (0, (_ : Keeper_turn_log.line)) :: _ -> Nothing_written
      | (_ : int * Keeper_turn_log.line) :: _ -> Between_turns
    in
    through (turn_scan_start before) lines
;;

let of_trace ~trace_id turn_ref = String.equal (Ids.Turn_ref.trace_id turn_ref) trace_id

(* An Agent Core turn whose save wrote the head: it completed, which an Agent
   Core turn does only after its closing save was [Saved], it rolled over,
   whose closing save wrote the head up to its last round, or its [own] names
   messages that save closed. *)
let saved_the_head (turn : closed_turn) =
  turn.owns_messages
  ||
  match turn.outcome with
  | Completed | Rolled_over -> true
  | Errored | Cancelled | Save_failed | Stale_save | Close_missing | Process_exited -> false
;;

(* Where a pending turn's lines can be in the history: from the closed
   messages its [Closed] line marked on. A recovering purge of the trace cuts
   the history from a structural break without counting as a reset, so the
   head can fall below that mark while the turn stays pending, and a later
   turn bridges it again below the mark. *)
type close_bound =
  | Closed_with of Keeper_turn_log.mark
  | Recovered_since

(* Whether no turn that closed before [event] is pending on [trace_id] after
   it: a save of the head holds them, and a counted reset drops them. *)
let ends_pending ~trace_id ~answered = function
  | History_reset { trace_id = restarted } -> String.equal restarted trace_id
  | Turn_closed { turn; after = (_ : Keeper_turn_log.mark) } ->
    of_trace ~trace_id turn.turn_ref
    && (not (client_answered answered turn.turn_ref))
    && saved_the_head turn
  | Turn_opened (_ : Ids.Turn_ref.t) | History_recovered { trace_id = (_ : string) } -> false
;;

(* The turns of [trace_id] an official client answered since the last event
   that ends the pending ones, in the order they closed, each with its
   [close_bound]. *)
let pending_client_turns ~trace_id ~answered events =
  List.fold_left
    (fun pending_rev event ->
       if ends_pending ~trace_id ~answered event
       then []
       else (
         match event with
         | Turn_closed { turn; after }
           when of_trace ~trace_id turn.turn_ref && client_answered answered turn.turn_ref ->
           (turn, Closed_with after) :: pending_rev
         | History_recovered { trace_id = recovered } when String.equal recovered trace_id ->
           List.map (fun (turn, (_ : close_bound)) -> turn, Recovered_since) pending_rev
         | Turn_closed _ | History_recovered _ | History_reset _ | Turn_opened _ -> pending_rev))
    []
    events
  |> List.rev
;;

(* A turn a resumed session is told about. An Agent Core turn that ended
   before its closing save left at most its input, which the next turn
   repeats. *)
let carried_to_a_resume (turn : closed_turn) =
  turn.owns_messages
  ||
  match turn.outcome with
  | Completed | Stale_save | Rolled_over -> true
  | Errored | Cancelled | Save_failed | Close_missing | Process_exited -> false
;;

let opens cursor = function
  | Turn_opened turn_ref -> Ids.Turn_ref.equal turn_ref cursor
  | Turn_closed _ | History_reset _ | History_recovered _ -> false
;;

(* The turns of [trace_id] closed after the last [Opened] of [cursor]. *)
let turns_after_cursor ~trace_id ~answered ~cursor events =
  let found, carried_rev =
    List.fold_left
      (fun (found, carried_rev) event ->
         if opens cursor event
         then true, []
         else (
           match event with
           | History_reset { trace_id = restarted } when String.equal restarted trace_id -> found, []
           | Turn_closed { turn; after = (_ : Keeper_turn_log.mark) }
             when found
                  && of_trace ~trace_id turn.turn_ref
                  && (not (Ids.Turn_ref.equal turn.turn_ref cursor))
                  && (client_answered answered turn.turn_ref || carried_to_a_resume turn) ->
             found, turn :: carried_rev
           | Turn_opened _ | Turn_closed _ | History_reset _ | History_recovered _ ->
             found, carried_rev))
      (false, [])
      events
  in
  if found then Ok (List.rev carried_rev) else Error (Cursor_turn_not_in_log cursor)
;;

(* The fragments of [turns], which are of [trace_id] and in the order they
   closed. One turn is open at a time, so the lines of all of them lie after
   the mark the first one opened at. *)
let read_fragments ~trace_id ~session_dir turns =
  let read_file file ~bytes =
    let from =
      match turns with
      | { opened_at; _ } :: _ when String.equal opened_at.session trace_id -> bytes opened_at
      (* The mark counts another session's files. *)
      | (_ : closed_turn) :: _ | [] -> 0
    in
    let* lines =
      Keeper_turn_fragments.read ~session_dir ~from file
      |> Result.map_error (fun detail ->
        Fragment_store_unreadable { trace_id; file; detail })
    in
    match Keeper_turn_fragments.first_refused lines with
    | Some (offset, error) ->
      Error (Fragment_line_unreadable { trace_id; file; offset; error })
    | None -> Ok lines
  in
  let* main =
    read_file Keeper_turn_fragments.Main ~bytes:(fun (mark : Keeper_turn_log.mark) ->
      mark.history_bytes)
  in
  let* internal =
    read_file Keeper_turn_fragments.Internal ~bytes:(fun (mark : Keeper_turn_log.mark) ->
      mark.internal_bytes)
  in
  Ok (Keeper_turn_fragments.group_by_turn (main @ internal))
;;

let outcome_label = function
  | Keeper_librarian.Succeeded -> "ok"
  | Keeper_librarian.Failed -> "failed"
  | Keeper_librarian.Unknown -> "unknown"
;;

let format_tool_observations observations =
  observations
  |> List.map (fun (obs : Keeper_librarian.tool_observation) ->
    let call = outcome_label obs.outcome in
    match obs.command_result with
    | None -> Printf.sprintf "%s (%s)" obs.tool_name call
    | Some result ->
      let facts = [ "call_outcome", `String call; Keeper_command_result.evidence_field result ] in
      Printf.sprintf "%s %s" obs.tool_name (Yojson.Safe.to_string (`Assoc facts)))
  |> String.concat ", "
;;

(* [messages], in the order the turn said them, with [note] under the text of
   the last reply. [None] when no reply is among them. *)
let note_under_last_reply ~note messages =
  let rec back ~after = function
    | [] -> None
    | (message : Agent_core.Types.message) :: before ->
      (match message.role with
       | Agent_core.Types.Assistant ->
         let content = message.content @ [ Agent_core.Types.Text ("\n\n" ^ note) ] in
         Some (List.rev_append before ({ message with content } :: after))
       | Agent_core.Types.System | Agent_core.Types.User | Agent_core.Types.Tool ->
         back ~after:(message :: after) before)
  in
  back ~after:[] (List.rev messages)
;;

(* What a turn said, in the order it said it, and the tools it used as a note
   under its last reply. The tools of a turn that never replied are a reply of
   their own, so what was asked is not read as still open. *)
let messages_for_turn turn_ref fragments =
  let messages, observations =
    List.partition_map
      (function
        | Keeper_turn_fragments.Message observed ->
          Either.Left (stamp_bridged_turn_ref turn_ref observed.message)
        | Keeper_turn_fragments.Tool_observation { observation; _ } -> Either.Right observation)
      fragments
  in
  match observations with
  | [] -> messages
  | _ :: _ ->
    let note =
      Printf.sprintf
        "[Official-client turn %s tool observations: %s]"
        (Ids.Turn_ref.to_string turn_ref)
        (format_tool_observations observations)
    in
    (match note_under_last_reply ~note messages with
     | Some noted -> noted
     | None ->
       let said role text =
         stamp_bridged_turn_ref
           turn_ref
           (Agent_core.Types.make_message
              ~role
              ~origin:Agent_core.Types.Conversation
              [ Agent_core.Types.Text text ])
       in
       let asked =
         match messages with
         | [] -> [ said Agent_core.Types.User "[Official-client turn]" ]
         | _ :: _ -> messages
       in
       asked @ [ said Agent_core.Types.Assistant note ])
;;

(* The pending turns not stamped on [existing_messages], once each, in the
   order they first closed, with the bound of that close, and where the next
   unit of the turn log starts. *)
let unbridged_turns ~base_path ~keeper_name ~trace_id ~existing_messages =
  (* A turn writes its ledger line before its [Closed] line. Read after the
     log's end is taken, the ledger names every turn closed before that end
     that an official client answered. *)
  let* log = open_turn_log ~base_path ~keeper_name in
  let* { answered; in_order = (_ : client_turn list) } = read_client_turns ~base_path ~keeper_name in
  let* scan = read_turn_scan log ~settles:(ends_pending ~trace_id ~answered) in
  match pending_client_turns ~trace_id ~answered (List.rev scan.events_rev) with
  | [] -> Ok ([], scan.point)
  | (_ : closed_turn * close_bound) :: _ as pending ->
    let already_bridged =
      List.filter_map bridged_turn_ref_of_message existing_messages
      |> List.map Ids.Turn_ref.to_string
      |> Turn_ref_set.of_list
    in
    let _, remaining =
      List.fold_left
        (fun (seen, acc) (((turn : closed_turn), (_ : close_bound)) as pending_turn) ->
           let key = Ids.Turn_ref.to_string turn.turn_ref in
           if Turn_ref_set.mem key seen
           then seen, acc
           else Turn_ref_set.add key seen, pending_turn :: acc)
        (already_bridged, [])
        pending
    in
    Ok (List.rev remaining, scan.point)
;;

let bridge_turns ~trace_id ~session_dir = function
  | [] -> Ok []
  | (_ : closed_turn) :: _ as turns ->
    let* fragments = read_fragments ~trace_id ~session_dir turns in
    Ok
      (List.concat_map
         (fun { turn_ref; _ } ->
            messages_for_turn turn_ref (Keeper_turn_fragments.fragments_of_turn fragments turn_ref))
         turns)
;;

(* Each question a turn's start asks here is one pool job. The ledger has a line
   for every turn an official client ever answered, and the turn log and the
   history are read back over every pending turn. Sending only the decoding away
   left the caller's domain to split, join and group those rows, and to hand
   over and wait once for each chunk of them. *)
let uncheckpointed_official_turns
      ~base_path
      ~keeper_name
      ~trace_id
      ~session_dir
      ~existing_messages
  =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__
  @@ fun () ->
  let* remaining, (_ : Keeper_turn_log.mark option) =
    unbridged_turns ~base_path ~keeper_name ~trace_id ~existing_messages
  in
  bridge_turns ~trace_id ~session_dir (List.map fst remaining)
;;

type whole_history_required =
  | Closed_before_base of
      { turn_ref : Ids.Turn_ref.t
      ; closed_messages : int
      }
  | Closed_on_another_trace of
      { turn_ref : Ids.Turn_ref.t
      ; trace : string
      }
  | Recovered_since_close of { turn_ref : Ids.Turn_ref.t }
  | Head_replaced_since_last_line of { last_mark : Keeper_turn_log.mark }

let whole_history_required_to_string = function
  | Closed_before_base { turn_ref; closed_messages } ->
    Printf.sprintf "turn %s closed with %d closed messages, before the tail"
      (Ids.Turn_ref.to_string turn_ref) closed_messages
  | Closed_on_another_trace { turn_ref; trace } ->
    Printf.sprintf "turn %s closed while the history was on trace %s"
      (Ids.Turn_ref.to_string turn_ref) trace
  | Recovered_since_close { turn_ref } ->
    Printf.sprintf "a recovering purge cut the history after turn %s closed"
      (Ids.Turn_ref.to_string turn_ref)
  | Head_replaced_since_last_line { last_mark } ->
    Printf.sprintf
      "the head was replaced since the turn log's last line, at %d closed messages of trace %s"
      last_mark.closed_messages last_mark.trace
;;

type tail_bridge =
  | Bridged of Agent_core.Types.message list
  | Whole_history_required of whole_history_required

(* A turn's lines are bridged after the whole history a later turn loads,
   which holds at least the closed messages the turn's [Closed] line marked:
   a head below the last mark is a counted reset when the next line is
   written, and a counted reset ends the pending turns. So the stamps of a
   turn that marked [first_message] or more closed messages of [trace_id],
   with no recovering purge of [trace_id] since, are in the tail if
   anywhere. The writer puts a reset in front of a line whose mark moves to
   another trace, and a reset to [trace_id] ends the pending turns, so a
   pending turn closed on another trace is read only from a log the writer
   did not write. *)
let before_base ~trace_id ~first_message ({ turn_ref; _ }, bound) =
  match bound with
  | Recovered_since -> Some (Recovered_since_close { turn_ref })
  | Closed_with (after : Keeper_turn_log.mark) ->
    if not (String.equal after.trace trace_id)
    then Some (Closed_on_another_trace { turn_ref; trace = after.trace })
    else if after.closed_messages < first_message
    then Some (Closed_before_base { turn_ref; closed_messages = after.closed_messages })
    else None
;;

(* A head replaced since the last line is a reset the log has not written
   yet: the marks before it do not bound where the head's stamps are. *)
let replaced_since_last_line ~trace_id ~head_closed_messages = function
  | None -> None
  | Some (last_mark : Keeper_turn_log.mark) ->
    if
      Keeper_turn_log_writer.head_was_replaced
        ~point:last_mark
        ~trace:trace_id
        ~closed_messages:head_closed_messages
    then Some (Head_replaced_since_last_line { last_mark })
    else None
;;

let uncheckpointed_official_turns_after
      ~base_path
      ~keeper_name
      ~trace_id
      ~session_dir
      ~first_message
      ~head_closed_messages
      ~tail_messages
  =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__
  @@ fun () ->
  let* remaining, last_mark =
    unbridged_turns ~base_path ~keeper_name ~trace_id ~existing_messages:tail_messages
  in
  let whole_required =
    match first_message, remaining with
    | 0, _ | _, [] -> None
    | _, (_ : closed_turn * close_bound) :: _ ->
      (match replaced_since_last_line ~trace_id ~head_closed_messages last_mark with
       | Some reason -> Some reason
       | None -> List.find_map (before_base ~trace_id ~first_message) remaining)
  in
  match whole_required with
  | Some reason -> Ok (Whole_history_required reason)
  | None ->
    let* bridged = bridge_turns ~trace_id ~session_dir (List.map fst remaining) in
    Ok (Bridged bridged)
;;

let render_turn_block turn_ref fragments =
  let message_lines, obs_rev =
    List.fold_left
      (fun (lines, obs) fragment ->
         match fragment with
         | Keeper_turn_fragments.Message observed ->
           let text =
             String.trim
               (Agent_core.Types.visible_text_of_content observed.message.content)
           in
           if String.equal text ""
           then lines, obs
           else
             let role_label =
               match observed.message.role with
               | Agent_core.Types.User -> "User"
               | Agent_core.Types.Assistant -> "Assistant"
               | Agent_core.Types.System -> "System"
               | Agent_core.Types.Tool -> "Tool"
             in
             (Printf.sprintf "%s: %s" role_label text :: lines), obs
         | Keeper_turn_fragments.Tool_observation { observation; _ } ->
           lines, observation :: obs)
      ([], [])
      fragments
  in
  let msg_lines = List.rev message_lines in
  let obs = List.rev obs_rev in
  let tool_lines =
    match obs with
    | [] -> []
    | _ :: _ -> [ "Tools: " ^ format_tool_observations obs ]
  in
  let body = msg_lines @ tool_lines in
  match body with
  | [] -> None
  | _ :: _ ->
    Some
      (Printf.sprintf
         "[Turn %s]\n%s"
         (Ids.Turn_ref.to_string turn_ref)
         (String.concat "\n" body))
;;

let intervening_context_for_official_resume
      ~base_path
      ~keeper_name
      ~trace_id
      ~client_kind
      ~runtime_id
      ~session_id
  =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__
  @@ fun () ->
  let* { answered; in_order } = read_client_turns ~base_path ~keeper_name in
  match last_settled_turn ~client_kind ~runtime_id ~session_id in_order with
  | None -> Ok None
  | Some cursor ->
    let* log = open_turn_log ~base_path ~keeper_name in
    let* scan = read_turn_scan log ~settles:(opens cursor) in
    let* intervening =
      turns_after_cursor ~trace_id ~answered ~cursor (List.rev scan.events_rev)
    in
    (match intervening with
     | [] -> Ok None
     | (_ : closed_turn) :: _ ->
       let session_dir =
         Filename.concat (Keeper_fs.session_store_path_for_base_path base_path) trace_id
       in
       let* fragments = read_fragments ~trace_id ~session_dir intervening in
       let blocks =
         List.filter_map
           (fun { turn_ref; _ } ->
              render_turn_block
                turn_ref
                (Keeper_turn_fragments.fragments_of_turn fragments turn_ref))
           intervening
       in
       (match blocks with
        | [] -> Ok None
        | _ :: _ ->
          Ok
            (Some
               ("[Cross-runtime handoff: turns executed after this session's previous turn]\n\n"
                ^ String.concat "\n\n" blocks))))
;;

let prepend_resume_handoff
      ~input_source
      ~base_path
      ~keeper_name
      ~client_kind
      ~runtime_id
      ~session_id
      ~goal
  =
  match Keeper_request_source.trace_id input_source with
  | None -> goal
  | Some trace_id ->
    (match
       intervening_context_for_official_resume
         ~base_path
         ~keeper_name
         ~trace_id
         ~client_kind
         ~runtime_id
         ~session_id
     with
     | Ok None -> goal
     | Ok (Some handoff) -> handoff ^ "\n\n" ^ goal
     | Error err ->
       Log.Keeper.warn
         ~keeper_name
         "cross-runtime resume handoff skipped: %s"
         (bridge_load_error_to_string err);
       goal)
;;
