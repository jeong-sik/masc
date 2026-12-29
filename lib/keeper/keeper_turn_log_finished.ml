module Turn_log = Keeper_turn_log
module Store = Keeper_turn_log_store
module Scan = Private_jsonl_scan

let page_size = 400

(* A call and the close can share a timestamp. A clock adjustment can
   put the closing line before the opening line. *)
let calls_until ~opened_at ~closed_at = Float.succ (Float.max opened_at closed_at)

type t =
  { keeper_name : string
  ; opened : int
  ; opened_at : float
  ; closed_at : float
  ; turn_ref : Ids.Turn_ref.t
  ; task : Keeper_turn_log.task_evidence
  ; stimuli : Keeper_turn_log.stimulus list
  ; outcome : Keeper_turn_log.outcome
  }

let unreadable ~keeper_name record reason =
  Log.Keeper.warn ~keeper_name "turn log: %s: %s" record reason;
  record ^ " could not be read"
;;

(* A [Closed] line read on the way back, until the [Opened] line it names. *)
type closed =
  { opened_line : int
  ; ended_at : float
  ; how : Turn_log.outcome
  }

let turn_log = "the turn log"

let log_unread ~keeper_name : Store.read_error -> string = function
  | Store.Read_failed { path = _; detail } -> unreadable ~keeper_name turn_log detail
  | (Store.Row_undecodable _ | Store.Log_start_missing | Store.Moved_while_reading) as error ->
    Store.read_error_to_string error
;;

(* The finished turns of one log, the last one first, and why the read ended
   before [f] or the log did. A log holds one open turn at a time, so a
   [Closed] line and the [Opened] line it names have no other turn between
   them. A line that does not decode ends the read: a skipped [Closed] would
   leave its turn out without a word. The turns after that line are kept. *)
let scan ~stop_at_restart ~reader ~keeper_name ~init ~f ~unclosed ~at_limit =
  let line (closed, acc) (scanned : Store.scanned) =
    match scanned.line with
    | Error (Store.Not_json | Store.Malformed _) ->
      Scan.Stop
        (acc, Some (Printf.sprintf "%s line at byte %d does not decode" turn_log scanned.at))
    | Ok (Turn_log.Closed { turn; at; outcome; _ }) ->
      Scan.Continue (Some { opened_line = turn; ended_at = at; how = outcome }, acc)
    | Ok (Turn_log.Reset { cause; _ }) when stop_at_restart && Turn_log.counts_as_restart cause ->
      Scan.Stop (acc, None)
    | Ok (Turn_log.Log_started _ | Turn_log.Reset _) -> Scan.Continue (closed, acc)
    | Ok (Turn_log.Opened { at; turn_ref; task; stimuli; _ }) ->
      let next =
        match closed with
        | Some { opened_line; ended_at; how } when Int.equal opened_line scanned.at ->
          f acc { keeper_name; opened = scanned.at; opened_at = at; closed_at = ended_at;
                  turn_ref; task; stimuli; outcome = how }
        | Some _ | None -> unclosed acc ~turn_ref ~stimuli
      in
      (match next with
       | Scan.Continue acc -> Scan.Continue (None, acc)
       | Scan.Stop acc -> Scan.Stop (acc, None))
  in
  match reader with
  | Error error -> init, Some (log_unread ~keeper_name error)
  | Ok None -> init, None
  | Ok (Some log) ->
    let visit ((_, acc) as state) row =
      match at_limit acc row with
      | None -> line state row
      | Some final -> Scan.Stop (final, None)
    in
    (match Store.scan_back log ~init:(None, init) ~f:visit with
     | Ok (Scan.Reached_end (_, acc)) -> acc, None
     | Ok (Scan.Stopped ended) -> ended
     | Error (Scan.Read_failed { path = _; detail }) ->
       init, Some (unreadable ~keeper_name turn_log detail)
     | Error Scan.Moved -> init, Some (turn_log ^ ": " ^ Scan.error_to_string Scan.Moved))
;;

let fold ~path ~keeper_name ~init ~f =
  scan ~stop_at_restart:false ~reader:(Store.read_for_scan path) ~keeper_name ~init ~f
    ~at_limit:(fun _ _ -> None)
    ~unclosed:(fun acc ~turn_ref:_ ~stimuli:_ -> Scan.Continue acc)
;;

type preceding = Start_of_log | Previous_close of float | Uncertain

type page = {
  turns : t list;
  before : string option;
  preceding : preceding;
  following_start : float option;
  problem : string option;
}

let position (reader : Store.reader) ~keeper_name ~scope at turn_ref =
  let key =
    [ Turn_log.Log_id.to_string reader.start.id; keeper_name; scope; string_of_int at;
      Ids.Turn_ref.to_string turn_ref ]
    |> List.map (fun s -> `String s)
    |> fun fields -> Agent_core_sha256.hex (Yojson.Safe.to_string (`List fields))
  in
  string_of_int at ^ ":" ^ key
;;

let resume reader ~keeper_name ~scope key =
  match String.split_on_char ':' key with
  | [offset; _] ->
    (match int_of_string_opt offset with
     | None -> Error Scan.Moved
     | Some at ->
       Store.before reader ~at ~anchor:(fun (row : Store.scanned) ->
         match row.line with
         | Ok (Turn_log.Opened { turn_ref; at = opened_at; _ }) ->
           if String.equal key (position reader ~keeper_name ~scope at turn_ref)
           then Some opened_at else None
         | Ok (Turn_log.Log_started _ | Turn_log.Closed _ | Turn_log.Reset _) | Error _ ->
           None))
  | _ -> Error Scan.Moved
;;

let page ~path ~keeper_name ~scope ~before =
  let failed message = { turns = []; before = None; preceding = Uncertain; following_start = None; problem = Some message } in
  match Store.read_for_scan path with
  | Error error -> failed (log_unread ~keeper_name error)
  | Ok None ->
    if Option.is_some before then failed (Scan.error_to_string Scan.Moved)
    else { turns = []; before = None; preceding = Start_of_log; following_start = None; problem = None }
  | Ok (Some log) ->
    let start =
      match before with
      | None -> Ok (log, None)
      | Some key ->
        resume log ~keeper_name ~scope key
        |> Result.map (fun (reader, time) -> reader, Some time)
    in
    (match start with
     | Error error -> failed (Scan.error_to_string error)
     | Ok (reader, following_start) ->
       (* Peek at most one line in this same scan. Do not collect another
          turn. Its closing time can contradict the oldest opening even
          when the caller never asks for an older page. *)
       let at_limit (left, turns, _) (row : Store.scanned) =
         if left > 0 then None
         else
           let preceding = match row.line with
             | Ok (Turn_log.Closed { at; _ }) -> Previous_close at
             | Ok (Turn_log.Log_started _) -> Start_of_log
             | Error _ | Ok (Turn_log.Reset _ | Turn_log.Opened _) -> Uncertain
           in
           Some (left, turns, preceding)
       in
       let (left, turns, preceding), problem =
         scan ~stop_at_restart:false ~reader:(Ok (Some reader)) ~keeper_name ~at_limit
           ~init:(page_size, [], Start_of_log)
           ~f:(fun (left, turns, edge) turn -> Scan.Continue (left - 1, turn :: turns, edge))
           ~unclosed:(fun acc ~turn_ref:_ ~stimuli:_ -> Scan.Continue acc)
       in
       let before =
         match turns, problem with
         | oldest :: _, None when left = 0 ->
           Some (position reader ~keeper_name ~scope oldest.opened oldest.turn_ref)
         | [], _ | _ :: _, _ -> None
       in
       { turns; before; preceding; following_start; problem })
;;

let fold_recent_admissions ~path ~keeper_name ~init ~f =
  scan ~stop_at_restart:true ~reader:(Store.read_for_scan path) ~keeper_name ~init
    ~at_limit:(fun _ _ -> None)
    ~f:(fun acc turn -> f acc ~turn_ref:turn.turn_ref ~stimuli:turn.stimuli ~outcome:(Some turn.outcome))
    ~unclosed:(fun acc ~turn_ref ~stimuli -> f acc ~turn_ref ~stimuli ~outcome:None)
;;

let path ~config ~keeper_name =
  Store.path_for_keepers_dir
    ~keepers_dir:(Workspace.keepers_runtime_dir config)
    ~keeper_id:keeper_name
;;
