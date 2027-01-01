open Json_decode_fields
open Wire_common
open Result.Syntax

type target = {
  declaration_id : string;
  ask_id : string;
  title : string;
  study : Wire_lane_addons.study;
}

type query =
  | Latest
  | Resolve of { declaration_id : string; ask_id : string }
  | Snapshot of target
type request = { generation : int; query : query }

type fraction = { n : int; d : int }
type measures = { score : fraction; participation : fraction; recovery : fraction }
type citation = { source_id : string; pin : string; quote : string }
type verdict = Correct | Incorrect | Skipped | Awaiting_judgment | Void
type expectation = Choices of string list | Rubric of string list | Withheld
type grading_problem =
  | Grade_failed of string | Grants_changed | Body_unavailable | Exceeds_frame
  | Host_wait of Wire_study_wait.reason

type study_note = { topic : string; summary : string }

type card = {
  item_id : string;
  observed_at : float;
  judgment_id : string option;
  topic : string;
  prompt : string;
  choices : string list;
  response : string list option;
  expected : expectation;
  verdict : verdict;
  grading_problem : grading_problem option;
  rationale : string option;
  explanation : string option;
  study_note : study_note option;
  sources : citation list;
}

type report = { round : card list; review : card list; measures : measures option }
type reply =
  | Latest_answer of target option
  | Recorded_awaiting_worker of { declaration_id : string; ask_id : string }
  | Results of report

type read =
  | Complete of reply
  | Pages of { target : target; summary : measures; cursor : Wire_study_pages.t; waits : Wire_study_wait.t }

let path = function
  | Latest -> Wire_lane_addons.lane_addon_asks_path ~include_resolved:true ()
  | Resolve { declaration_id; ask_id } ->
      "/api/v1/lane-addons/asks?declaration_id="
      ^ percent_encode declaration_id ^ "&ask_id=" ^ percent_encode ask_id
  | Snapshot target ->
      "/api/v1/lane-addons?instance_id="
      ^ percent_encode target.study.instance_id

let latest json =
  let* asks = Wire_lane_addons.decode_lane_addon_asks json in
  let newer held (row : Wire_lane_addons.lane_addon_ask_row) =
    let declaration_id = row.declaration_id and ask_id = row.ask_id in
    let consider answered_at reply = match held with
      | Some (at, _) when at >= answered_at -> held
      | Some _ | None -> Some (answered_at, reply) in
    match row.study, row.resolution with
    | Some (Wire_lane_addons.Serving study), Wire_approvals.Ask_answered { answered_at; _ } ->
        consider answered_at (Latest_answer (Some { declaration_id; ask_id; title = row.title; study }))
    | Some Waiting_for_worker, Wire_approvals.Ask_answered { answered_at; _ } ->
        consider answered_at (Recorded_awaiting_worker { declaration_id; ask_id })
    | (None | Some Study_disabled), Wire_approvals.Ask_answered _
    | (Some _ | None), (Wire_approvals.Ask_open | Wire_approvals.Ask_withdrawn _) ->
        held
  in
  Ok (Option.fold ~none:(Latest_answer None) ~some:snd (List.fold_left newer None asks))

let fraction fields name =
  let* value = required_object_field fields name in
  let* n = required_nonnegative_int_field value "n" in
  let* d = required_nonnegative_int_field value "d" in
  if n > d then Error ("invalid fraction in " ^ name) else Ok { n; d }

let measures fields =
  let* score = fraction fields "score" in
  let* participation = fraction fields "participation" in
  let* recovery = fraction fields "recovery" in
  Ok { score; participation; recovery }

let citation fields =
  let* source_id = required_nonblank_string fields "source_id" in
  let* pin = required_nonblank_string fields "pin" in
  let* quote = required_string_field fields "quote" in
  if String.trim quote = "" then Error "empty study citation"
  else Ok { source_id; pin; quote }

let verdict = function
  | "correct" -> Some Correct
  | "incorrect" -> Some Incorrect
  | "skipped" -> Some Skipped
  | "awaiting_judgment" -> Some Awaiting_judgment
  | "void" -> Some Void
  | _ -> None

let grading_problem waits fields =
  let* grading = optional_object_field fields "grading" in
  match grading with
  | None -> Ok None
  | Some status ->
      let* state = required_nonblank_string status "state" in
      match state with
      | "failed" ->
          let* kind = required_nonblank_string status "kind" in
          Ok (Some (Grade_failed kind))
      | "waiting" ->
          let* delivery = optional_object_field status "delivery" in
          (match delivery with
           | None -> Ok (Option.map (fun reason -> Host_wait reason) (Wire_study_wait.find waits status))
           | Some d ->
               let* problem = required_nonblank_string d "state" in
               match problem with
               | "grants_changed" -> Ok (Some Grants_changed)
               | "body_unavailable" -> Ok (Some Body_unavailable)
               | "exceeds_frame" -> Ok (Some Exceeds_frame)
               | _ -> Error ("unknown study delivery issue: " ^ problem))
      | _ -> Error ("unknown grading state: " ^ state)

let conflicts_with_key verdict (response : Wire_approvals.ask_response) ids =
  match verdict, response with
  | (Correct | Incorrect), Ask_chose selected ->
      let set = List.sort_uniq String.compare in
      let same = List.equal String.equal (set ids) (set selected) in
      same <> (verdict = Correct)
  | (Correct | Incorrect), (Ask_wrote _ | Ask_skipped)
  | (Skipped | Awaiting_judgment | Void), (Ask_chose _ | Ask_wrote _ | Ask_skipped) -> false

let study_note fields =
  let* note = optional_object_field fields "study_note" in
  match note with
  | None -> Ok None
  | Some note ->
      let* topic = required_string_field note "topic" in
      let* summary = required_string_field note "summary" in
      if String.trim topic = "" || String.trim summary = "" then Error "incomplete study note"
      else Ok (Some { topic; summary })

let card ~waits ~field ~row fields =
  let* observed_at = required_finite_float row "observed_at" in
  let* item_id = required_nonblank_string fields "item_id" in
  let* topic = required_nonblank_string fields "topic" in
  let* verdict = decode_enum ~field verdict fields in
  let waits = if verdict = Awaiting_judgment then waits else Wire_study_wait.empty in
  let* grading_problem = grading_problem waits fields in
  let* question = required_object_field fields "question" in
  (* An observation carries the author's question. Only the open Ask has
     the operator's input controls, including [free_text.allowed]. *)
  let* prompt = required_nonblank_string question "prompt" in
  let* items = required_list_field question "choices" in
  let* choices = decode_list "choices" Wire_approvals.decode_ask_choice items in
  let label id =
    match List.find_opt (fun (c : Wire_approvals.ask_choice) ->
        String.equal c.choice_id id) choices with
    | Some choice -> Ok choice.label
    | None -> Error ("unknown choice in study result: " ^ id)
  in
  let* response = required_object_field fields "response" in
  let* given = Wire_approvals.decode_ask_response response in
  let* response =
    match given with
    | Ask_chose ids -> Result.map Option.some (map_result label ids)
    | Ask_wrote text -> Ok (Some [ text ])
    | Ask_skipped -> Ok None
  in
  let* key = required_object_field fields "key" in
  let* kind = required_nonblank_string key "kind" in
  let* expected =
    match kind with
    | "choices" ->
        let* ids = required_string_list key "choice_ids" in
        let* labels = map_result label ids in
        if labels = [] then Error "missing study answer"
        else if conflicts_with_key verdict given ids then Ok Withheld
        else Ok (Choices labels)
    | "rubric" ->
        let* points = required_string_list key "points" in
        if points = [] then Error "missing study rubric" else Ok (Rubric points)
    | _ -> Error ("unknown study key: " ^ kind)
  in
  let expected = if verdict = Void then Withheld else expected in
  let* judgments = required_list_field fields "judgments" in
  let* judgment_id, rationale = match List.rev judgments with
    | [] -> Ok (None, None)
    | last :: _ ->
        let* id = required_nonblank_string last "request_id" in
        let* reason = required_nonblank_string last "rationale" in
        Ok (Some id, Some reason)
  in
  let* explanation, study_note = match expected with
    | Withheld -> Ok (None, None)
    | Choices _ | Rubric _ ->
        let* explanation = optional_nonblank_string fields "explanation" in
        let* note = study_note fields in
        Ok (explanation, note)
  in
  let* sources = required_list_field fields "sources" in
  let* sources = decode_list "sources" citation sources in
  let* () = match study_note, sources with
    | Some _, [] -> Error "missing study note citations"
    | Some _, _ :: _ | None, _ -> Ok () in
  let choices = List.map (fun (choice : Wire_approvals.ask_choice) -> choice.label) choices in
  Ok { item_id; observed_at; judgment_id; topic; prompt; choices; response; expected;
       verdict; grading_problem; rationale; explanation; study_note; sources }

(* A host snapshot includes other rounds and lanes. An addressed answer
   from the worker uses relative names and contains just this round plus
   the cumulative review and totals. *)
type source = Installation | Addressed

let split_rows source target rows =
  let lane name = match source with
    | Installation -> target.study.instance_id ^ "/" ^ name
    | Addressed -> name in
  let questions = lane target.study.questions_lane and review_lane = lane target.study.review_lane in
  let scores = lane target.study.measures_lane and sessions = lane target.study.sessions_lane in
  let identifier = match source with
    | Installation -> required_nonblank_string
    | Addressed -> required_nonempty_string_field in
  let coherent session round = match source with
    | Installation -> true
    | Addressed ->
        match session, round with
        | None, [] -> true
        | Some id, _ :: _ ->
            List.for_all (fun (_, fields) -> member "session_id" fields = `String id) round
        | None, _ :: _ | Some _, [] -> false in
  let rec read round review totals session = function
    | [] ->
        if coherent session round then Ok (List.rev round, List.rev review, totals)
        else Error "the study questions and session disagree"
    | row :: rest ->
        let* id = identifier row "lane_id" in
        let* fields = required_object_field row "fields" in
        if has_field fields "study_pages" && (source = Addressed || not (String.equal id scores)) then
          Error "unexpected study page reference"
        else if String.equal id questions then
          let* ask_id = identifier fields "ask_id" in
          if String.equal ask_id target.ask_id then read ((row, fields) :: round) review totals session rest
          else if source = Addressed then Error "the study page includes another question"
          else read round review totals session rest
        else if String.equal id review_lane then read round ((row, fields) :: review) totals session rest
        else if String.equal id scores then
          if Option.is_some totals then Error "the installation reported several totals"
          else read round review (Some fields) session rest
        else if source = Installation then read round review totals session rest
        else if not (String.equal id sessions) then Error "unexpected lane in the study pages"
        else if Option.is_some session then Error "multiple sessions in the study pages"
        else
          let* session_id = required_nonempty_string_field fields "session_id" in
          read round review totals (Some session_id) rest
  in
  read [] [] None None rows

let results ~waits round review measures =
  let cards waits field = map_result (fun (row, fields) -> card ~waits ~field ~row fields) in
  let* round = cards waits "verdict" round in
  let* review = cards Wire_study_wait.empty "latest" review in
  Ok (Results { round; review; measures })

let decode_pages target ~summary ~waits bytes =
  if not (String.is_valid_utf_8 bytes) then Error "invalid UTF-8 in the study record"
  else match Yojson.Safe.from_string bytes with
    | `List rows ->
        let* round, review, totals = split_rows Addressed target rows in
        let* fields = Option.to_result ~none:"the study record is missing its totals" totals in
        let* counts = measures fields in
        if counts <> summary then Error "the study totals differ from the published summary"
        else
          let waits = Wire_study_wait.for_questions waits ~lane:target.study.questions_lane rows in
          results ~waits round review (Some counts)
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
        Error "expected an array of study rows"
    | exception Yojson.Json_error _ -> Error "invalid JSON in the study record"

let complete = Result.map (fun reply -> Complete reply)

let snapshot target json =
  let* _, body = unwrap_v2_or_raw json in
  let* instances = required_list_field body "instances" in
  let* instance =
    match instances with
    | [ instance ] -> Ok instance
    | [] | _ :: _ :: _ -> Error "study requires exactly one installation"
  in
  let* presence = required_nonblank_string instance "runtime_presence" in
  let* stopping = required_bool_field instance "stopping" in
  let* instance_id = required_nonblank_string instance "instance_id" in
  let* configuration = required_object_field instance "configuration" in
  let* declaration_id = required_nonblank_string configuration "id" in
  let* () =
    if String.equal presence "live" && not stopping
       && String.equal instance_id target.study.instance_id
       && String.equal declaration_id target.declaration_id
    then Ok () else Error "the study installation has changed"
  in
  let* rows = required_list_field body "rows" in
  let* round, review, totals = split_rows Installation target rows in
  let waits = Wire_study_wait.snapshot ~declaration_id instance in
  let inline measures =
    let lane = instance_id ^ "/" ^ target.study.questions_lane in
    let waits = Wire_study_wait.for_questions waits ~lane rows in
    complete (results ~waits round review measures) in
  match totals with
  | None -> inline None
  | Some fields ->
      let* summary = measures fields in
      if has_field fields "study_pages" then
        let* marker = required_object_field fields "study_pages" in
        let* cursor = Wire_study_pages.start ~instance ~ask_id:target.ask_id marker in
        Ok (Pages { target; summary; cursor; waits })
      else inline (Some summary)

(* An addressed read returns no titles, question text or answers. Identify
   this sheet by the installation that the operator was answering. *)
let resolve ~declaration_id ~ask_id json =
  let* _, body = unwrap_v2_or_raw json in
  let* owner = required_nonblank_string body "declaration_id" in
  let* id = required_nonblank_string body "ask_id" in
  if not (String.equal declaration_id owner && String.equal ask_id id) then
    Error "the study receipt identifies a different installation or question"
  else
    let* resolution = optional_object_field body "resolution" in
    match resolution with
    | None -> Ok (Latest_answer None)
    | Some fields ->
        let* state = required_nonblank_string fields "state" in
        (match state with
         | "answered" ->
             let* study = Wire_lane_addons.decode_study_address body in
             (match study with
              | Some study -> Ok (Latest_answer (Some { declaration_id; ask_id; title = declaration_id; study }))
              | None -> Ok (Recorded_awaiting_worker { declaration_id; ask_id }))
         | "open" | "withdrawn" -> Ok (Latest_answer None)
         | other -> Error ("unknown installation question state " ^ other))

let decode query json =
  match query with
  | Latest -> complete (latest json)
  | Resolve { declaration_id; ask_id } -> complete (resolve ~declaration_id ~ask_id json)
  | Snapshot target -> snapshot target json
