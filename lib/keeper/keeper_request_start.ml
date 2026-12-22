module Store = Keeper_turn_log_store
module Front = Librarian_observation_laws.Front

type log_end =
  | Before_start
  | Ended_at of { turn_log : Keeper_turn_log.Log_id.t; offset : int }
  | Unread

type start =
  | From_message of int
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
  Keeper_memory_health_input.written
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

type standing =
  | Unknown_until_next_request
  | View_unavailable
  | No_read_end
  | Not_behind of
      { sends_from : int
      ; read_end : int
      }
  | Behind of
      { sends_from : int
      ; read_end : int
      }
  | Not_comparable of unresolved

type lines =
  { turn_log : Keeper_turn_log.Log_id.t
  ; line : int
  ; within : Librarian_log.within
  ; log_end : int
  }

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
      | From_message sends_from, Ended_at { turn_log; offset } ->
        if not (Front.anchor Keeper_turn_log.Log_id.equal view.turn_log (Some turn_log))
        then Not_comparable Lines_unread
        else
          (* Equal request ids can come from separate parses. Use the writer's
             identity so its per-log decode index survives the next request. *)
          let lines = { turn_log = view.turn_log; line; within; log_end = offset } in
          (match (lines_since lines : Keeper_covered_point.unread_lines) with
           | Reset_at { offset } -> Not_comparable (Reset_between { offset })
           | Not_scanned { detail = (_ : string) } -> Not_comparable Lines_unread
           | No_reset ->
             let read_end = view.covered.closed_messages in
             if Front.behind sends_from read_end
             then Behind { sends_from; read_end }
             else Not_behind { sends_from; read_end }))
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
