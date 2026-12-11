open Result.Syntax

type t = {
  id : string;
  goal_id : string;
  criterion_revision : string;
  observed_value : string;
  evidence : string;
  actor : string;
  recorded_at : string;
}

type observation = (t option, string) result

type receipt = {
  measurement : t;
  changed_content : bool;
  goal_at_recording : Goal_store.goal;
}

type error =
  | Invalid_request of string
  | Conflict of string
  | Store_error of string

let error_to_string = function
  | Invalid_request detail | Conflict detail | Store_error detail -> detail

let fields label expected = function
  | `Assoc members as json ->
      let names = List.map fst members in
      if List.length names <> List.length expected
         || List.sort String.compare names <> List.sort String.compare expected
      then Error (label ^ ": unexpected, missing, or duplicate field")
      else Ok json
  | _ -> Error (label ^ ": expected object")

let text json name =
  match Json_util.assoc_member_opt name json with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | _ -> Error ("goal_measurement: missing or blank " ^ name)

(* Evidence the verification store can read: its reference classifier, plus
   the artifact path check its snapshotter applies (an [artifact:] path that
   is empty, absolute, or has [.]/[..]/empty segments snapshots as an invalid
   reference). Both are calls into Workspace_verification_store, not copies.
   A row is only built after this passes, when a request records it and when
   the store is read. *)
let evidence_reference value =
  let reference = String.trim value in
  let refused () =
    Error
      ("goal_measurement: evidence must be one of "
       ^ String.concat ", " Workspace_verification_store.resolvable_reference_forms)
  in
  match Workspace_verification_store.classify_evidence_reference reference with
  | Workspace_verification_store.Artifact_reference path ->
      if Workspace_verification_store.valid_producer_relative_path path
      then Ok reference
      else refused ()
  | Workspace_verification_store.Note_reference _
  | Workspace_verification_store.Collaboration_reference _ -> Ok reference
  | Workspace_verification_store.Unresolvable_reference -> refused ()

let decode json =
  let* json =
    fields "goal_measurement"
      [ "id"; "goal_id"; "criterion_revision"; "observed_value";
        "evidence"; "actor"; "recorded_at" ] json
  in
  let* id = text json "id" in
  let* goal_id = text json "goal_id" in
  let* criterion_revision = text json "criterion_revision" in
  let* observed_value = text json "observed_value" in
  let* evidence = Result.bind (text json "evidence") evidence_reference in
  let* actor = text json "actor" in
  let* recorded_at = text json "recorded_at" in
  Ok { id; goal_id; criterion_revision; observed_value; evidence; actor; recorded_at }

let to_yojson item =
  `Assoc
    [ "id", `String item.id
    ; "goal_id", `String item.goal_id
    ; "criterion_revision", `String item.criterion_revision
    ; "observed_value", `String item.observed_value
    ; "evidence", `String item.evidence
    ; "actor", `String item.actor
    ; "recorded_at", `String item.recorded_at
    ]

let receipt_fields receipt =
  [ "measurement_status", `String "reported_only"
  ; "measurement", to_yojson receipt.measurement
  ; "goal_at_recording", Goal_store.goal_to_yojson receipt.goal_at_recording
  ; "completion_effect", `String "unchanged"
  ]

let filename = "goal_measurements.json"

let path config =
  Filename.concat (Workspace_utils.masc_dir config) filename

let mirror_path config = path config ^ Common.recovery_mirror_suffix

let read_optional config file =
  match Workspace_utils.key_of_path config file with
  | None -> Error "goal_measurement: store path is outside workspace"
  | Some key ->
      (match Workspace_utils.backend_get config ~key with
       | Error error ->
           Error ("goal_measurement: store read failed: " ^ Backend_types.show_error error)
       | Ok None -> Ok None
       | Ok (Some bytes) ->
           (try Ok (Some (Yojson.Safe.from_string bytes))
            with Yojson.Json_error detail ->
              Error ("goal_measurement: invalid JSON: " ^ detail)))

let load config =
  let primary = path config in
  let* primary_json = read_optional config primary in
  match primary_json with
  | None ->
      let* mirror_json = read_optional config (mirror_path config) in
      (match mirror_json with
       | None -> Ok []
       | Some _ -> Error "goal_measurement: primary missing after initialization")
  | Some json ->
    let* json = fields "goal_measurements" [ "version"; "measurements" ] json in
    let* () =
      match Json_util.assoc_member_opt "version" json with
      | Some (`Int 1) -> Ok ()
      | _ -> Error "goal_measurement: unsupported store version"
    in
    match Json_util.assoc_member_opt "measurements" json with
    | Some (`List items) ->
        let rec loop acc = function
          | [] -> Ok (List.rev acc)
          | item :: rest ->
              let* decoded = decode item in
              loop (decoded :: acc) rest
        in
        loop [] items
    | _ -> Error "goal_measurement: measurements must be a list"

let latest rows (goal : Goal_store.goal) =
  List.find_opt
    (fun row ->
       String.equal row.goal_id goal.id
       && String.equal row.criterion_revision goal.criterion_revision)
    rows

let latest_for_goal records (goal : Goal_store.goal) : observation =
  Result.map (fun rows -> latest rows goal) records

let observation_to_yojson (observation : observation) =
  match observation with
  | Error reason ->
      `Assoc [ "state", `String "unavailable"; "reason", `String reason ]
  | Ok measurement ->
      (match measurement with
       | None -> `Assoc [ "state", `String "not_recorded" ]
       | Some row ->
           `Assoc [ "state", `String "reported"
                  ; "record", to_yojson row ])

let observation_of_yojson json : (observation, string) result =
  let label = "goal_measurement observation" in
  let* observation = match Json_util.assoc_member_opt "state" json with
  | Some (`String "not_recorded") ->
      let* _ = fields label [ "state" ] json in
      Ok (Ok None)
  | Some (`String "reported") ->
      let* json = fields label [ "state"; "record" ] json in
      (match Json_util.assoc_member_opt "record" json with
       | Some record ->
           let* row = decode record in
           Ok (Ok (Some row))
       | None -> Error (label ^ ": missing record"))
  | Some (`String "unavailable") ->
      let* json = fields label [ "state"; "reason" ] json in
      (match Json_util.assoc_member_opt "reason" json with
       | Some (`String reason) -> Ok (Error reason)
       | Some _ | None -> Error (label ^ ": reason must be a string"))
  | Some _ | None -> Error (label ^ ": unknown state") in
  (* A stored row decodes with its evidence trimmed, so only the round trip
     shows that these were the exact bytes the observation writes. *)
  if Yojson.Safe.equal (observation_to_yojson observation) json then Ok observation
  else Error (label ^ ": not the exact projection of its observation")

let projection records goal =
  observation_to_yojson (latest_for_goal records goal)

let write config items =
  let json =
    `Assoc
      [ "version", `Int 1
      ; "measurements", `List (List.map to_yojson items)
      ]
  in
  let* committed = Workspace_utils.write_json_commit_result config (path config) json in
  Goal_store.projection_source_changed config;
  (match committed.mirror_error with
   | None -> ()
   | Some detail ->
       Log.Misc.warn "goal_measurement: local mirror write failed after commit: %s" detail);
  (match Workspace_utils.write_json_result config (mirror_path config) json with
   | Ok () -> ()
   | Error detail ->
       Log.Misc.warn "goal_measurement: recovery mirror write failed: %s" detail);
  Ok ()

let remove_goal config ~goal_id =
  Workspace_utils.with_file_lock config (path config) (fun () ->
    let* previous = load config in
    let remaining =
      List.filter (fun row -> not (String.equal row.goal_id goal_id)) previous
    in
    if List.length remaining = List.length previous then Ok ()
    else write config remaining)

let content_revision (item : t) =
  Goal_event_row.measurement_content_revision ~goal_id:item.goal_id ~criterion_revision:item.criterion_revision
    ~observed_value:item.observed_value ~evidence:item.evidence

let record ?observe_commit config ~goal_id ~criterion_revision ~observed_value ~evidence ~actor =
  let blank value = String.trim value = "" in
  let actor_name = match actor with
    | Goal_event_row.Person name | Keeper name | Service name -> name in
  if blank goal_id || blank criterion_revision || blank observed_value
     || blank evidence || blank actor_name
  then Error (Invalid_request "goal_measurement: all fields are required")
  else
    match evidence_reference evidence with
    | Error detail -> Error (Invalid_request detail)
    | Ok evidence ->
    (* The Goal phase is not consulted. An observation never moves the phase,
       so recording one on a Completed or Dropped Goal changes no lifecycle
       truth: it says the metric was seen again after the Goal closed, and a
       Reopen (Completed/Dropped -> Executing, same criterion revision) shows
       that latest value instead of an older one.

       The latest value is written first; the same Goal write then queues
       the measured row, so the ledger keeps every observation in commit
       order. A crash between the two keeps the value without its row
       (stages RFC section 7.11). *)
    let effects _goal = function
      | Ok ((item : t), _changed_content) ->
          [ Goal_event_row.Measured
              { measurement_id = item.id
              ; criterion_revision = item.criterion_revision
              ; observed_value = item.observed_value
              ; evidence = item.evidence
              ; by = actor
              ; recorded_at = item.recorded_at
              } ]
      | Error (_ : error) -> []
    in
    let on_primary_commit goal_at_recording = function
      | Ok (measurement, changed_content) ->
          Option.iter (fun notify -> notify { measurement; changed_content; goal_at_recording }) observe_commit
      | Error (_ : error) -> () in
    match
      Goal_store.transact_goal ~effects ~on_primary_commit config ~goal_id (fun goal ->
        if not (String.equal goal.criterion_revision criterion_revision) then
          Ok (goal, Error (Conflict "goal_measurement: success criterion changed"))
        else
              Workspace_utils.with_file_lock config (path config) (fun () ->
                let recorded =
                  let* previous = load config in
                  let item =
                    { id = Random_id.hex ~bytes:16
                    ; goal_id
                    ; criterion_revision
                    ; observed_value
                    ; evidence
                    ; actor = actor_name
                    ; recorded_at = Masc_domain.now_iso ()
                    }
                  in
                  (* The product reads one current observation per Goal. A
                     replacement also removes records for retired criterion
                     revisions, keeping this snapshot bounded by Goal count. *)
                  let remaining =
                    List.filter (fun row -> not (String.equal row.goal_id goal_id)) previous
                  in
                  let changed_content = match List.find_opt (fun row -> String.equal row.goal_id goal_id) previous with
                    | None -> true
                    | Some prior -> not (String.equal (content_revision prior) (content_revision item)) in
                  let* () = write config (item :: remaining) in
                  Ok (item, changed_content)
                in
                Ok (goal, Result.map_error (fun detail -> Store_error detail) recorded)))
    with
    | Ok (goal_at_recording, Ok (measurement, changed_content)) ->
        (* The recording call moves the row to the ledger; the maintenance
           pass retries a move that failed. *)
        (match Goal_store.flush_pending_events config with
         | Ok () -> ()
         | Error detail ->
             Log.Misc.warn "goal_measurement: measured row retained for retry goal_id=%s detail=%s"
               goal_id detail);
        Ok { measurement; changed_content; goal_at_recording }
    | Ok (_, Error error) -> Error error
    | Error (Goal_store.Goal_not_found _) ->
        Error (Invalid_request "goal_measurement: Goal not found")
    | Error ((Goal_store.Store_unavailable _ | Goal_store.Goal_identity_ambiguous _) as error) ->
        Error (Store_error (Goal_store.write_error_to_string error))
    | Error ((Goal_store.Rejected _ | Goal_store.Persist_failed _) as error) ->
        (* The callback never refuses, so these come from the Goal write
           after it: the observation is stored and its measured row is not. *)
        Error
          (Store_error
             ("goal_measurement: the observation was stored without its measured row: "
              ^ Goal_store.write_error_to_string error))

let record_json ?observe_commit config ~actor json =
  let decode =
    let* json =
    fields "goal_measurement.request"
      [ "goal_id"; "criterion_revision"; "observed_value"; "evidence" ] json
    in
    let* goal_id = text json "goal_id" in
    let* criterion_revision = text json "criterion_revision" in
    let* observed_value = text json "observed_value" in
    let* evidence = text json "evidence" in
    Ok (goal_id, criterion_revision, observed_value, evidence)
  in
  match decode with
  | Error detail -> Error (Invalid_request detail)
  | Ok (goal_id, criterion_revision, observed_value, evidence) ->
      record ?observe_commit config ~goal_id ~criterion_revision ~observed_value ~evidence ~actor
