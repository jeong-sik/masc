open Result.Syntax
module Outbox = Keeper_client_tool_outbox

let schema = "masc.keeper.client-session-results.v1"
let filename = "session-results.json"

type record =
  { session_id : string
  ; receipt_ids : string list
  }

let path ~base_path ~keeper_name =
  Keeper_official_client_paths.state_dir ~base_path ~keeper_name
  |> Result.map (fun directory -> Filename.concat directory filename)
;;

let to_json record =
  `Assoc
    [ "schema", `String schema
    ; "session_id", `String record.session_id
    ; "receipt_ids", `List (List.map (fun id -> `String id) record.receipt_ids)
    ]
;;

let receipt_id = function
  | `String id -> Ok id
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
    Error "a receipt id is not a string"
;;

let of_json = function
  | `Assoc fields ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ ("receipt_ids", `List ids); ("schema", `String stored); ("session_id", `String session_id) ]
       when String.equal stored schema ->
       let+ receipt_ids =
         List.fold_right
           (fun id ids ->
              let* ids = ids in
              let+ id = receipt_id id in
              id :: ids)
           ids
           (Ok [])
       in
       { session_id; receipt_ids }
     | _ -> Error "the fields are not exact")
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error "not a JSON object"
;;

let read path =
  let* body =
    Fs_compat.load_owned_regular_file ~ownership_root:(Filename.dirname path) path
    |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string
  in
  match body with
  | None -> Ok None
  | Some body ->
    let* json = Safe_ops.parse_json_off_fiber ~context:path body in
    let+ record = of_json json in
    Some record
;;

let held_by ~base_path ~keeper_name ~session_id =
  let* path = path ~base_path ~keeper_name in
  let+ record = read path in
  match record with
  | Some record when String.equal record.session_id session_id -> record.receipt_ids
  | Some _ | None -> []
;;

let save ~base_path ~keeper_name record =
  let* path = path ~base_path ~keeper_name in
  Keeper_fs.save_json_durable_atomic ~ownership_root:base_path ~pretty:false path (to_json record)
  |> Result.map_error Keeper_fs.durable_write_error_to_string
;;

type turn =
  { sw : Eio.Switch.t
  ; base_path : string
  ; keeper_name : string
  ; keeper_turn_id : int option
  ; results : Outbox.attempt_results
  ; mutable answered : bool
  ; mutable held_cleared : bool
  }

let start ~sw ~base_path ~keeper_name ~keeper_turn_id results =
  { sw
  ; base_path
  ; keeper_name
  ; keeper_turn_id
  ; results
  ; answered = false
  ; held_cleared = false
  }
;;

(* Neither step may end the turn it serves: a result that stays in the outbox
   is sent once more. *)
let outcome_of step =
  match step () with
  | outcome -> outcome
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    Error (Printexc.to_string exn)
;;

let clear_held turn =
  Eio.Fiber.fork_daemon ~sw:turn.sw (fun () ->
    (match
       outcome_of (fun () ->
         Outbox.acknowledge_held ?turn_id:turn.keeper_turn_id turn.results.held)
     with
     | Ok () -> turn.held_cleared <- true
     | Error detail ->
       Log.Keeper.warn
         ~keeper_name:turn.keeper_name
         "results the resumed conversation holds stay in the outbox: %s"
         detail);
    `Stop_daemon)
;;

let model_answered turn =
  if not turn.answered
  then (
    turn.answered <- true;
    match Outbox.receipt_ids turn.results.held with
    | [] -> ()
    | _ :: _ -> clear_held turn)
;;

let unread turn =
  if turn.held_cleared then [ turn.results.rest ] else [ turn.results.rest; turn.results.held ]
;;

let record_stop turn ~session_id ~read =
  match List.concat_map Outbox.receipt_ids (unread turn @ Option.to_list read) with
  | [] -> ()
  | receipt_ids ->
    (match
       outcome_of (fun () ->
         save ~base_path:turn.base_path ~keeper_name:turn.keeper_name { session_id; receipt_ids })
     with
     | Ok () -> ()
     | Error detail ->
       Log.Keeper.warn
         ~keeper_name:turn.keeper_name
         "the next turn sends %d results this conversation holds again: %s"
         (List.length receipt_ids)
         detail)
;;

let recording_owner_stop turn ~session_id ~read run =
  match run () with
  | result -> result
  | exception exn when Keeper_owner_signals.is_owner_cancel_reason exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    if turn.answered
    then
      Eio.Cancel.protect (fun () ->
        Option.iter
          (fun session_id -> record_stop turn ~session_id ~read:(read ()))
          (session_id ()));
    Printexc.raise_with_backtrace exn backtrace
;;
