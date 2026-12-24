module Turn_log = Keeper_turn_log_store
module Window = Runtime_model_input_tail_window

type place =
  | Last_turn_end
  | Memory_read_end
  | Answered_front
  | Runtime_ledger

type unplaced =
  | No_turn_recorded
  | Turn_log_unread of Turn_log.read_error
  | Last_turn_on_another_trace of { trace : string }
  | Memory_log_unread of Librarian_log_store.read_error
  | Turn_records_unread of { detail : string }

type t =
  | Whole_history of unplaced
  | Back_to of
      { message : int
      ; place : place
      }

let last_turn_end ~config ~keeper_name ~trace_id =
  let path =
    Turn_log.path_for_keepers_dir
      ~keepers_dir:(Workspace.keepers_runtime_dir config)
      ~keeper_id:keeper_name
  in
  match Turn_log.read_tail path with
  | Error error -> Error (Turn_log_unread error)
  | Ok Turn_log.Nothing_written -> Error No_turn_recorded
  | Ok (Turn_log.Written { point; rows_end = _; open_turn = _; last = _ }) ->
    if String.equal point.trace trace_id
    then Ok point.closed_messages
    else Error (Last_turn_on_another_trace { trace = point.trace })
;;

let answered_front ~config ~keeper_name ~trace_id =
  Keeper_carried_front.recorded_front_message ~config ~keeper_name ~trace_id
  |> Result.map_error (fun detail -> Turn_records_unread { detail })
;;

(* How far Memory has read is on the last line of its commit log. An open
   writer holds that line. One that is still opening, or that nothing has
   asked yet, will open on the line on disk, and may be open by the time the
   turn's requests ask it. A stopped one gives them no read end. *)
let memory_line ~(config : Workspace.config) ~keeper_name =
  let binding = Keeper_memory_writers.binding ~base_path:config.base_path in
  match binding.table with
  | None -> Ok None
  | Some writers ->
    (match List.assoc_opt keeper_name (Librarian_writers.statuses writers) with
     | Some (Librarian_writer.Open line) -> Ok (Some line)
     | Some (Librarian_writer.Stopped _) -> Ok None
     | Some (Librarian_writer.Booting | Librarian_writer.Retired) | None ->
       let path =
         Librarian_log_store.path_for_keepers_dir ~keepers_dir:binding.keepers_dir
           ~keeper_id:keeper_name
       in
       (match Librarian_log_store.read_tail path with
        | Ok Librarian_log_store.Nothing_written -> Ok None
        | Ok (Librarian_log_store.Written { last; _ }) -> Ok (Some last)
        | Error error -> Error (Memory_log_unread error)))
;;

let memory_read_end ~config ~keeper_name ~trace_id =
  let read_end line =
    let view = Librarian_writer.view line in
    match view.covers_through with
    | Librarian_log.Through _ when String.equal view.covered.trace trace_id ->
      Some view.covered.closed_messages
    | Librarian_log.Through _ | Librarian_log.Before_first -> None
  in
  memory_line ~config ~keeper_name |> Result.map (fun line -> Option.bind line read_end)
;;

let earlier (message, place) (named, by) =
  match named with
  | Some named when named < message -> named, by
  | Some _ | None -> message, place
;;

let read ~config ~keeper_name ~trace_id =
  let on_disk =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let open Result.Syntax in
      let* turn_end = last_turn_end ~config ~keeper_name ~trace_id in
      let* memory = memory_read_end ~config ~keeper_name ~trace_id in
      let+ front = answered_front ~config ~keeper_name ~trace_id in
      turn_end, memory, front)
  in
  match on_disk with
  | Error unplaced -> Whole_history unplaced
  | Ok (turn_end, memory, front) ->
    let message, place =
      List.fold_left earlier
        (turn_end, Last_turn_end)
        [ memory, Memory_read_end
        ; front, Answered_front
        ; ( Keeper_model_input_ledger.Table.names_from ~keeper_name ~session_id:trace_id
          , Runtime_ledger )
        ]
    in
    Back_to { message; place }
;;

(* The grids a lane may count its capacity cut on. Every runtime of the
   catalog may serve the turn, and one may set a grid of its own. *)
let grid_quanta () =
  Window.messages_per_window
  :: List.filter_map
       (fun (runtime : Runtime_instance.t) -> runtime.model.tail_window_messages)
       (Runtime.get_runtimes ())
;;

let from = function
  | Whole_history _ -> 0
  | Back_to { message; place = _ } -> Tail_window_laws.reach_back (grid_quanta ()) message
;;

(* A place counts messages, and a request starts at the atom that holds the
   place's message. At the end of the history that is the newest atom: the
   next message may answer its tool call and join it. *)
let further_back t ~first_message messages =
  match t with
  | Whole_history _ -> None
  | Back_to { message; place = _ } ->
    let openings = Window.openings_from ~first_message messages in
    (match Window.atom_at_or_after openings ~message with
     | Window.Before_list | Window.Past_list -> None
     | Window.Position atom ->
       let first_atom = Int.min atom (Window.openings_atom_count openings - 1) in
       let opened = Window.sends_from openings ~first_atom in
       let from = Tail_window_laws.reach_back (grid_quanta ()) opened in
       if from < first_message then Some from else None)
;;

let place_to_string = function
  | Last_turn_end -> "last_turn_end"
  | Memory_read_end -> "memory_read_end"
  | Answered_front -> "answered_front"
  | Runtime_ledger -> "runtime_ledger"
;;

let memory_log_error_to_string : Librarian_log_store.read_error -> string = function
  | Read_failed { path = (_ : string); detail } -> detail
  | Tail_undecodable { offset; _ } -> Printf.sprintf "the line at byte %d does not decode" offset
  | Moved_while_reading -> "it changed while its tail was read"
;;

let unplaced_to_string = function
  | No_turn_recorded -> "the turn log has no line"
  | Turn_log_unread error -> "the turn log was not read: " ^ Turn_log.read_error_to_string error
  | Last_turn_on_another_trace { trace } ->
    Printf.sprintf "the turn log's last unit ends on trace %s" trace
  | Memory_log_unread error ->
    "the Memory log was not read: " ^ memory_log_error_to_string error
  | Turn_records_unread { detail } -> "the turn records were not read: " ^ detail
;;

let to_string = function
  | Whole_history unplaced -> "whole history: " ^ unplaced_to_string unplaced
  | Back_to { message; place } ->
    Printf.sprintf "message %d, %s" message (place_to_string place)
;;
