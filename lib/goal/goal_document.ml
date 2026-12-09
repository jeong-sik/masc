(* Canonical Goal documents; source classification and publication stay in the store. *)

open Result.Syntax

(* A Goal's priority orders the list, [min_priority] first. A value outside
   the range is refused where it is read and where it is written: nothing
   moves it to the nearest bound, which would show a row nobody wrote. *)
let min_priority = 1
let max_priority = 5
let priority_in_range priority = priority >= min_priority && priority <= max_priority

type goal = {
  id : string;
  criterion_revision : string;
  title : string;
  measure : Goal_measure.t;
  procedure : string;
  due_date : string option;
  priority : int;
  phase : Goal_phase.t;
  last_review_note : string option;
  last_review_at : string option;
  created_at : string;
  updated_at : string;
}

type criterion = Criterion of {
  revision : string;
  title : string;
  measure : Goal_measure.t;
  procedure : string;
}

let criterion_of_goal (goal : goal) =
  Criterion { revision = goal.criterion_revision; title = goal.title;
              measure = goal.measure; procedure = goal.procedure }

let criterion_equal (Criterion left) (Criterion right) =
  String.equal left.revision right.revision
  && String.equal left.title right.title
  && Goal_measure.equal left.measure right.measure
  && String.equal left.procedure right.procedure

let criterion_to_yojson (Criterion c) =
  `Assoc [ "revision", `String c.revision; "title", `String c.title;
           "measure", Goal_measure.to_yojson c.measure;
           "procedure", `String c.procedure ]

let criterion_of_yojson = function
  | `Assoc fields as json ->
      let expected = [ "revision"; "title"; "measure"; "procedure" ] in
      if List.length fields <> List.length expected
         || List.sort String.compare (List.map fst fields)
            <> List.sort String.compare expected then
        Error "criterion: expected exactly revision, title, measure and procedure"
      else
        (match Json_util.assoc_member_opt "revision" json,
               Json_util.assoc_member_opt "title" json,
               Json_util.assoc_member_opt "measure" json,
               Json_util.assoc_member_opt "procedure" json with
         | Some (`String revision), Some (`String title), Some measure_json,
           Some (`String procedure)
           when String.trim revision <> "" && String.trim procedure <> "" ->
             let* measure =
               Result.map_error (fun reason -> "criterion: " ^ reason)
                 (Goal_measure.of_yojson measure_json)
             in
             Ok (Criterion { revision; title; measure; procedure })
         | _ ->
           Error "criterion: revision, title and procedure must be strings; \
                  revision and procedure must not be blank")
  | _ -> Error "criterion: expected object"

type actor_kind =
  | Actor_human
  | Actor_keeper
  | Actor_verification

let actor_kind_to_string = function
  | Actor_human -> "human"
  | Actor_keeper -> "keeper"
  | Actor_verification -> "verification"

let actor_kind_of_string = function
  | "human" -> Ok Actor_human
  | "keeper" -> Ok Actor_keeper
  | "verification" -> Ok Actor_verification
  | other -> Error (Printf.sprintf "unknown goal actor_kind %S" other)

type phase_cause =
  | Cause_criterion_edit
  | Cause_request_complete
  | Cause_proof_proven
  | Cause_proof_refuted
  | Cause_confirm_completion
  | Cause_drop
  | Cause_reopen
  | Cause_pause
  | Cause_resume
  | Cause_block
  | Cause_unblock

let phase_cause_of_action = function
  | Goal_phase.Request_complete -> Cause_request_complete
  | Goal_phase.Drop -> Cause_drop
  | Goal_phase.Reopen -> Cause_reopen
  | Goal_phase.Pause -> Cause_pause
  | Goal_phase.Resume -> Cause_resume
  | Goal_phase.Block -> Cause_block
  | Goal_phase.Unblock -> Cause_unblock
  | Goal_phase.Record_proof_proven -> Cause_proof_proven
  | Goal_phase.Record_proof_refuted -> Cause_proof_refuted
  | Goal_phase.Confirm_completion -> Cause_confirm_completion

let phase_cause_to_string = function
  | Cause_criterion_edit -> "criterion_edit"
  | Cause_request_complete -> "request_complete"
  | Cause_proof_proven -> "proof_proven"
  | Cause_proof_refuted -> "proof_refuted"
  | Cause_confirm_completion -> "confirm_completion"
  | Cause_drop -> "drop"
  | Cause_reopen -> "reopen"
  | Cause_pause -> "pause"
  | Cause_resume -> "resume"
  | Cause_block -> "block"
  | Cause_unblock -> "unblock"

let phase_cause_of_string = function
  | "criterion_edit" -> Ok Cause_criterion_edit
  | "request_complete" -> Ok Cause_request_complete
  | "proof_proven" -> Ok Cause_proof_proven
  | "proof_refuted" -> Ok Cause_proof_refuted
  | "confirm_completion" -> Ok Cause_confirm_completion
  | "drop" -> Ok Cause_drop
  | "reopen" -> Ok Cause_reopen
  | "pause" -> Ok Cause_pause
  | "resume" -> Ok Cause_resume
  | "block" -> Ok Cause_block
  | "unblock" -> Ok Cause_unblock
  | other -> Error (Printf.sprintf "unknown goal phase cause %S" other)

let phase_event_fields ~(previous : goal) ~(goal : goal) ~actor ~actor_kind ~cause =
  [ "phase", `String (Goal_phase.to_string goal.phase)
  ; "resume_phase", Goal_phase.resume_phase_to_yojson goal.phase
  ; "previous_phase", `String (Goal_phase.to_string previous.phase)
  ; "previous_resume_phase", Goal_phase.resume_phase_to_yojson previous.phase
  ; "criterion_revision", `String goal.criterion_revision
  ; "actor", `String actor
  ; "actor_kind", `String (actor_kind_to_string actor_kind)
  ; "cause", `String (phase_cause_to_string cause)
  ]

type event_kind =
  | Created
  | Updated
  | Phase
  | Edited
  | Proof_reopened
  | Criterion_reviewed
  | Measured

type pending_event = {
  event_id : string;
  goal_id : string;
  store_revision : int;
  recorded_at : string;
  kind : event_kind;
  payload : Yojson.Safe.t;
}

let event_kind_to_string = function
  | Created -> "goal_created" | Updated -> "goal_updated"
  | Phase -> "goal_phase" | Edited -> "goal_edited"
  | Proof_reopened -> "goal_proof_reopened"
  | Criterion_reviewed -> "goal_criterion_reviewed"
  | Measured -> "measured"

let pending_event_to_yojson event =
  `Assoc [ "event_id", `String event.event_id;
           "goal_id", `String event.goal_id;
           "store_revision", `Int event.store_revision;
           "ts", `String event.recorded_at;
           "event_type", `String (event_kind_to_string event.kind);
           "payload", event.payload ]

type state = {
  version : int;
  updated_at : string;
  goals : goal list;
  pending_events : pending_event list;
}

let goal_to_yojson (goal : goal) =
  `Assoc
    ([
      ("id", `String goal.id);
      ("criterion_revision", `String goal.criterion_revision);
      ("title", `String goal.title);
      ("measure", Goal_measure.to_yojson goal.measure);
      ("procedure", `String goal.procedure);
      ("due_date", Json_util.string_opt_to_json goal.due_date);
      ("priority", `Int goal.priority);
      ("phase", `String (Goal_phase.to_string goal.phase));
      ("last_review_note", Json_util.string_opt_to_json goal.last_review_note);
      ("last_review_at", Json_util.string_opt_to_json goal.last_review_at);
      ("created_at", `String goal.created_at);
      ("updated_at", `String goal.updated_at);
    ] @ match Goal_phase.resume_phase goal.phase with
        | None -> []
        | Some target -> ["resume_phase", `String (Goal_phase.to_string target)])

let state_to_yojson (state : state) =
  `Assoc
    [
      ("version", `Int state.version);
      ("updated_at", `String state.updated_at);
      ("goals", `List (List.map goal_to_yojson state.goals));
      ("pending_events", `List (List.map pending_event_to_yojson state.pending_events));
    ]

(* {1 Decoder}

   A rejection names the member or containing location this decoder refused.
   The store carries it in [Schema_rejected] without parsing a sentence. *)

type schema_rejection = { field : string; detail : string }

(* JSONPath spelling of the document root, also used when a root member name
   cannot be safely displayed as a location. *)
let document_root_field = "$"

let rejected ~field detail : ('a, schema_rejection) result =
  Error { field; detail }

(* Avoid invisible, control or ambiguous non-ASCII bytes in the wire location.
   The quoted original remains in [detail] and the file is left unchanged. *)
let rejected_member ~fallback_location ~field detail =
  let displayable = String.length field > 0 && String.for_all (fun c -> c >= '!' && c <= '~') field in
  rejected ~field:(if displayable then field else fallback_location) detail

(* Association lists preserve repeated JSON member names. Do not choose one:
   a subsequent write would otherwise discard the declarations not decoded. *)
let reject_duplicate_members ~fallback_location fields =
  let module String_set = Set.Make (String) in
  let rec visit seen = function
    | [] -> Ok ()
    | (field, _) :: rest ->
        if String_set.mem field seen then
          rejected_member ~fallback_location ~field (Printf.sprintf "duplicate JSON member %S" field)
        else visit (String_set.add field seen) rest
  in
  visit String_set.empty fields

let accepted_goal_fields =
  [ "id"
  ; "criterion_revision"
  ; "title"
  ; "measure"
  ; "procedure"
  ; "due_date"
  ; "priority"
  ; "phase"
  ; "resume_phase"
  ; "last_review_note"
  ; "last_review_at"
  ; "created_at"
  ; "updated_at"
  ]

let goal_of_yojson : Yojson.Safe.t -> (goal, schema_rejection) result = function
  | `Assoc fields as json ->
      let* () = reject_duplicate_members ~fallback_location:"goals" fields in
      let unknown_field =
        List.find_map
          (fun (field, _) ->
            if List.mem field accepted_goal_fields then None else Some field)
          fields
      in
      let id_opt = Json_util.assoc_member_opt "id" json in
      let title_opt = Json_util.assoc_member_opt "title" json in
      (match unknown_field, id_opt, title_opt with
      | Some field, _, _ ->
          rejected_member ~fallback_location:"goals" ~field
            (Printf.sprintf "unknown Goal field %S is not accepted" field)
      | None, Some (`String id), Some (`String title) ->
          let* criterion_revision =
            match List.filter (fun (key, _) -> String.equal key "criterion_revision") fields with
            | [ _, `String revision ] when String.trim revision <> "" -> Ok revision
            | _ ->
                rejected ~field:"criterion_revision"
                  (Printf.sprintf
                     "goal %S: criterion_revision must be a non-blank string" id)
          in
          (* Phase is required: a row without [phase] is a decode error, not
             a silent Active default. The silent default caused main red
             #23901 once. *)
          let* phase =
            match Json_util.assoc_member_opt "phase" json with
            | None | Some `Null ->
                rejected ~field:"phase"
                  (Printf.sprintf "goal %S has no phase field" id)
            | Some _ ->
                (match Goal_phase.of_fields json with
                 | Ok phase -> Ok phase
                 | Error detail ->
                     rejected ~field:"phase"
                       (Printf.sprintf "goal %S: %s" id detail))
          in
          let* created_at =
            match Json_util.assoc_member_opt "created_at" json with
            | Some (`String value) -> Ok value
            | _ ->
                rejected ~field:"created_at"
                  (Printf.sprintf "goal %S: created_at missing" id)
          in
          let* updated_at =
            match Json_util.assoc_member_opt "updated_at" json with
            | Some (`String value) -> Ok value
            | _ ->
                rejected ~field:"updated_at"
                  (Printf.sprintf "goal %S: updated_at missing" id)
          in
          (* Required with the same force as phase (#23901): a missing or
             non-int priority resurfacing as a silent 3 hides a corrupt row
             behind a plausible value. Live stores measured zero such rows
             (2026-09-02, 79 goals). *)
          let* priority =
            match Json_util.assoc_member_opt "priority" json with
            | Some (`Int value) when priority_in_range value -> Ok value
            | _ ->
                rejected ~field:"priority"
                  (Printf.sprintf "goal %S: priority must be an int %d-%d" id
                     min_priority max_priority)
          in
          (* RFC a-goal-states-its-measure-as-a-typed-value §6: a row without
             a typed [measure] is refused; no reader converts it. *)
          let* measure =
            match Json_util.assoc_member_opt "measure" json with
            | Some measure_json ->
                (match Goal_measure.of_yojson measure_json with
                 | Ok measure -> Ok measure
                 | Error detail ->
                     rejected ~field:"measure"
                       (Printf.sprintf "goal %S: %s" id detail))
            | None ->
                rejected ~field:"measure"
                  (Printf.sprintf "goal %S has no measure" id)
          in
          let* procedure =
            match Json_util.assoc_member_opt "procedure" json with
            | Some (`String value) when String.trim value <> "" -> Ok value
            | _ ->
                rejected ~field:"procedure"
                  (Printf.sprintf "goal %S: procedure must be a non-blank string" id)
          in
          Ok
            {
              id;
              criterion_revision;
              title;
              measure;
              procedure;
              due_date = Json_util.get_string json "due_date";
              priority;
              phase;
              last_review_note = Json_util.get_string json "last_review_note";
              last_review_at = Json_util.get_string json "last_review_at";
              created_at;
              updated_at;
            }
      | None, Some (`String id), _ ->
          rejected ~field:"title"
            (Printf.sprintf "goal %S: title must be a string" id)
      | None, _, _ -> rejected ~field:"id" "goal id must be a string")
  | other_json ->
      rejected ~field:"goals"
        ("goal row is not an object: " ^ Yojson.Safe.to_string other_json)

let pending_event_of_yojson = function
  | `Assoc fields as json ->
      let expected = [ "event_id"; "goal_id"; "store_revision"; "ts"; "event_type"; "payload" ] in
      if List.sort String.compare (List.map fst fields) <> List.sort String.compare expected then
        rejected ~field:"pending_events" "unexpected pending event fields"
      else
        let* kind = match Json_util.get_string json "event_type" with
          | Some "goal_created" -> Ok Created | Some "goal_updated" -> Ok Updated
          | Some "goal_phase" -> Ok Phase | Some "goal_edited" -> Ok Edited
          | Some "goal_proof_reopened" -> Ok Proof_reopened
          | Some "goal_criterion_reviewed" -> Ok Criterion_reviewed
          | Some "measured" -> Ok Measured
          | _ -> rejected ~field:"pending_events" "unknown pending event kind" in
        (match Json_util.get_string json "event_id", Json_util.get_string json "goal_id",
               Json_util.get_int json "store_revision", Json_util.get_string json "ts",
               Json_util.assoc_member_opt "payload" json with
         | Some event_id, Some goal_id, Some store_revision, Some recorded_at, Some (`Assoc _ as payload)
           when event_id <> "" && goal_id <> "" && store_revision > 0 ->
             Ok { event_id; goal_id; store_revision; recorded_at; kind; payload }
         | _ -> rejected ~field:"pending_events" "malformed pending event")
  | _ -> rejected ~field:"pending_events" "pending event must be an object"

let state_of_yojson : Yojson.Safe.t -> (state, schema_rejection) result = function
  | `Assoc fields as json ->
      let* () = reject_duplicate_members ~fallback_location:document_root_field fields in
      let* version =
        match Json_util.assoc_member_opt "version" json with
        | Some (`Int version) -> Ok version
        | _ -> rejected ~field:"version" "version must be an int"
      in
      let* updated_at =
        match Json_util.assoc_member_opt "updated_at" json with
        | Some (`String updated_at) -> Ok updated_at
        | _ -> rejected ~field:"updated_at" "updated_at must be a string"
      in
      let* rows =
        match Json_util.assoc_member_opt "goals" json with
        | Some (`List rows) -> Ok rows
        | _ -> rejected ~field:"goals" "goals must be a list"
      in
      let rec collect acc = function
        | [] -> Ok (List.rev acc)
        | row :: rest ->
            let* goal = goal_of_yojson row in
            collect (goal :: acc) rest
      in
      let* goals = collect [] rows in
      let* pending_events =
        let module String_set = Set.Make (String) in
        let rec collect_events seen acc = function
          | [] -> Ok (List.rev acc)
          | row :: rest ->
              let* event = pending_event_of_yojson row in
              if String_set.mem event.event_id seen then
                rejected ~field:"pending_events" "duplicate pending event_id"
              else
                collect_events
                  (String_set.add event.event_id seen)
                  (event :: acc)
                  rest in
        match Json_util.assoc_member_opt "pending_events" json with
        | None -> Ok []
        | Some (`List rows) -> collect_events String_set.empty [] rows
        | Some _ -> rejected ~field:"pending_events" "pending_events must be a list" in
      Ok { version; updated_at; goals; pending_events }
  | json ->
      rejected ~field:document_root_field
        ("state is not an object: " ^ Yojson.Safe.to_string json)

let schema_rejection_to_string { field; detail } =
  Printf.sprintf "%s (location %S)" detail field

let validate_state_json json =
  match state_of_yojson json with
  | Ok _ -> Ok ()
  | Error rejection -> Error (schema_rejection_to_string rejection)
