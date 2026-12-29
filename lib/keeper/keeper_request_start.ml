module Store = Keeper_turn_log_store
module Front = Librarian_observation_laws.Front

type log_end =
  | Before_start
  | Ended_at of { turn_log : Keeper_turn_log.Log_id.t; offset : int }
  | Unread

type place =
  { message : int
  ; rows_before : Keeper_turn_rows.run option
  }

let place openings ~first_atom =
  { message = Runtime_model_input_tail_window.sends_from openings ~first_atom
  ; rows_before = Keeper_turn_rows.run_before openings ~atom:first_atom
  }
;;

type start =
  | From_message of place
  | From_handoff_list

type t =
  { trace_id : string
  ; sends_from : start
  ; log_end : log_end
  }

let turns_path ~config ~keeper_name =
  Store.path_for_keepers_dir
    ~keepers_dir:(Workspace.keepers_runtime_dir config)
    ~keeper_id:keeper_name
;;

let of_request ~config ~keeper_name ~trace_id ~sends_from =
  let log_end =
    match Store.read_for_request (turns_path ~config ~keeper_name) with
    | Ok None -> Before_start
    | Ok (Some (turn_log, offset)) -> Ended_at { turn_log; offset }
    | Error error ->
      Log.Keeper.warn
        ~keeper_name
        "request start: the turn log boundary is unreadable, so this start cannot be compared with \
         the Memory read end: %s"
        (Store.read_error_to_string error);
      Unread
  in
  { trace_id; sends_from; log_end }
;;

let starts : (string * string, t) Hashtbl.t = Hashtbl.create 16
let mutex = Stdlib.Mutex.create ()
let key ~config ~keeper_name = Workspace.keepers_runtime_dir config, keeper_name

let announce ~config ~keeper_name =
  Keeper_memory_health_input.written Health_only
    ~keepers_dir:(Workspace.keepers_runtime_dir config)
    ~keeper_id:keeper_name
;;

let record ~config ~keeper_name start =
  Stdlib.Mutex.protect mutex (fun () ->
    Hashtbl.replace starts (key ~config ~keeper_name) start);
  announce ~config ~keeper_name
;;

let latest ~config ~keeper_name =
  Stdlib.Mutex.protect mutex (fun () -> Hashtbl.find_opt starts (key ~config ~keeper_name))
;;

let forget ~config ~keeper_name =
  Stdlib.Mutex.protect mutex (fun () -> Hashtbl.remove starts (key ~config ~keeper_name));
  announce ~config ~keeper_name
;;

type unresolved =
  | Other_trace
  | Handoff_list
  | Reset_between of { offset : int }
  | Log_end_unread
  | Lines_unread

type compared =
  { start : place
  ; read_end : int
  ; read_through : int option
  }

type standing =
  | Unknown_until_next_request
  | View_unavailable
  | No_read_end
  | Not_behind of compared
  | Behind of compared
  | Not_comparable of unresolved

type lines =
  { turn_log : Keeper_turn_log.Log_id.t
  ; line : int
  ; within : Librarian_log.within
  ; log_end : int
  }

(* The rows before the start are no closed messages, so the count cannot pass
   them. When nothing else lies between it and the start, their turns decide. *)
let behind { start = { message; rows_before }; read_end; read_through } =
  let past_rows =
    match rows_before, read_through with
    | Some { Keeper_turn_rows.from; last_turn }, Some read_through ->
      last_turn <= read_through && not (Front.behind from read_end)
    | None, (Some _ | None) | Some _, None -> false
  in
  Front.behind message read_end && not past_rows
;;

(* The trace and the turn log come first, as they do for the request's own
   start ([Keeper_covered_point.place_of]): two counts compare only on one
   trace with no [Reset] between them. Which lines lie between depends on
   which was written first, the writer's read unit or the request. *)
let of_view ~lines_since start (view : Librarian_writer.view) =
  match view.covers_through with
  | Librarian_log.Before_first -> No_read_end
  | Librarian_log.Through { line; within } ->
    if not (String.equal view.covered.trace start.trace_id)
    then Not_comparable Other_trace
    else (
      match start.sends_from, start.log_end with
      | From_handoff_list, (Unread | Before_start | Ended_at _) -> Not_comparable Handoff_list
      | From_message _, Unread -> Not_comparable Log_end_unread
      | From_message _, Before_start -> Not_comparable Lines_unread
      | From_message place, Ended_at { turn_log; offset } ->
        if not (Front.anchor Keeper_turn_log.Log_id.equal view.turn_log (Some turn_log))
        then Not_comparable Lines_unread
        else
          (* Equal request ids can come from separate parses. Use the writer's
             identity so its per-log decode index survives the next request. *)
          let lines = { turn_log = view.turn_log; line; within; log_end = offset } in
          (match (lines_since lines : Keeper_covered_point.unread_lines) with
           | Reset_at { offset } -> Not_comparable (Reset_between { offset })
           | Not_scanned { detail = (_ : string) } -> Not_comparable Lines_unread
           | No_reset { read_through } ->
             let compared =
               { start = place; read_end = view.covered.closed_messages; read_through }
             in
             if behind compared then Behind compared else Not_behind compared))
;;

let standing_with_check ~check ~config ~keeper_name view =
  match latest ~config ~keeper_name, view with
  | None, (Some (_ : Librarian_writer.view) | None) -> Unknown_until_next_request
  | Some (_ : t), None -> View_unavailable
  | Some start, Some view ->
    let turns_path = turns_path ~config ~keeper_name in
    of_view start view ~lines_since:(fun { turn_log; line; within; log_end } ->
      Keeper_covered_point.read_unread_lines_with_check ~check ~turns_path ~turn_log ~line ~within
        ~offset:view.turn_log_offset ~covered:view.covered ~request:(Some log_end))
;;

let standing = standing_with_check ~check:Fun.id
