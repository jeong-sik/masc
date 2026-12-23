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

let evidence_reference = Goal_event_row.measurement_evidence_reference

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

let measurements_cache : t list File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:16 ()

let decode_measurements_json json =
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

let load config =
  let primary = path config in
  let use_stat_cache =
    match config.Workspace_utils.backend, Workspace_utils.key_of_path config primary with
    | Workspace_utils.FileSystem _, Some _ -> true
    | Workspace_utils.Memory _, (Some _ | None)
    | Workspace_utils.FileSystem _, None -> false
  in
  match
    if use_stat_cache then
      File_version_cache.Strict.find_regular measurements_cache primary
    else None
  with
  | Some rows -> Ok rows
  | None ->
      let stamp =
        if use_stat_cache then
          File_version_cache.Strict.stamp_regular measurements_cache primary
        else None
      in
      let* primary_json =
        match read_optional config primary with
        | Error _ as err ->
            File_version_cache.Strict.forget measurements_cache primary;
            err
        | Ok _ as ok -> ok
      in
      match primary_json with
      | None ->
          File_version_cache.Strict.forget measurements_cache primary;
          let* mirror_json = read_optional config (mirror_path config) in
          (match mirror_json with
           | None -> Ok []
           | Some _ -> Error "goal_measurement: primary missing after initialization")
      | Some json ->
          (match decode_measurements_json json with
           | Error detail ->
               File_version_cache.Strict.forget measurements_cache primary;
               Error (Printf.sprintf "goal_measurement: %s did not decode: %s" primary detail)
           | Ok rows ->
               Option.iter
                 (fun stamp ->
                   File_version_cache.Strict.remember_regular measurements_cache primary stamp rows)
                 stamp;
               Ok rows)

let write config items =
  let primary = path config in
  File_version_cache.Strict.forget measurements_cache primary;
  let json =
    `Assoc
      [ "version", `Int 1
      ; "measurements", `List (List.map to_yojson items)
      ]
  in
  Fun.protect
    ~finally:(fun () -> File_version_cache.Strict.forget measurements_cache primary)
    (fun () ->
      let* committed = Workspace_utils.write_json_commit_result config primary json in
      (match committed.mirror_error with
       | None -> ()
       | Some detail ->
           Log.Misc.warn "goal_measurement: local mirror write failed after commit: %s" detail);
      (match Workspace_utils.write_json_result config (mirror_path config) json with
       | Ok () -> ()
       | Error detail ->
           Log.Misc.warn "goal_measurement: recovery mirror write failed: %s" detail);
      Ok ())

let remove_goal config ~goal_id =
  Workspace_utils.with_file_lock config (path config) (fun () ->
    let* previous = load config in
    let remaining =
      List.filter (fun row -> not (String.equal row.goal_id goal_id)) previous
    in
    if List.length remaining = List.length previous then Ok ()
    else write config remaining)


let is_measured (event : Goal_document.pending_event) =
  match event.kind with
  | Measured -> true
  | Created | Updated | Phase | Edited | Proof_reopened | Criterion_reviewed -> false

let has_pending (state : Goal_document.state) = List.exists is_measured state.pending_events

let of_pending (event : Goal_document.pending_event) =
  let* commit = Goal_event_row.commit_evidence event in
  match commit with
  | Supporting_row | Other_goal_write -> Error "expected a measured Goal event"
  | Measurement_write { criterion_revision; observed_value; evidence; by; recorded_at; _ } ->
      Ok { id=event.event_id; goal_id=event.goal_id; criterion_revision; observed_value;
           evidence; actor=Goal_event_row.caller_id by; recorded_at }

let without_goal rows goal_id =
  List.filter (fun row -> not (String.equal row.goal_id goal_id)) rows

let with_pending (state : Goal_document.state) rows =
  let live goal_id =
    List.exists (fun (goal : Goal_document.goal) -> String.equal goal.id goal_id) state.goals in
  let rec apply rows = function
    | [] -> Ok rows
    | (event : Goal_document.pending_event) :: rest ->
        match event.kind with
        | Measured ->
            let* item = of_pending event in
            let rows = without_goal rows item.goal_id in
            apply (if live item.goal_id then item :: rows else rows) rest
        | Created ->
            (* Recreating a deleted ID starts a different Goal. Its creation
               follows every pending measurement of the previous incarnation. *)
            apply (without_goal rows event.goal_id) rest
        | Updated | Phase | Edited | Proof_reopened | Criterion_reviewed -> apply rows rest
  in
  apply rows state.pending_events

let materialize config (state : Goal_document.state) =
  if has_pending state then
    Workspace_utils.with_file_lock config (path config) (fun () ->
      let* previous = load config in
      let* rows = with_pending state previous in
      if rows = previous then Ok () else write config rows)
  else Ok ()
