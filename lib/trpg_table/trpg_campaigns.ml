module Laws = Trpg_campaigns_laws
module State = Trpg_state
module Event = Trpg_event
module Tally = Trpg_tally

open Result.Syntax

type error = Addon_records.Log.error

(* A campaign whose lines are held: its log, the lines read last, and the
   table that they fold to. *)
type played = { log : Trpg_log.t; mutable lines : Trpg_log.line list; mutable table : State.t option }

(* A campaign below the last one ended, so only its pictures change it. Its
   lines are let go once none is waited for and the last answer is synced. *)
type closed = { tally : Tally.t; mutable drawing : played option }

type t = {
  state : string;  (** The worker's state folder. *)
  folder : string;
  played : (int, played) Hashtbl.t;
  closed : (int, closed) Hashtbl.t;
  mutable replayed : (int * Trpg_log.t) option;
}

let campaigns_folder = "campaigns"

let create state =
  { state; folder = Filename.concat (Filename.concat state Trpg_log.table_folder) campaigns_folder;
    played = Hashtbl.create 4; closed = Hashtbl.create 16; replayed = None }

let log_of campaigns number =
  Trpg_log.create ~state:campaigns.state [ Trpg_log.table_folder; campaigns_folder; string_of_int number ]

let log_path campaigns number = Trpg_log.path (log_of campaigns number)

let played campaigns number =
  match Hashtbl.find_opt campaigns.played number with
  | Some played -> played
  | None ->
    let played = { log = log_of campaigns number; lines = []; table = None } in
    Hashtbl.replace campaigns.played number played;
    played

(* The lines after those folded before. The log hands back the very lines
   that it decoded, unless the file is another one. *)
let rec gained before now = match before, now with
  | [], now -> Some now
  | one :: before, other :: now when one == other -> gained before now
  | _ :: _, ([] | _ :: _) -> None

let rec fold table = function
  | [] -> Ok table
  | line :: rest -> let* table = State.advance table line in fold (Some table) rest

let table played =
  let* lines = Trpg_log.read played.log in
  let* table = match gained played.lines lines with
    | Some gained -> fold played.table gained
    | None -> fold None lines in
  played.lines <- lines;
  played.table <- table;
  Ok table

(* -- The folders. -- *)

let number_of name =
  let decimal = String.for_all (function '0' .. '9' -> true | _ -> false) name in
  if decimal && not (String.starts_with ~prefix:"0" name) then int_of_string_opt name else None

let refuse format = Printf.ksprintf (fun text -> Error (`Log_error text)) format

(* How many campaign folders there are, which are named 1 to that. A plain
   file is no campaign: a file browser leaves one where somebody looked. *)
let count campaigns =
  let folder = campaigns.folder in
  match if Sys.file_exists folder then Array.to_list (Sys.readdir folder) else [] with
  | exception Sys_error problem -> Error (`Io_error problem)
  | names ->
    let* found = Masc_result_list.map (fun name ->
        let path = Filename.concat folder name in
        match Sys.is_directory path, number_of name with
        | exception Sys_error problem -> Error (`Io_error problem)
        | true, Some number -> Ok (Some number)
        | true, None -> refuse "%s is not a campaign folder: each is named by its number from 1" path
        | false, Some _ -> refuse "%s is a file where a campaign's folder goes" path
        | false, None -> Ok None) names in
    let numbers = List.sort Int.compare (List.filter_map Fun.id found) in
    (match List.find_opt (fun (place, number) -> not (Int.equal place number))
             (List.mapi (fun at number -> at + 1, number) numbers) with
     | Some (missing, _) -> refuse "campaign folders skip %d under %s" missing folder
     | None -> Ok (List.length numbers))

(* -- Reading. -- *)

type current = { state : Laws.state; table : State.t option }

let opens current = Laws.next_number current.state

let state_of number (table : State.t) = match table.ended with
  | None -> Laws.Playing number
  | Some ending -> Laws.Over (number, ending)

let close campaigns number =
  match Hashtbl.find_opt campaigns.closed number with
  | Some closed -> Ok closed
  | None ->
    let held = played campaigns number in
    let* table = table held in
    (match table with
     | None -> refuse "campaign %d under %s holds no complete line, and another follows it" number campaigns.folder
     | Some table ->
       match table.ended with
       | None -> refuse "campaign %d under %s did not end, and another follows it" number campaigns.folder
       | Some _ ->
         let closed = { tally = Tally.of_table number table; drawing = if table.draws then Some held else None } in
         Hashtbl.replace campaigns.closed number closed;
         Hashtbl.remove campaigns.played number;
         Ok closed)

let numbers_below last = List.init (max 0 (last - 1)) (fun index -> index + 1)

let current campaigns =
  let* highest = count campaigns in
  let at number =
    if number < 1 then Ok None else Result.map (Option.map (fun table -> number, table)) (table (played campaigns number)) in
  let* last = at highest in
  let* last = match last with
    | Some last -> Ok (Some last)
    | None ->
      (* The highest folder was opened in part, or there is none. *)
      let* before = at (highest - 1) in
      (match before with
       | Some before -> Ok (Some before)
       | None when highest > 1 -> refuse "campaign %d under %s holds no complete line" (highest - 1) campaigns.folder
       | None -> Ok None) in
  match last with
  | None -> Ok { state = Laws.Empty; table = None }
  | Some (number, table) ->
    (match table.ended with
     | None when number < highest ->
       refuse "campaign %d under %s did not end, and another follows it" number campaigns.folder
     | Some _ | None ->
       let* () = Masc_result_list.iter (close campaigns) (numbers_below number) in
       Ok { state = state_of number table; table = Some table })

let tallies campaigns current =
  match current.table with
  | None -> Ok []
  | Some table ->
    let last = Laws.number current.state in
    let* earlier = Masc_result_list.map (fun number ->
        Result.map (fun closed -> closed.tally) (close campaigns number)) (List.rev (numbers_below last)) in
    Ok (Tally.of_table last table :: earlier)

let lines campaigns current = match Laws.number current.state with
  | 0 -> []
  | number -> (played campaigns number).lines

(* An ended campaign gains only the pictures of its last scenes. Its log is
   kept while it is read again, so that a line is decoded once. *)
let ended_lines campaigns number =
  let log = match campaigns.replayed with
    | Some (kept, log) when Int.equal kept number -> log
    | Some _ | None ->
      let log = log_of campaigns number in
      campaigns.replayed <- Some (number, log);
      log in
  Trpg_log.read log

let last_log campaigns current = match Laws.number current.state with
  | 0 -> None
  | number -> Some (played campaigns number).log

let confirm ?writes campaigns current = match last_log campaigns current with
  | Some log -> Trpg_log.confirm ?writes log
  | None -> Ok ()

(* -- Writing. -- *)

type refused = [ `Not_now of Laws.state ]

type role = Opens | Ends of Trpg_ending.t | Brings_a_picture | Follows | Plays

let role = function
  | Event.Campaign_opened _ -> Opens
  | Event.Ended { ending; at = _ } -> Ends ending
  | Event.Picture_drawn _ | Event.Picture_refused _ -> Brings_a_picture
  | Event.Follows_set _ | Event.Next_refused _ -> Follows
  | Event.Pictures_chosen | Event.Narration_requested _ | Event.Scene_narrated _
  | Event.Epilogue _ | Event.Narration_refused _ | Event.Decision_asked _ | Event.Decision_answered _
  | Event.Decision_written _ | Event.Declared _ | Event.Operator_asked _ | Event.Operator_answered _
  | Event.Round_closed _ | Event.Seat_joined _ | Event.Picture_requested _ -> Plays

(* A write that opens a campaign may end it too. It asks for the open, and
   the fold takes the end. *)
let request_of line =
  let roles = List.map role line in
  let first = List.find_map (function
      | Opens -> Some Laws.Open
      | Ends ending -> Some (Laws.Finish ending)
      | Brings_a_picture | Follows | Plays -> None) roles in
  match first, roles with
  | Some request, _ -> request
  | None, Brings_a_picture :: rest when List.for_all ((=) Brings_a_picture) rest -> Laws.Picture
  | None, Follows :: rest when List.for_all ((=) Follows) rest -> Laws.Follow
  | None, ([] | (Opens | Ends _ | Brings_a_picture | Follows | Plays) :: _) -> Laws.Play

let after current line =
  let request = request_of line in
  match Laws.step current.state request with
  | None -> Error (`Not_now current.state)
  | Some moved ->
    let* table = State.advance (match request with
        | Laws.Open -> None
        | Laws.Finish _ | Laws.Play | Laws.Picture | Laws.Follow -> current.table) line in
    Ok { state = state_of (Laws.number moved) table; table = Some table }

let write ?writes campaigns line =
  let* now = current campaigns in
  let* next = after now line in
  let number = Laws.number next.state in
  (* A campaign follows from how the one before it ended. *)
  let* () = if number > Laws.number now.state then confirm ?writes campaigns now else Ok () in
  Trpg_log.append ?writes (played campaigns number).log line

(* -- The pictures. -- *)

type waiting = { campaign : int; table : State.t; asked : State.drawing Trpg_scene_laws.asked }

let oldest campaign table = match table with
  | Some (table : State.t) ->
    (match table.pictures.waited_for with asked :: _ -> Some { campaign; table; asked } | [] -> None)
  | None -> None

let rec first_waiting campaigns (current : current) = function
  | [] -> Ok (oldest (Laws.number current.state) current.table)
  | number :: rest ->
    let* closed = close campaigns number in
    (match closed.drawing with
     | None -> first_waiting campaigns current rest
     | Some held ->
       let* now = table held in
       let* () = Trpg_log.confirm held.log in
       match oldest number now with
       | Some waiting -> Ok (Some waiting)
       | None -> closed.drawing <- None; first_waiting campaigns current rest)

let open_picture campaigns =
  let* now = current campaigns in
  first_waiting campaigns now (numbers_below (Laws.number now.state))

let write_picture ?writes campaigns number line =
  let* now = current campaigns in
  if number >= Laws.number now.state then write ?writes campaigns line
  else
    let* _ = match request_of line, Laws.step now.state Laws.Picture with
      | Laws.Picture, Some state -> Ok state
      | (Laws.Picture | Laws.Open | Laws.Finish _ | Laws.Play | Laws.Follow), (Some _ | None) -> Error (`Not_now now.state) in
    let* closed = close campaigns number in
    match closed.drawing with
    | None -> refuse "campaign %d waits for no picture" number
    | Some held ->
      let* before = table held in
      let* _ = State.advance before line in
      Trpg_log.append ?writes held.log line
