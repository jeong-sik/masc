open Result.Syntax
module Source = Patchbay_goal_source
module Cursor = Patchbay_goal_source.Cursor
module StringMap = Set_util.StringMap

(* What the producer has read. [outside_moves] maps a Goal to the event id of
   the last phase row a person or a service wrote for it, the value
   [Source.route] carries from row to row. *)
type file = {
  cursor : Cursor.t;
  outside_moves : string StringMap.t;
}

let equal_file a b =
  Cursor.equal a.cursor b.cursor
  && StringMap.equal String.equal a.outside_moves b.outside_moves

let file_to_yojson { cursor; outside_moves } : Yojson.Safe.t =
  `Assoc
    [
      ("cursor", Cursor.to_yojson cursor);
      ( "outside_moves",
        `Assoc
          (List.map
             (fun (goal_id, event_id) -> (goal_id, `String event_id))
             (StringMap.bindings outside_moves)) );
    ]

let blank value = String.equal (String.trim value) ""

let outside_moves_of_yojson = function
  | `Assoc members ->
      List.fold_left
        (fun acc (goal_id, value) ->
          let* moves = acc in
          match value with
          | `String event_id
            when (not (blank goal_id)) && (not (blank event_id))
                 && not (StringMap.mem goal_id moves) ->
              Ok (StringMap.add goal_id event_id moves)
          | _ ->
              Error
                (Printf.sprintf
                   "outside_moves[%S] must be a non-blank event id, once" goal_id))
        (Ok StringMap.empty) members
  | _ -> Error "outside_moves must be an object"

(* The file this module writes and no other shape: a new state file has no
   older reader. *)
let file_of_yojson = function
  | `Assoc members -> (
      match
        ( List.sort String.compare (List.map fst members),
          List.assoc_opt "cursor" members,
          List.assoc_opt "outside_moves" members )
      with
      | [ "cursor"; "outside_moves" ], Some cursor, Some outside_moves ->
          let* cursor = Cursor.of_yojson cursor in
          let* outside_moves = outside_moves_of_yojson outside_moves in
          Ok { cursor; outside_moves }
      | _ -> Error "needs exactly the fields cursor and outside_moves")
  | _ -> Error "must be an object"

let load path : (file option, string) result =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (code, _, _) ->
      Error (Printf.sprintf "stat %s: %s" path (Unix.error_message code))
  | { Unix.st_kind = Unix.S_REG; _ } -> (
      match Fs_compat.load_file path with
      | exception Unix.Unix_error (code, _, _) ->
          Error (Printf.sprintf "read %s: %s" path (Unix.error_message code))
      | exception Sys_error detail -> Error detail
      | content ->
          let* json = Safe_ops.parse_json_safe ~context:path content in
          Result.map Option.some
            (Result.map_error
               (fun detail -> Printf.sprintf "%s %s" path detail)
               (file_of_yojson json)))
  | {
      Unix.st_kind =
        ( Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO
        | Unix.S_SOCK );
      _;
    } ->
      Error (Printf.sprintf "%s is not a regular file" path)

let save path file =
  Fs_compat.save_file_atomic_strict path
    (Yojson.Safe.pretty_to_string (file_to_yojson file) ^ "\n")

let with_file_lock path (body : unit -> ('a, string) result) =
  match Fs_compat.mkdir_p (Filename.dirname path) with
  | exception Unix.Unix_error (code, _, _) ->
      Error (Printf.sprintf "mkdir %s: %s" path (Unix.error_message code))
  | exception Sys_error detail -> Error detail
  | () -> (
      let lock_path = File_lock_eio.lock_file_path path in
      match File_lock_eio.with_durable_lock_observed ~lock_path body with
      | File_lock_eio.Lock_not_acquired error ->
          Error (File_lock_eio.durable_lock_error_to_string error)
      | File_lock_eio.Body_completed { value; release_error } ->
          Option.iter
            (fun error ->
              Log.Keeper.warn
                "patchbay_goal_producer: lock release warning lock=%s: %s"
                lock_path
                (File_lock_eio.durable_lock_error_to_string error))
            release_error;
          value)

let same_file a b =
  match (a, b) with
  | None, None -> true
  | Some a, Some b -> equal_file a b
  | None, Some _ | Some _, None -> false

type committed =
  | Committed of Patchbay_engine.dispatched_effect list
  | Moved  (** Another reader moved the cursor after this step read. *)

(* One step under the file's lock: the cursor must be the one the step read
   from, the engine routes and saves first, and the file is saved after. *)
let commit ~config ?now ~path ~read_from next envelope =
  with_file_lock path (fun () ->
      let* current = load path in
      if not (same_file current read_from) then Ok Moved
      else
        let* effects =
          match envelope with
          | None -> Ok []
          | Some envelope -> Patchbay_runtime.emit_trigger ~config ?now envelope
        in
        let* () = save path next in
        Ok (Committed effects))

let envelope_of (signal : Source.signal) =
  Patchbay_producer.envelope
    (Patchbay_producer.Goal_recorded
       {
         event_id = signal.event_id;
         goal_id = signal.goal_id;
         move = signal.fact;
         revision_digest = signal.revision_digest;
         actor = signal.actor;
       })

(* A cursor the ledger no longer bears out is logged once, here, and the
   producer reads on from the ledger's end: reading from the start would let
   old events ring all at once. *)
let read_step window cursor =
  match Source.read window cursor with
  | Ok step -> Ok step
  | Error
      (( Source.Cursor_past_end _ | Source.Cursor_off_row _
       | Source.Ledger_missing _ ) as error) ->
      Log.Keeper.warn
        "patchbay_goal_producer: %s; reading on from the end of the ledger"
        (Source.error_to_string error);
      Result.map_error Source.error_to_string (Source.read window None)
  | Error ((Source.Ledger_unreadable _ | Source.Ledger_moved _) as error) ->
      Error (Source.error_to_string error)

let catch_up ~(config : Workspace.config) ?now () =
  let path =
    Patchbay_runtime.goal_producer_file_path
      ~config_root:
        (Config_dir_resolver.config_root_path_for_base_path
           ~base_path:config.base_path)
  in
  let window = Source.ledger_window ~path:(Goal_store.goal_events_path config) in
  let rec step dispatched =
    let* read_from = load path in
    let cursor = Option.map (fun file -> file.cursor) read_from in
    let outside_moves =
      match read_from with
      | Some file -> file.outside_moves
      | None -> StringMap.empty
    in
    let* found = read_step window cursor in
    let next, envelope, last =
      match found with
      | Source.End { cursor } -> ({ cursor; outside_moves }, None, true)
      | Source.Row { row; after } ->
          let routed =
            Source.route
              ~outside_move:(StringMap.find_opt row.goal_id outside_moves)
              row
          in
          let outside_moves =
            match routed.outside_move with
            | Some event_id -> StringMap.add row.goal_id event_id outside_moves
            | None -> outside_moves
          in
          ( { cursor = after; outside_moves },
            Option.map envelope_of routed.signal,
            false )
    in
    if same_file read_from (Some next) then Ok (List.rev dispatched)
    else
      let* committed = commit ~config ?now ~path ~read_from next envelope in
      match (committed, last) with
      | Moved, (true | false) -> step dispatched
      | Committed effects, false -> step (List.rev_append effects dispatched)
      | Committed effects, true -> Ok (List.rev (List.rev_append effects dispatched))
  in
  step []

type t = {
  asks : unit Eio.Stream.t;
  asked : bool Atomic.t;
}

(* [asked] is true from an ask until the fiber starts the pass that answers
   it. Only the ask that sets it adds to the stream, and the stream is empty
   then, so [add] never waits. An ask while it is true is folded into that
   pass, which has not read the ledger yet. *)
let wake t =
  if Atomic.compare_and_set t.asked false true then Eio.Stream.add t.asks ()

let pass ~config =
  match catch_up ~config () with
  | Ok (_ : Patchbay_engine.dispatched_effect list) -> ()
  | Error detail -> Log.Keeper.warn "patchbay_goal_producer: %s" detail
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
      Log.Keeper.warn "patchbay_goal_producer: a pass raised: %s"
        (Printexc.to_string exn)

let start ~sw ~(config : Workspace.config) =
  let t = { asks = Eio.Stream.create 1; asked = Atomic.make false } in
  let base_path = config.base_path in
  let unsubscribe =
    Goal_event_observation.subscribe (fun ~base_path:written ->
        if String.equal written base_path then wake t)
  in
  Eio.Switch.on_release sw unsubscribe;
  wake t;
  Eio.Fiber.fork ~sw (fun () ->
      let rec serve () =
        Eio.Stream.take t.asks;
        Atomic.set t.asked false;
        pass ~config;
        serve ()
      in
      serve ());
  t
