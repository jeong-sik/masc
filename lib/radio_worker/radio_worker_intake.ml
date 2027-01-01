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
module Verdict = Radio_store.Script_verdict

open Result.Syntax

type request = { id : string; revision : int; round : int }
type submission = First | Again

type reader = {
  sw : Eio.Switch.t;
  report : string -> unit;
  queued : (request, unit) Hashtbl.t;
  reading : Eio.Mutex.t;
}

let reader ~sw ~report =
  { sw; report; queued = Hashtbl.create 8; reading = Eio.Mutex.create () }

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

(* Registration belongs to the transaction that took the presenter's words.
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

let programme db ~station ~at (kept : Script.kept) =
  let* station = Radio_store.Channels.on_air db station in
  let channel (ch : Config.channel) = String.equal ch.id kept.channel in
  match List.find_opt channel station.channels with
  | None -> Ok None
  | Some ch ->
    let* ctx = Clock.inspect db station ch ~at in
    (* Registration selects the patch. No editor lines need to be reported
       to check the presenter's assignment to this programme. *)
    let* assigned = Programme.assigned db ctx ~outputs:[] ~reader:false kept.script.sc_author in
    if not assigned then Ok None
    else
      let+ current = Programme.of_context ctx in
      if String.equal current.id kept.script.sc_programme then Some ctx else None

let current db ~load ~now r =
  let* registered = pending db (Some r) in
  let* script = if List.is_empty registered then Ok None else Script.find db r.id in
  match script with
  | Some kept when Script.is_presenters kept ->
    let* next = submission db r kept in
    (match next with
     | None -> Ok None
     | Some how ->
       let* station, rights = load () in
       let+ context = programme db ~station ~at:(now ()) kept in
       Option.map (fun ctx -> kept, ctx, how, rights) context)
  | Some _ | None -> Ok None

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
  let initial = lazy (load ()) in
  let file r (original : Script.kept) source =
      Database.transaction db (fun writer ->
        let reading = Database.reading writer in
        let* after = current reading ~load ~now r in
        match after with
        | Some (kept, ctx, how, rights) when kept.script = original.script && kept.version = original.version ->
          let fetched url = match source with
            | Some (address, page) when String.equal address url -> page
            | Some _ | None -> Error "The cited address changed" in
          let desk = { Question.previous = Radio_store.Review_turns.previous reading;
                       passage = passage reading ctx ~rights:(Some rights); fetched;
                       fits = Questions.carries ~max_reply_bytes } in
          let* question = Question.write ~overflow:Question.Leave_to_listing reading ctx desk kept in
          let ask = match how with First -> Verdict.ask | Again -> Verdict.ask_again in
          let* asked = ask writer kept question ~at:ctx.at in
          if asked.round = r.round then Ok () else Error "The station asked about a different round"
        | Some _ | None -> Ok ()) in
  let inspect ~load r = Database.snapshot db (fun reading -> current reading ~load ~now r) in
  let read r original url =
    let page = match fetch url with
      | result -> result
      | exception ((Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn) -> raise exn
      | exception _ -> Error "The station could not read this source" in
    file r original (Some (url, page)) in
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
            | None -> Ok ()
            | Some (original, _, _, _) ->
              match Copy.source original.version.copy with
              | None -> Ok ()
              | Some url -> read r original url in
          Result.iter_error (fun why -> desk.report (explain r why)) (run ())));
      `Stop_daemon);
    Ok () in
  let one r =
    match reader with
    | Some desk when Hashtbl.mem desk.queued r -> Ok ()
    | Some _ | None ->
      let* before = inspect ~load:(fun () -> Lazy.force initial) r in
      match before with
      | None -> Ok ()
      | Some (original, _, _, _) ->
        match Copy.source original.version.copy, reader with
        | None, _ -> file r original None
        | Some _, Some desk -> schedule desk r
        | Some url, None -> read r original url in
  let prepare_one prior r =
    match one r with
    | Ok () -> prior
    | Error why ->
      (match prior with
       | Error _ -> prior
       | Ok () -> Error (explain r why)) in
  let result = List.fold_left prepare_one (Ok ()) requests in
  match reader with
  | Some desk when Hashtbl.length desk.queued <> 0 ->
    (* An error on one script must not strand another script's reader. *)
    Result.iter_error desk.report result;
    Ok Questions.Preparing
  | Some _ | None -> Result.map (fun () -> Questions.Ready) result
