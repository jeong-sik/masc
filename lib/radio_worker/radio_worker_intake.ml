module Ask = Radio_store.Ask
module Clock = Radio_store.Clock
module Config = Radio_station.Config
module Copy = Radio_store.Copy
module Database = Radio_store.Database
module Db = Addon_database
module Excerpt = Radio_store.Excerpt
module Laws = Radio_scripts_laws
module Programme = Radio_store.Script_programme
module Question = Radio_store.Script_question
module Questions = Radio_worker_questions
module Script = Radio_store.Script
module Shows = Radio_store.Shows
module Sources = Radio_store.Script_sources
module Verdict = Radio_store.Script_verdict

open Result.Syntax

type request = { id : string; revision : int; round : int }
type submission = First | Again
(* Each address that the script cites, and what the station found there. *)
type readings = (string * (Question.page, string) result) list
type filing = Filed | No_longer_current | Cannot_prepare of string
type attempt = Initial | Retry

type reader = {
  sw : Eio.Switch.t;
  report : string -> unit;
  queued : (request, unit) Hashtbl.t;
  unfiled : (request, readings) Hashtbl.t;
  reading : Eio.Mutex.t;
}

let reader ~sw ~report =
  let unfiled = Hashtbl.create 8 in
  Eio.Switch.on_release sw (fun () -> Hashtbl.clear unfiled);
  { sw; report; queued = Hashtbl.create 8; unfiled; reading = Eio.Mutex.create () }

let explain r why =
  Printf.sprintf "Script %s revision %d round %d: %s" r.id r.revision r.round why

let settings ~station () =
  let* path = Option.to_result station ~none:"The station needs its settings for this question" in
  let+ station = Config.load path in
  let rights = match Excerpt.rights ~file:(Filename.concat (Filename.dirname path) "report-sources.json") with
    | Ok rights -> rights
    | Error _ ->
      prerr_endline "Radio cannot read report-sources.json. No excerpts are authorized.";
      Excerpt.none in
  station, rights

(* Registration belongs to the transaction that took the author's words.
   A script in review, even one without an editor invitation, is no request. *)
let pending db only =
  let scope, values = match only with
    | None -> "", []
    | Some r ->
      " AND p.script_id = ? AND p.revision = ? AND p.round = ?",
      [ Db.text r.id; Db.number r.revision; Db.number r.round ] in
  Database.rows db
    ("SELECT p.script_id, p.revision, p.round FROM radio_script_patch_requests p \
      JOIN radio_scripts s USING(script_id, revision) JOIN radio_script_versions v USING(script_id, revision) \
      WHERE v.review_event_id IS NULL AND v.decision IS NULL AND s.state IN ('in_review', 'changes_requested') \
      AND NOT EXISTS (SELECT 1 FROM radio_script_verdicts q WHERE q.script_id = p.script_id \
                      AND q.revision = p.revision AND q.round = p.round)" ^ scope ^ " ORDER BY s.rowid, p.round")
    values (fun row ->
      let* id = Db.text_at row 0 in
      let* revision = Db.number_at row 1 in
      let+ round = Db.number_at row 2 in
      { id; revision; round })

(* The recording desk orders the readings. The patch may answer the
   second script while it still considers the first. *)
let submission db r (kept : Script.kept) =
  let+ rounds = Verdict.of_script db r.id ~revision:r.revision in
  match rounds with
  | [] -> if r.round = 1 && Laws.awaits_ruling kept.script then Some First else None
  | { round; outcome = Some (Verdict.Unjudged _, _); _ } :: _ ->
    if r.round = round + 1 && Laws.unjudged kept.script then Some Again else None
  | { outcome = None | Some ((Verdict.Ruled _ | Verdict.Dropped), _); _ } :: _ -> None

(* In whose programme the words are heard. A guest answers in the programme of
   the presenter who asked. *)
type place = { host : string; desk : bool; ask : string option }

let place db (kept : Script.kept) =
  let author = kept.script.sc_author in
  match kept.version.copy with
  | Copy.Presents _ -> Ok (Some { host = author; desk = false; ask = None })
  | Copy.Reads _ -> Ok (Some { host = author; desk = true; ask = None })
  | Copy.Answers { about; _ } ->
    let+ asked = Ask.find db about.ask in
    Option.bind asked (fun (item : Ask.kept) ->
      let its_own = Option.equal String.equal item.review (Some kept.script.sc_id) in
      if its_own && String.equal item.ask.ak_guest author then
        Some { host = item.ask.ak_host; desk = false; ask = Some about.ask }
      else None)

let programme db ~station ~at (kept : Script.kept) =
  let* station = Radio_store.Channels.on_air db station in
  let channel (ch : Config.channel) = String.equal ch.id kept.channel in
  let* place = place db kept in
  match List.find_opt channel station.channels, place with
  | None, _ | Some _, None -> Ok None
  | Some ch, Some { host; desk; ask } ->
    let* ctx = Clock.inspect db station ch ~at in
    (* Registration selects the patch. No editor lines need to be reported
       to check who is assigned to this programme. *)
    let* assigned = Programme.assigned db ctx ~outputs:[] ~reader:desk host in
    if not assigned then Ok None
    else
      let* current = Programme.of_context ctx in
      let+ current = match ask with
        | None -> Ok current
        | Some ask -> Programme.reply current ~ask in
      if String.equal current.id kept.script.sc_programme then Some ctx else None

type candidate = {
  kept : Script.kept;
  ctx : Clock.context;
  how : submission;
  rights : Excerpt.rights;
  urls : string list;
}

let current db ~load ~now r =
  let* registered = pending db (Some r) in
  let* script = if List.is_empty registered then Ok None else Script.find db r.id in
  match script with
  | Some kept ->
    let* next = submission db r kept in
    (match next with
     | None -> Ok None
     | Some how ->
       let* station, rights = load () in
       let* context = programme db ~station ~at:(now ()) kept in
       let* cited = Sources.cited db kept in
       let+ behind = Sources.behind_the_question db kept in
       match context, cited with
       | Some ctx, Some cited -> Some { kept; ctx; how; rights; urls = cited @ behind }
       | None, _ | Some _, None -> None)
  | None -> Ok None

let cited db (ctx : Clock.context) ~rights (kept : Script.kept) id =
  let* show = Shows.prepared db ctx.station ctx.place ~current:true ~host:kept.script.sc_author in
  match show with
  | None -> Ok None
  | Some prepared -> Shows.cited prepared ~rights id

let passage db ctx ~rights kept id =
  let* found = cited db ctx ~rights kept id in
  match found with
  | Some _ -> Ok found
  | None -> Error "The cited excerpt is no longer available for this programme"

let may_send db ~load ~now (asked : Verdict.asked) =
  Database.snapshot db (fun reading ->
    let* found = Script.find reading asked.script in
    match found with
    | Some kept when kept.script.sc_revision = asked.revision && Laws.awaits_ruling kept.script ->
      (match Copy.excerpt kept.version.copy with
       | None -> Ok true
       | Some id ->
         let* station, rights = load () in
         let* context = programme reading ~station ~at:(now ()) kept in
         match context with
         | None -> Ok false
         | Some ctx -> Result.map Option.is_some (cited reading ctx ~rights:(Some rights) kept id))
    | Some _ | None -> Ok false)

let prepare ?reader db ~load ~now ~max_reply_bytes ~fetch =
  let* requests = pending db None in
  Option.iter (fun desk ->
    if Hashtbl.length desk.unfiled > 0 then (
      let pending = Hashtbl.of_seq (Seq.map (fun r -> r, ()) (List.to_seq requests)) in
      Hashtbl.filter_map_inplace (fun r page -> if Hashtbl.mem pending r then Some page else None) desk.unfiled))
    reader;
  let initial = lazy (load ()) in
  let file r (original : Script.kept) readings =
    let build reading =
      let* after = current reading ~load ~now r in
      match after with
      | Some { kept; ctx; how; rights; urls = _ }
        when kept.script = original.script && kept.version = original.version ->
        let fetched url = Option.value (List.assoc_opt url readings) ~default:(Error "The cited address changed") in
        let desk = { Question.previous = Radio_store.Review_turns.previous reading;
                     passage = passage reading ctx ~rights:(Some rights); fetched;
                     size = Questions.size; most = Questions.room ~max_reply_bytes } in
        let+ question = Question.write ~overflow:Question.Leave_to_listing reading ctx desk kept in
        Some (kept, how, question, ctx.at)
      | Some _ | None -> Ok None in
    Database.transaction db (fun writer ->
      (* No write precedes this match. A missing permission is not a failed insert. *)
      match build (Database.reading writer) with
      | Error why -> Ok (Cannot_prepare why)
      | Ok None -> Ok No_longer_current
      | Ok (Some (kept, how, question, at)) ->
        let ask = match how with First -> Verdict.ask | Again -> Verdict.ask_again in
        let* asked = ask writer kept question ~at in
        if asked.round = r.round then Ok Filed else Error "The station asked about a different round") in
  let inspect ~load r =
    Database.snapshot db (fun reading ->
      let* candidate = current reading ~load ~now r in
      match candidate with
      | None -> Ok None
      | Some { kept; ctx; rights; urls; how = _ } ->
        match urls, Copy.excerpt kept.version.copy with
        | _ :: _, Some id ->
          (* Check before scheduling and again when the reader takes
             its turn. Filing still checks the grant after the HTTP read. *)
          let+ _ = passage reading ctx ~rights:(Some rights) kept id in
          candidate
        | [], _ | _ :: _, None -> Ok candidate) in
  let read url =
    let page = match fetch url with
      | result -> result
      | exception ((Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn) -> raise exn
      | exception _ -> Error "The station could not read this source" in
    url, page in
  let forget r = Option.iter (fun desk -> Hashtbl.remove desk.unfiled r) reader in
  let store r original attempt readings =
    match file r original readings with
    | Ok (Filed | No_longer_current) -> forget r; Ok Questions.Ready
    | Ok (Cannot_prepare why) -> forget r; Error why
    | Error why ->
      match reader with
      | None -> Error why
      | Some desk ->
        (* Keep the pages, never the draft or an earlier grant. Even a
           question without a URL needs a first maintenance pass. *)
        Hashtbl.replace desk.unfiled r readings;
        let issue = explain r why in
        desk.report issue;
        match attempt with
        | Initial -> Ok Questions.Preparing
        | Retry -> Ok (Questions.Retrying_write issue) in
  let schedule desk r =
    (* Keep the former single network reader. It owns neither the host pipe
       nor a transaction. A script can change while it waits for its turn. *)
    Hashtbl.add desk.queued r ();
    Eio.Fiber.fork_daemon ~sw:desk.sw (fun () ->
      Fun.protect ~finally:(fun () -> Hashtbl.remove desk.queued r) (fun () ->
        Eio.Fiber.yield ();
        Eio.Mutex.use_rw ~protect:false desk.reading (fun () ->
          let run () =
            let* before = inspect ~load r in
            match before with
            | None -> Ok Questions.Ready
            | Some { kept = original; urls; _ } ->
              match urls with
              | [] -> Ok Questions.Ready
              | _ :: _ ->
                (* At once. The next script waits for the slowest page alone. *)
                store r original Initial (Eio.Fiber.List.map read urls) in
          Result.iter_error (fun why -> desk.report (explain r why)) (run ())));
      `Stop_daemon);
    Ok Questions.Preparing in
  let one r =
    match reader with
    | Some desk when Hashtbl.mem desk.queued r -> Ok Questions.Preparing
    | Some _ | None ->
      let* before = inspect ~load:(fun () -> Lazy.force initial) r in
      match before with
      | None -> forget r; Ok Questions.Ready
      | Some { kept = original; urls; _ } ->
        let retained = Option.bind reader (fun desk -> Hashtbl.find_opt desk.unfiled r) in
        match retained with
        | Some readings when List.equal String.equal (List.map fst readings) urls ->
          store r original Retry readings
        | Some _ | None ->
          match urls, reader with
          | _ :: _, Some desk -> forget r; schedule desk r
          | [], _ | _ :: _, None -> store r original Initial (List.map read urls) in
  let prepare_one ((progress, other) as prior) r =
    match one r with
    | Ok Questions.Ready -> prior
    | Ok Preparing -> Questions.Preparing, other
    | Ok (Retrying_write _ as retry) ->
      (* A new write or read must first ask the host for maintenance. *)
      (match progress with Questions.Preparing -> prior | Ready | Retrying_write _ -> retry, other)
    | Error why -> progress, Some (explain r why) in
  match List.fold_left prepare_one (Questions.Ready, None) requests with
  | Questions.Ready, Some why -> Error why
  | Questions.Ready, None -> Ok Questions.Ready
  | ((Questions.Preparing | Retrying_write _) as progress), other ->
    Option.iter (fun desk -> Option.iter desk.report other) reader;
    Ok progress
