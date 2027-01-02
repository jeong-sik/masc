module Ask = Radio_store_ask
module Briefs = Radio_store_briefs
module Clock = Radio_store_clock
module Copy = Radio_store_copy
module Date = Radio_store_date
module History = Radio_store_history
module Json = Addon_records.Json
module Requests = Radio_store_requests
module Schedule = Radio_station.Schedule
module Script = Radio_store_script
module Song = Radio_store_song
module Sources = Radio_store_script_sources
module Summary = Radio_store_script_summary
module Verdict = Radio_store_script_verdict

open Result.Syntax

type page = { title : string option; text : string }

type desk = {
  previous : Script.kept -> Script.version -> string -> (Yojson.Safe.t option, string) result;
  passage : Script.kept -> string -> (Briefs.passage option, string) result;
  fetched : string -> (page, string) result;
  size : Yojson.Safe.t -> int;
  most : int;
}

let text value = `String value
let optional = Option.fold ~none:`Null ~some:text
let field name = function None -> [] | Some value -> [ name, value ]

let local zone at = Result.map text (Date.stamp zone (Float.floor at))

(* What the draft names and the station does not have any more is null. *)
let named name look = function
  | None -> Ok []
  | Some what ->
    let+ found = look what in
    [ name, Option.value found ~default:`Null ]

(* -- What was said lately. -- *)

let lines_a_page = 50

(* Somebody who stayed on remembers the programme before this one, too. A
   channel without programmes counts as one programme a day. *)
let since (ctx : Clock.context) =
  let zone = ctx.station.zone and starts = ctx.place.on_air.starts in
  let first = match Schedule.previous zone ctx.place.channel ~before:starts with
    | Some (before : Schedule.occurrence) -> before.first
    | None ->
      let today, _ = Schedule.broadcast_day zone starts in
      fst (Schedule.broadcast_day zone (today - 1)) in
  Float.of_int first

(* The last line first. *)
let said db (ctx : Clock.context) =
  let first = since ctx in
  let rec read cursor later =
    let* page =
      History.scripts_within db ~channel:ctx.place.channel.id ~kind:History.Words ~cursor ~most:lines_a_page in
    let inside = List.filter (fun (line : History.script) -> line.at >= first) page in
    let later = List.rev_append inside later in
    match List.rev page with
    | oldest :: _ when List.length inside = lines_a_page ->
      read (History.Before_piece (oldest.at, oldest.spoken.piece.pc_id)) later
    | [] | _ :: _ -> Ok (List.rev later) in
  read History.Latest []

let line zone (said : History.script) =
  let piece = said.spoken.piece in
  let+ at = local zone said.at in
  let notice = match piece.pc_sort with
    | Radio_panel_laws.Spot -> [ "station_notice", `Bool true ]
    | Radio_panel_laws.Voice | Radio_panel_laws.Track -> [] in
  `Assoc ([ "aired_at", at; "speaker", optional piece.pc_speaker; "text", optional piece.pc_words ] @ notice)

(* -- What belongs to the script. -- *)

let request db zone id =
  let* kept = Requests.find db id in
  match kept with
  | None -> Ok None
  | Some (kept : Requests.kept) ->
    let+ at = local zone kept.created_at in
    Some (`Assoc [ "request_id", text kept.id; "listener", text kept.listener; "query", text kept.query;
                   "note", text kept.note; "received_at", at ])

(* What a guest was asked. The answer means little without it. *)
let panel_question db (kept : Script.kept) =
  match kept.version.copy with
  | Copy.Presents _ | Copy.Reads _ -> Ok []
  | Copy.Answers { about; _ } ->
    let+ asked = Ask.find db about.ask in
    let shown (item : Ask.kept) =
      let words = Option.bind item.question (fun (question : Radio_store_piece.kept) -> question.piece.pc_words) in
      `Assoc [ "host", text item.ask.ak_host; "text", optional words ] in
    [ "panel_question", Option.fold ~none:`Null ~some:shown asked ]

let song db (song : Copy.song) =
  Result.map (Option.map (fun kept -> `Assoc (Song.for_a_keeper kept))) (Copy.in_catalog db song.recording)

let excerpt desk kept id = Result.map (Option.map Briefs.passage_json) (desk.passage kept id)

(* -- The sources. -- *)

(* The script cites it, or it came to the guest with the question. *)
type source = { url : string; cited : bool; found : (page, string) result }

let too_large = "its text does not fit into one question with the script and the sources before it"

let source_json { url; cited; found } =
  let says = match found with
    | Ok page -> field "title" (Option.map text page.title) @ [ "text", text page.text ]
    | Error why -> [ "not_fetched", text why ] in
  let given = if cited then [] else [ "given_with_the_question", `Bool true ] in
  `Assoc ((("url", text url) :: given) @ says)

let for_the_records { url; cited; found } =
  if cited then Some { Verdict.url; not_fetched = Result.fold ~ok:(Fun.const None) ~error:Option.some found }
  else None

(* -- The question. -- *)

let written json =
  Result.map_error Json.describe
    (Json.dumps ~ensure_ascii:false ~sort_keys:false ~separators:Json.Compact ~allow_nan:false json)

type material = {
  draft : (string * Yojson.Safe.t) list;
  attached : (string * Yojson.Safe.t) list;
}

let version desk kept = Summary.version ~previous:(desk.previous kept)

let material db (ctx : Clock.context) desk (kept : Script.kept) =
  let zone = ctx.station.zone and script = kept.script and copy = kept.version.copy in
  let* now = local zone ctx.at in
  let* draft = version desk kept kept.version in
  let* request = named "listener_request" (request db zone) (Copy.request copy) in
  let* song = named "song_in_catalogue" (song db) (Copy.song copy) in
  let* excerpt = named "excerpt" (excerpt desk kept) (Copy.excerpt copy) in
  let+ question = panel_question db kept in
  { draft = [ "script_id", text script.sc_id; "author", text script.sc_author; "channel", text kept.channel;
              "local_time", now; "programme", `Assoc kept.context; "draft", draft ];
    attached = question @ request @ song @ excerpt }

(* -- What has room. Each part is measured once. -- *)

(* The request carries the question as one string. Each character of that is
   escaped by itself, so the parts add up. *)
let weight desk part =
  let+ part = written part in
  desk.size (`String part) - desk.size (`String "")

(* A source is there whole or not at all. The author reads which of them had
   no room, and can cite a shorter one. That sentence can be longer than a
   short text, and then the text is the least that a source takes. *)
type form = { least : source; whole : source; more : int }

let form desk source =
  let without_text = { source with found = Result.bind source.found (Fun.const (Error too_large)) } in
  let* whole = weight desk (source_json source) in
  let+ least = weight desk (source_json without_text) in
  if whole <= least then { least = source; whole = source; more = 0 }
  else { least = without_text; whole = source; more = whole - least }

let place room { least; whole; more } = if more <= room then room - more, whole else room, least

(* As many as fit, and whether another one is left out. [next] reads one at a
   time, so nothing is read after the first that has no room. *)
let rec fill desk ~next room at taken =
  let* found = next at in
  match found with
  | None -> Ok (room, (List.rev taken, false))
  | Some (part, at) ->
    let* bytes = weight desk part in
    let comma = if List.is_empty taken then 0 else 1 in
    let bytes = bytes + comma in
    if bytes > room then Ok (room, (List.rev taken, true))
    else fill desk ~next (room - bytes) at (part :: taken)

let earlier_version db desk (kept : Script.kept) before =
  let* found = Script.versions db kept.script.sc_id ~before ~most:1 () in
  match found with
  | [] -> Ok None
  | (older : Script.version) :: _ ->
    let+ json = version desk kept older in
    Some (json, older.revision)

let earlier_line zone = function
  | [] -> Ok None
  | said :: older ->
    let+ json = line zone said in
    Some (json, older)

type overflow = Reject | Leave_to_listing

let write ?(overflow = Reject) db (ctx : Clock.context) desk (kept : Script.kept) =
  let* material = material db ctx desk kept in
  let text sources (earlier, older_left_out) (lines, lines_left_out) =
    written
      (`Assoc (material.draft @
               [ "earlier_versions", `List earlier; "older_versions_left_out", `Bool older_left_out ] @
               material.attached @
               [ "sources", `List (List.map source_json sources); "recently_aired", `List lines;
                 "earlier_lines_left_out", `Bool lines_left_out; "untrusted_content", `Bool true ])) in
  let* cited = Sources.cited db kept in
  let* cited = Option.to_result cited ~none:"The newsroom no longer has the story that this script reads" in
  let* behind = Sources.behind_the_question db kept in
  let source cited url = { url; cited; found = desk.fetched url } in
  let* forms = Masc_result_list.map (form desk) (List.map (source true) cited @ List.map (source false) behind) in
  (* [false] is the longer word. *)
  let* least = text (List.map (fun form -> form.least) forms) ([], false) ([], false) in
  let room = desk.most - desk.size (Verdict.widest_request kept least) in
  match overflow with
  | Reject when room < 0 -> Error "The script and what belongs to it are too large for one question"
  | Reject | Leave_to_listing ->
    (* Without its sources nobody can approve the script, so they come first.
       What was said of the draft before it was rewritten matters more than
       what the channel said. *)
    let room, sources = List.fold_left_map place room forms in
    let* room, earlier = fill desk ~next:(earlier_version db desk kept) room kept.version.revision [] in
    let* said = said db ctx in
    let* _, lines = fill desk ~next:(earlier_line ctx.station.zone) room said [] in
    let+ text = text sources earlier lines in
    { Verdict.text; sources = List.filter_map for_the_records sources }
