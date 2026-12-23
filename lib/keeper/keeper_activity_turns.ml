module Store = Keeper_turn_log_store
module String_map = Map.Make (String)

type logged =
  { opened_at : float
  ; closed : Keeper_turn_log.outcome option
  }

type error =
  | Log_unread of string
  | Log_moved
  | Line_undecodable of { offset : int }

let error_to_string = function
  | Log_unread detail -> "turn log unread: " ^ detail
  | Log_moved -> "turn log moved while it was read"
  | Line_undecodable { offset } -> Printf.sprintf "turn log line at %d does not decode" offset
;;

(* The lowest turn number [turns] holds for each trace. *)
let lowest_by_trace turns =
  List.fold_left
    (fun lowest turn_ref ->
      let trace = Ids.Turn_ref.trace_id turn_ref in
      let number = Ids.Turn_ref.absolute_turn turn_ref in
      match String_map.find_opt trace lowest with
      | Some known when known <= number -> lowest
      | Some _ | None -> String_map.add trace number lowest)
    String_map.empty
    turns
;;

(* A turn of a trace the window does not name is never the start: a log that
   holds a Keeper made again under the same name would otherwise stop the
   read before a window turn's line. *)
let starts_window ~since ~lowest ~at turn_ref =
  at <= since
  &&
  match String_map.find_opt (Ids.Turn_ref.trace_id turn_ref) lowest with
  | Some number -> Ids.Turn_ref.absolute_turn turn_ref <= number
  | None -> false
;;

(* What the lines read so far, the last of the log back to one of them, hold
   of the window. *)
type held =
  { turns : (Ids.Turn_ref.t * logged) list (* In log order. *)
  ; closing : (int * Keeper_turn_log.outcome) option
  (* The [Closed] line whose [Opened] line is not read yet: the offset it
     names and its outcome. *)
  ; undecodable : int option (* The first line that does not decode. *)
  }

let nothing = { turns = []; closing = None; undecodable = None }

(* A turn that opens at or after [until] made no call before it, and every
   turn before it has its [Closed] line by then: that line and the ones after
   it are past the window. *)
let read_back ~since ~until ~lowest held (scanned : Store.scanned) =
  match scanned.line with
  | Error (Store.Not_json | Store.Malformed _) ->
    Private_jsonl_scan.Continue { held with undecodable = Some scanned.at }
  | Ok (Keeper_turn_log.Closed { turn; outcome; _ }) ->
    Private_jsonl_scan.Continue { held with closing = Some (turn, outcome) }
  | Ok (Keeper_turn_log.Log_started _ | Keeper_turn_log.Reset _) -> Private_jsonl_scan.Continue held
  | Ok (Keeper_turn_log.Opened { at; turn_ref; _ }) ->
    let held =
      if at >= until
      then nothing
      else (
        let closed =
          match held.closing with
          | Some (turn, outcome) when Int.equal turn scanned.at -> Some outcome
          | Some ((_ : int), (_ : Keeper_turn_log.outcome)) | None -> None
        in
        { held with turns = (turn_ref, { opened_at = at; closed }) :: held.turns; closing = None })
    in
    if starts_window ~since ~lowest ~at turn_ref
    then Private_jsonl_scan.Stop held
    else Private_jsonl_scan.Continue held
;;

let refusal_of_store : Store.read_error -> error = function
  | Read_failed { path; detail } -> Log_unread (path ^ ": " ^ detail)
  | Row_undecodable { offset; reason = Not_json | Malformed _ } -> Line_undecodable { offset }
  | Log_start_missing as error -> Log_unread (Store.read_error_to_string error)
  | Moved_while_reading -> Log_moved
;;

let read ~path ~since ~until ~turns =
  match turns with
  | [] -> Ok []
  | (_ : Ids.Turn_ref.t) :: _ ->
    (match Store.read_for_scan path with
     | Error error -> Error (refusal_of_store error)
     | Ok None -> Ok []
     | Ok (Some log) ->
       let lowest = lowest_by_trace turns in
       (match Store.scan_back log ~init:nothing ~f:(read_back ~since ~until ~lowest) with
        | Ok (Private_jsonl_scan.Reached_end held | Private_jsonl_scan.Stopped held) ->
          (match held.undecodable with
           | Some offset -> Error (Line_undecodable { offset })
           | None -> Ok held.turns)
        | Error (Private_jsonl_scan.Read_failed { path; detail }) ->
          Error (Log_unread (path ^ ": " ^ detail))
        | Error Private_jsonl_scan.Moved -> Error Log_moved))
;;
