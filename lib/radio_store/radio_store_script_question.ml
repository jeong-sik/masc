module Ask = Radio_store_ask
module Briefs = Radio_store_briefs
module Clock = Radio_store_clock
module Copy = Radio_store_copy
module Date = Radio_store_date
module History = Radio_store_history
module Json = Addon_records.Json
module Pages = Radio_store_script_pages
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
  fits : Yojson.Safe.t -> bool;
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
  `Assoc [ "aired_at", at; "speaker", optional piece.pc_speaker; "text", optional piece.pc_words ]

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
  earlier : Yojson.Safe.t list;  (* The last version before the draft first. *)
  older : bool;  (* There are versions before these, too. *)
  attached : (string * Yojson.Safe.t) list;
}

let material db (ctx : Clock.context) desk (kept : Script.kept) =
  let zone = ctx.station.zone and script = kept.script and copy = kept.version.copy in
  let* now = local zone ctx.at in
  let* versions = Script.versions db script.sc_id ~most:Pages.history_size () in
  let oldest = List.fold_left (fun _ (v : Script.version) -> v.revision) script.sc_revision versions in
  let* versions = Masc_result_list.map (Summary.version ~previous:(desk.previous kept)) versions in
  let* request = named "listener_request" (request db zone) (Copy.request copy) in
  let* song = named "song_in_catalogue" (song db) (Copy.song copy) in
  let* excerpt = named "excerpt" (excerpt desk kept) (Copy.excerpt copy) in
  let* question = panel_question db kept in
  match versions with
  | [] -> Error "a script without a version has nothing to judge"
  | draft :: earlier ->
    Ok { draft = [ "script_id", text script.sc_id; "author", text script.sc_author; "channel", text kept.channel;
                   "local_time", now; "programme", `Assoc kept.context; "draft", draft ];
         earlier; older = oldest > 1; attached = question @ request @ song @ excerpt }

(* So many of them go along: [few] do and [many] do not. *)
let rec between fits few many =
  if many - few <= 1 then few
  else
    let half = (few + many) / 2 in
    if fits half then between fits half many else between fits few half

(* As many of [all] as fit. It is known to fit without any of them. *)
let most fits all = if fits all then all else between fits 0 all

(* Each source is there whole or not at all. The author reads which of them
   had no room, and can cite a shorter one. *)
let with_room fits sources =
  let without source = { source with found = Result.bind source.found (Fun.const (Error too_large)) } in
  let rec place placed = function
    | [] -> List.rev placed
    | source :: later ->
      let all_if_whole = List.rev_append placed (source :: List.map without later) in
      place ((if fits all_if_whole then source else without source) :: placed) later in
  place [] sources

type overflow = Reject | Leave_to_listing

let write ?(overflow = Reject) db (ctx : Clock.context) desk (kept : Script.kept) =
  let* material = material db ctx desk kept in
  let* said = said db ctx in
  let* said = Masc_result_list.map (line ctx.station.zone) said in
  let all_versions = List.length material.earlier and all_lines = List.length said in
  let text sources ~versions ~lines =
    written
      (`Assoc (material.draft @
               [ "earlier_versions", `List (List.take versions material.earlier);
                 "older_versions_left_out", `Bool (material.older || versions < all_versions) ] @
               material.attached @
               [ "sources", `List (List.map source_json sources);
                 "recently_aired", `List (List.take lines said);
                 "earlier_lines_left_out", `Bool (lines < all_lines); "untrusted_content", `Bool true ])) in
  let question sources text = { Verdict.text; sources = List.filter_map for_the_records sources } in
  let* cited = Sources.cited db kept in
  let* cited = Option.to_result cited ~none:"The newsroom no longer has the story that this script reads" in
  let* behind = Sources.behind_the_question db kept in
  let source cited url = { url; cited; found = desk.fetched url } in
  let sources = List.map (source true) cited @ List.map (source false) behind in
  let fits_one text = desk.fits (Verdict.widest_request kept text) in
  let* whole = text sources ~versions:all_versions ~lines:all_lines in
  if fits_one whole then Ok (question sources whole)
  else
    (* All of it could be written, so each part of it can. *)
    let fits sources versions lines =
      Result.fold ~ok:fits_one ~error:(Fun.const false) (text sources ~versions ~lines) in
    let alone sources = fits sources 0 0 in
    (* Without its sources nobody can approve the script, so the lines and the
       earlier versions make room. What was said of the draft before it was
       rewritten matters more than what the channel said. *)
    let sources = if alone sources then sources else with_room alone sources in
    if not (alone sources) then
      match overflow with
      | Reject -> Error "The script and what belongs to it are too large for one question"
      | Leave_to_listing -> Result.map (question sources) (text sources ~versions:0 ~lines:0)
    else
      let versions = most (fun versions -> fits sources versions 0) all_versions in
      let lines = most (fits sources versions) all_lines in
      Result.map (question sources) (text sources ~versions ~lines)
