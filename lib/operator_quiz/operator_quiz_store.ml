module Event = Operator_quiz_event
module Session = Operator_quiz_session
module Bodies = Operator_quiz_bodies
module Grading = Operator_quiz_grading
module Blobs = Addon_records.Blobs
module Json = Addon_records.Json
module Pages = Addon_records.Pages
module Read = Addon_records.Read
module Read_result = Addon_records.Read_result
module Request = Addon_records.Request
module Source = Addon_records.Source
open Operator_quiz_parts

module Verified = Map.Make (String)

type t = {
  log : Operator_quiz_log.t;
  pages : Blobs.t;
  requests : Blobs.t;
  prompts : Bodies.prompts;
  fits : Yojson.Safe.t -> bool;
  reads : Pages.t;
  writes : Addon_records.Writes.t option;
  folded : (Event.t list * Session.t list) ref;
  verified : string Verified.t ref;
}

type error = Addon_records.Errors.t

open Result.Syntax

let create ~state ~prompts ~fits =
  let pages = Operator_quiz_log.blobs state Operator_quiz_log.Pages in
  { log = Operator_quiz_log.create state; pages; requests = Operator_quiz_log.blobs state Operator_quiz_log.Requests;
    prompts; fits; reads = Pages.create pages; writes = None; folded = ref ([], []); verified = ref Verified.empty }

let with_writes writes store = { store with writes = Some writes }
let log_path store = Operator_quiz_log.path store.log
let fits store = store.fits
let events store = Operator_quiz_log.read store.log
let append store events = Operator_quiz_log.append ?writes:store.writes store.log events

let confirm store = Operator_quiz_log.confirm ?writes:store.writes store.log

let snapshot store =
  let* events = events store in
  let previous, sessions = !(store.folded) in
  (* The log retains its immutable list until it decodes new data.
     Equal lengths alone do not identify a recovered history. *)
  if previous == events then Ok (events, sessions)
  else
    let* sessions = Session.fold events in
    store.verified := Verified.empty;
    store.folded := (events, sessions);
    Ok (events, sessions)

let sessions store = Result.map snd (snapshot store)

let digest value =
  match Json.digest value with
  | Ok digest -> Ok digest
  | Error problem -> Error (`Log_error ("a body that cannot be kept: " ^ Json.describe problem))

let keep store body blobs =
  let* key = digest body in
  let* () = Blobs.write ?writes:store.writes blobs key body in
  Ok key

let keep_page store entry = keep store entry store.pages

type retained = {
  request_id : string;
  output : Exact_output.t;
  key : string;
  encoded : Blobs.encoded;
  fingerprint : string;
  checked : string Verified.t ref;
}

let load_request store request_id output key =
  let* encoded = Blobs.load store.requests key in
  Ok { request_id; output; key; encoded;
       fingerprint = Blobs.fingerprint encoded; checked = store.verified }

let load_grade store (requested : Event.Grade_requested.t) =
  load_request store requested.request_id Exact_output.Grade requested.digest

let identity retained =
  retained.key, retained.request_id, retained.fingerprint

let verified_body retained =
  let* body = Blobs.decode retained.encoded in
  let matches = match body with
    | `Assoc fields ->
      List.assoc_opt "kind" fields = Some (`String "exact_output")
      && List.assoc_opt "request_id" fields = Some (`String retained.request_id)
      && List.assoc_opt "output" fields = Some (`String (Exact_output.to_string retained.output))
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> false in
  let mismatch () = Error (`Log_error ("retained body does not match request " ^ retained.request_id)) in
  if not matches then mismatch ()
  else
    (* Keep at most one fingerprint per key in this log revision. Every
       lookup still reads the file and checks its logical request identity.
       Only a verified byte-for-byte repeat can skip canonical encoding. *)
    match Verified.find_opt retained.key !(retained.checked) with
    | Some fingerprint when String.equal retained.fingerprint fingerprint -> Ok body
    | Some _ | None ->
      let* () = Blobs.verify retained.encoded body in
      retained.checked := Verified.add retained.key retained.fingerprint !(retained.checked);
      Ok body

let read_author store (requested : Event.Exact_requested.t) =
  match requested.output with
  | Exact_output.Author ->
    let* retained = load_request store requested.request_id requested.output requested.digest in
    verified_body retained
  | Exact_output.Grade ->
    Error (`Log_error ("expected an author request for " ^ requested.request_id))

let references (session : Session.t) =
  List.map (fun (read : Event.Material_read.t) -> read.request_id, read.digest) session.material

let reads store (session : Session.t) =
  Pages.recorded store.reads (references session) session.grants

(* Select record reads only after deriving the route from verified bytes.
   A file result is never interpreted to choose another session's cursor. *)
let cursor_reads store (session : Session.t) =
  Pages.recorded ~kinds:Read.cursor_reads store.reads (references session) session.grants

let others (session : Session.t) sessions =
  List.filter (fun (other : Session.t) -> not (String.equal other.session_id session.session_id)) sessions

(* What the author is told of and what a question may ask again are this one
   list, so an item whose question is still open is in neither. *)
let authorized_history scopes sessions =
  let answered = List.filter (fun session -> Option.is_some (Session.answer session)) sessions in
  let* items = Grading.items answered in
  (* An item's prompt can combine facts from the author's whole input.
     Keep all its evidence in the score history, but never teach from it
     again if one of the contributing sessions has lost permission. *)
  let module Blocked = Set.Make (String) in
  let blocked = List.fold_left (fun blocked (session : Session.t) ->
      let allowed = Study.covers scopes session.study in
      List.fold_left (fun acc (posed : Event.Posed.t) ->
          if allowed && Option.is_none (Session.unheard_dispute session posed.question_id) then acc
          else Blocked.add posed.item_id acc) blocked session.posed) Blocked.empty answered in
  let items = List.filter (fun (item : Grading.item) ->
      Option.fold ~none:false ~some:Grading.is_graded (Grading.latest item)
      && not (Blocked.mem item.item_id blocked)) items in
  let asks (other : Session.t) (item : Grading.item) =
    List.exists (fun (posed : Event.Posed.t) -> String.equal posed.item_id item.item_id) other.posed in
  Ok (Quiz_course_laws.free_to_ask (fun (other : Session.t) -> other.state) asks sessions items)

let history (session : Session.t) sessions =
  match session.study with
  | Some study -> authorized_history study.scopes (others session sessions)
  | None -> Ok []

let rec before session_id = function
  | [] -> []
  | (session : Session.t) :: rest ->
    if String.equal session.session_id session_id then [] else session :: before session_id rest

let next_read_id (session : Session.t) =
  Printf.sprintf "%s-read-%d" session.session_id (List.length session.material)

let starts_at (session : Session.t) =
  match session.study with
  | Some { mode = Study.Read { initial_window_hours = Some hours; _ }; _ } ->
    max 0. (session.opened_at -. (Float.of_int hours *. 3600.))
  | Some { mode = Study.Read { initial_window_hours = None; _ } | Study.Review _; _ }
  | None -> session.opened_at

let next_read store (session : Session.t) sessions =
  (* A session reached asked when it posed questions, even if the host later
     refused its ask, so the start of a session never moves. Material of a
     session that failed before asking is read again. *)
  let earlier = before session.session_id sessions in
  let start (grant : Addon_records.Grant.t) =
    let same_source (other : Session.t) = match session.study, other.study with
      | Some study, Some { mode = Study.Read _; scopes; _ } ->
        (match List.assoc_opt grant.source_id study.scopes with
         | Some scope -> List.assoc_opt grant.source_id scopes = Some scope
         | None -> false)
      | Some _, (Some { mode = Study.Review _; _ } | None) | None, _ -> false in
    let matching = List.filter same_source earlier in
    let previous = List.map (fun (prior : Session.t) ->
        prior.posed <> [], fun () -> cursor_reads store prior) matching in
    let* after = Read.last_cursor grant previous in
    match after with
    | Some cursor -> Ok (Request.After (Some cursor))
    | None ->
      (* Until a reader establishes a cursor the operator can widen an
         empty window. Retrying later never drops unread earlier records. *)
      let earliest = List.fold_left (fun start prior -> min start (starts_at prior))
          (starts_at session) matching in
      Ok (Request.Since earliest) in
  let* reads = reads store session in
  Read.next_read ~request_id:(next_read_id session)
    session.grants reads ~start

let notes_body store session ~history ~scope records =
  Bodies.notes_body ~prompt:store.prompts.notes session ~history ~scope records

module Files = Set.Make (struct
  type t = string * string
  let compare (source, path) (other, name) =
    let order = String.compare source other in
    if order = 0 then String.compare path name else order
end)

(* Visit the retained reads backwards. Select the request before loading
   its material: a missing or binary last version has no text, and must
   still exclude the earlier version. Chunked reads have one request. *)
let select_read versions seen (read : Read.t) =
  match versions, read.request with
  | Study.Last_read, Request.Read_file { source_id; path; _ } ->
    let key = source_id, path in
    if Files.mem key seen then None else Some (Files.add key seen)
  | All_versions, Read_file _
  | (All_versions | Last_read), (Read_records _ | Read_result _) -> Some seen

let material store (session : Session.t) ~history =
  let* reads = reads store session in
  let scope =
    if List.for_all Grading.open_debt history then History_scope.All else History_scope.Open_debt_only in
  let versions = match session.study with
    | Some study -> study.file_versions
    | None -> Study.All_versions in
  let rec go seen count out checked = function
    | [] -> Ok out
    | read :: older ->
      match select_read versions seen read with
      | None -> go seen count out checked older
      | Some seen ->
        let* page = Pages.material store.reads read session.grants in
        let out = page @ out and count = count + List.length page in
        if count > 0 && count >= 2 * checked then
          (* Another page can still fit after omitting mastered items. *)
          let* request = notes_body store session ~history ~scope out in
          if store.fits request.body then go seen count out count older else Ok out
        else go seen count out checked older in
  go Files.empty 0 [] 0 (List.rev reads)

let keep_author store (session : Session.t) ~scope (request : Bodies.author_request) =
  let request_id = Bodies.author_request_id session in
  let* digest = keep store request.body store.requests in
  let session_id = session.session_id in
  Ok (Quiz_course_laws.The_request
        (Event.Exact_requested { session_id; request_id; output = Exact_output.Author; digest; phase = Some request.phase },
         [ Event.Author_context_recorded { session_id; request_id; history_scope = scope } ]))

let request_notes store (session : Session.t) ~history ~scope ~on_empty records =
  let request_id = Bodies.author_request_id session in
  let failed reason = Ok (Quiz_course_laws.The_reason
      (Event.Session_failed { session_id = session.session_id; reason })) in
  let rec go scope records =
    match Quiz_course_laws.when_all_is_read records (Quiz_course_laws.told Grading.open_debt scope history) with
    | Nothing_to_ask -> failed on_empty
    | Ask_for_questions ->
      let* request = notes_body store session ~history ~scope records in
      if store.fits request.body then keep_author store session ~scope request
      else
        match Quiz_course_laws.after_a_refusal Grading.open_debt history scope records with
        | Some (scope, newer) -> go scope newer
        | None -> failed (Failure.Author_request_exceeds_frame { request_id }) in
  go scope records

let rec request_questions store (session : Session.t) ~scope notes =
  let failed reason = Ok (Quiz_course_laws.The_reason
      (Event.Session_failed { session_id = session.session_id; reason })) in
  match notes with
  | [] -> failed Failure.No_note_passed
  | _ :: _ ->
    let* request = Bodies.questions_body ~prompt:store.prompts.author session ~scope notes in
    if store.fits request.body then keep_author store session ~scope request
    else match Quiz_course_laws.smaller notes with
      | Some fewer -> request_questions store session ~scope fewer
      | None -> failed (Failure.Author_request_exceeds_frame { request_id = Bodies.author_request_id session })

let request_grade store session (posed : Event.Posed.t) response ~dispute =
  let* body = Bodies.grade_body ~prompt:store.prompts.grade session posed response ~dispute in
  let* key = keep store body store.requests in
  let request_id = Bodies.grade_request_id session posed in
  let requested = { Event.Grade_requested.ask_id = posed.ask_id; question_id = posed.question_id; request_id;
                    digest = key } in
  match Quiz_grade_laws.once_asked (store.fits body) with
  | It_waits -> Ok [ Event.Grading (Event.Grade_requested requested) ]
  | It_failed ->
    Ok [ Event.Grading (Event.Grade_requested requested);
         Event.Grading (Event.Grade_failed { ask_id = posed.ask_id; question_id = posed.question_id; request_id;
                                             kind = Grade_failure.Request_exceeds_frame; detail = None }) ]

let texts_from reads_of store sessions (sources : Source.t list) =
  let cited sha256 = List.exists (fun (source : Source.t) -> String.equal source.sha256 sha256) sources in
  let read_digest read = match Read.answer read with
    | Some (Read_result.Page { sha256; _ } | Read_result.File { sha256 }) -> Some sha256
    | Some (Read_result.Refused _) | None -> None in
  (* Newest first, so the record read last answers, as Python's dict kept
     the last assignment. *)
  let* found = Masc_result_list.map (fun (session : Session.t) ->
      let* reads, material = reads_of store session in
      let* pages = Masc_result_list.map (fun read ->
          match read_digest read with
          | Some sha256 when cited sha256 -> material read
          | Some _ | None -> Ok []) reads in
      Ok (List.concat pages)) sessions in
  let newest_first = List.rev (List.concat found) in
  Ok (List.filter_map (fun source -> List.find_opt (fun record -> Bodies.same_record record source) newest_first) sources)

let record_texts store sessions sources =
  let reads_of store (session : Session.t) =
    let* reads = reads store session in
    Ok (reads, fun read -> Pages.material store.reads read session.grants) in
  texts_from reads_of store sessions sources

(* One page that is gone fails every read of its session. Then the pages are
   taken one by one, without those that fail: a missing page, and the pieces
   of a result that is no longer whole. *)
let readable_record_texts store sessions sources =
  let reads_of store (session : Session.t) =
    let reads = match reads store session with
      | Ok reads -> reads
      | Error _ ->
        let take (pages, reads) page =
          let more = pages @ [ page ] in
          match Pages.recorded store.reads more session.grants with
          | Ok reads -> (more, reads)
          | Error _ -> (pages, reads) in
        snd (List.fold_left take ([], []) (references session)) in
    Ok (reads, fun read -> Ok (Result.value ~default:[] (Pages.material store.reads read session.grants))) in
  texts_from reads_of store sessions sources
