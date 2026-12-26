open Result.Syntax
module Wire = Keeper_process_wire
module Log_codec = Librarian_log_codec
module Turn_codec = Keeper_turn_log_codec
module Digest = Agent_core.Checkpoint_objects

type view =
  ( Librarian_writer.view
  , [ `Booting | `Stopped of Librarian_store.stop | `No_writer ] )
  result

let stop_to_wire : Librarian_store.stop -> Wire.memory_stop = function
  | Log_diverged { expected; observed } ->
    Log_diverged { expected = (expected :> string); observed = (observed :> string) }
  | Memory_unreadable -> Memory_unreadable
  | Log_unreadable -> Log_unreadable
  | Store_unwritable -> Store_unwritable
  | Raised { detail } -> Raised detail
;;

let view_to_wire : view -> Wire.memory_answer = function
  | Error `Booting -> Memory_booting
  | Error `No_writer -> No_memory_writer
  | Error (`Stopped stop) -> Memory_stopped (stop_to_wire stop)
  | Ok { turn_log; turn_log_offset; covers_through; covered; working_state } ->
    Memory_view
      { turn_log = Keeper_turn_log.Log_id.to_string turn_log
      ; turn_log_offset
      ; covers_through = Log_codec.position_to_json covers_through
      ; covered = Turn_codec.mark_to_json covered
      ; working_state
      }
;;

let stop_of_wire : Wire.memory_stop -> (Librarian_store.stop, string) result = function
  | Log_diverged { expected; observed } ->
    let* expected = Digest.digest_of_hex expected in
    let+ observed = Digest.digest_of_hex observed in
    Librarian_store.Log_diverged { expected; observed }
  | Memory_unreadable -> Ok Memory_unreadable
  | Log_unreadable -> Ok Log_unreadable
  | Store_unwritable -> Ok Store_unwritable
  | Raised detail -> Ok (Raised { detail })
;;

let read_view
      ({ turn_log; turn_log_offset; covers_through; covered; working_state } : Wire.memory_view)
  =
  let wire decoded = Result.map_error Keeper_memory_os_types.wire_error_to_string decoded in
  let* turn_log =
    Keeper_turn_log.Log_id.of_string turn_log
    |> Option.to_result ~none:(Printf.sprintf "%S names no turn log" turn_log)
  in
  let* covers_through = wire (Log_codec.position_of_json covers_through) in
  let+ covered = wire (Turn_codec.mark_of_json covered) in
  ({ turn_log; turn_log_offset; covers_through; covered; working_state } : Librarian_writer.view)
;;

let undecodable detail = `Stopped (Librarian_store.Raised { detail })

let view_of_wire : Wire.memory_answer -> view = function
  | Memory_booting -> Error `Booting
  | No_memory_writer -> Error `No_writer
  | Memory_stopped stop ->
    (match stop_of_wire stop with
     | Ok stop -> Error (`Stopped stop)
     | Error detail -> Error (undecodable detail))
  | Memory_view view -> Result.map_error undecodable (read_view view)
;;
