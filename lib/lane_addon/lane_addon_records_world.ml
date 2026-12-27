open Result.Syntax
module Ids = Map.Make (String)
module Reports = Published_artifact_store

type audience = Shared | Private | Both
type source = Artifacts of audience | Tasks | Goals | World_memory
type start = From_beginning | After of string | Since of float
type error = Invalid_cursor | Unreadable of string

(* Task releases can restore a much older timestamp. A report and its
   revision can be written in the same second. Compare with what was
   actually read rather than treating a wall clock as a sequence number. *)
type mark = Revision of int | Snapshot of string
type retained = { hash : string; entries : mark Ids.t }
type previous = { received : retained; base : retained option }
type position = { scope : Yojson.Safe.t; seen : mark Ids.t; previous : previous option }
type reading = {
  initial : position;
  items : (position * (Yojson.Safe.t, string) result) Seq.t;
}

let scope source_id source =
  let kind = match source with
    | Artifacts Shared -> "artifacts/shared"
    | Artifacts Private -> "artifacts/private"
    | Artifacts Both -> "artifacts/both"
    | Tasks -> "tasks"
    | Goals -> "goals"
    | World_memory -> "world_memory" in
  `List [`String source_id; `String kind]

let encode = function Revision n -> `Int n | Snapshot hash -> `String hash
let full entries = `Assoc (List.map (fun (id, mark) -> id, encode mark) (Ids.bindings entries))
let bytes json = String.length (Yojson.Safe.to_string json)

(* Each change set names a full map directly. Never follow a chain of
   pages to resume a long-running reader. A growing collection can make
   the changes as large as the base before they reach the current size. *)
let keep ~store { scope; seen; previous } =
  let save = Lane_addon_store.keep_record_cursor store ~scope in
  match previous with
  | Some { received; _ } when Ids.equal ( = ) seen received.entries -> Ok received.hash
  | None | Some { base = None; _ } -> save (full seen)
  | Some { base = Some base; _ } ->
    let difference _ before after =
      if before = after then None else Some (Option.fold ~none:`Null ~some:encode after) in
    let changes = Ids.merge difference base.entries seen in
    if Ids.is_empty changes then Ok base.hash
    else
      let delta = `List [`String base.hash; `Assoc (Ids.bindings changes)] in
      let size = bytes delta and current = full seen in
      if size < bytes current && size < bytes (full base.entries) then save delta
      else save current

let decode_entries decode fields =
  let item acc (id, value) =
    let* seen = acc in
    if id = "" || String.trim id <> id || Ids.mem id seen then Error "invalid record cursor identity"
    else
      let* mark = decode id value in
      Ok (Ids.add id mark seen) in
  List.fold_left item (Ok Ids.empty) fields

let decode_mark source id value =
  match source, value with
  | Artifacts _, `Int n when n > 0 && Published_artifact.valid_id id -> Ok (Revision n)
  | (Tasks | Goals | World_memory), `String hash when String_util.is_lowercase_sha256_hex hash -> Ok (Snapshot hash)
  | (Artifacts _ | Tasks | Goals | World_memory), _ -> Error "invalid record cursor position"

let restore_full source = function
  | `Assoc fields -> decode_entries (decode_mark source) fields
  | _ -> Error "invalid record cursor"

let restore ~store ~source ~scope hash saved =
  let received entries base = Ok { received = { hash; entries }; base } in
  match source, saved with
  | (Tasks | Goals | World_memory), `List [`String base_hash; `Assoc (_ :: _ as fields)] ->
    (* The worker's cursor authorizes neither an arbitrary blob nor a
       full map from another grant. Verify both links under this scope. *)
    let* stored = Lane_addon_store.read_record_cursor store ~scope base_hash in
    let* entries = match stored with
      | None -> Error "record cursor base is unavailable"
      | Some full -> restore_full source full in
    let decode id value =
      match value with
      | `Null when Ids.mem id entries -> Ok None
      | value ->
        let* mark = decode_mark source id value in
        if Ids.find_opt id entries = Some mark then Error "unchanged record in cursor changes"
        else Ok (Some mark) in
    let* changes = decode_entries decode fields in
    let apply id change values = Ids.update id (fun _ -> change) values in
    received (Ids.fold apply changes entries) (Some { hash = base_hash; entries })
  | (Tasks | Goals | World_memory | Artifacts _), full ->
    let* entries = restore_full source full in
    let base = match source with
      | Tasks | Goals | World_memory -> Some { hash; entries }
      | Artifacts _ -> None in
    received entries base

let storage result = Result.map_error (fun detail -> Unreadable detail) result

let resume ~store ~source ~scope = function
  | From_beginning -> Ok (None, { scope; seen = Ids.empty; previous = None })
  | Since at ->
    let first = match source with
      | World_memory -> at
      | Artifacts _ | Tasks | Goals -> Float.floor at in
    Ok (Some first, { scope; seen = Ids.empty; previous = None })
  | After hash ->
    let* saved = storage (Lane_addon_store.read_record_cursor store ~scope hash) in
    (match saved with
     | None -> Error Invalid_cursor
     | Some json ->
       let* previous = storage (restore ~store ~source ~scope hash json) in
       Ok (None, { scope; seen = previous.received.entries; previous = Some previous }))

type item = {
  id : string;
  mark : mark;
  at : float;
  load : unit -> (Yojson.Safe.t, string) result;
}

let timestamp text =
  Time_codec.parse_rfc3339 text
  |> Result.map_error (fun Time_codec.Invalid_rfc3339 -> "invalid record timestamp")

let earlier since at = match since with None -> false | Some first -> at < first

let snapshot ~kind ~id ~author ~updated_at ~title ~body =
  let* at = timestamp updated_at in
  let record = `Assoc [
    "kind", `String kind; "id", `String id; "author", Json_encode.string_opt author;
    "updated_at", `String updated_at; "title", `String title; "body", `String body ] in
  let mark = Snapshot (Agent_core_sha256.hex (Yojson.Safe.to_string record)) in
  Ok { id; mark; at; load = (fun () -> Ok record) }

let task (row : Masc_domain.task) =
  let actor, outcome = match row.task_status with
    | Done { assignee; notes; _ } -> Some ("completed_by: " ^ assignee), notes
    | Cancelled { cancelled_by; reason; _ } -> Some ("cancelled_by: " ^ cancelled_by), reason
    | Claimed { assignee; _ } | InProgress { assignee; _ } | AwaitingVerification { assignee; _ } ->
      Some ("assignee: " ^ assignee), None
    | Todo -> None, None in
  let body = String.concat "\n"
      ([ "status: " ^ Types_core.task_status_to_string row.task_status; "priority: " ^ string_of_int row.priority ]
       @ Option.to_list actor @ [ row.description ]
       @ Option.to_list outcome) in
  snapshot ~kind:"task" ~id:row.id ~author:row.created_by
    ~updated_at:(Types_core.task_last_transition_at row) ~title:row.title ~body

let goal (row : Goal_store.goal) =
  let body = String.concat "\n"
      ([ "phase: " ^ Yojson.Safe.to_string (Goal_phase.to_yojson row.phase);
         "priority: " ^ string_of_int row.priority;
         "measure: " ^ Yojson.Safe.to_string (Goal_measure.to_yojson row.measure); row.procedure ]
       @ Option.to_list (Option.map (fun date -> "due_date: " ^ date) row.due_date)
       @ Option.to_list row.last_review_note) in
  snapshot ~kind:"goal" ~id:row.id ~author:None ~updated_at:row.updated_at ~title:row.title ~body

let world_fact (row : Lane_addon_records_memory.t) =
  match Time_codec.rfc3339_of_unix_exact row.recorded_at with
  | None -> Error "World Memory change time cannot be represented in RFC 3339"
  | Some updated_at ->
    snapshot ~kind:"world_fact" ~id:row.id ~author:None ~updated_at ~title:row.title ~body:row.body

let changes ~since ~seen project rows =
  let add acc row =
    let* positions, items = acc in
    let* item = project row in
    let id = item.id in
    if id = "" || String.trim id <> id || Ids.mem id positions then
      Error "a snapshot has an ambiguous identity"
    else
      let previous = Ids.find_opt id seen in
      if earlier since item.at || previous = Some item.mark then
        Ok (Ids.add id (Some item.mark) positions, items)
      else Ok (Ids.add id previous positions, item :: items) in
  let* positions, items = List.fold_left add (Ok (Ids.empty, [])) rows in
  Ok (Ids.filter_map (fun _ -> Fun.id) positions, items)

let visible audience shared =
  match audience with Shared -> shared | Private -> not shared | Both -> true

let report ~base_path ~id ~audience (expected : Published_artifact.revision) () =
  match Reports.read_with_share ~base_path ~id ~revision:(Some expected.revision)
          ~allow_private:(audience <> Shared) with
  | Error (`Share error) -> Error (Reports.share_error_message error)
  | Error (`Artifact error) -> Error (Reports.error_message error)
  | Ok `Private -> Error "artifact visibility changed during the read"
  | Ok (`Allowed (sharing, _, row, body)) ->
    if not (visible audience sharing.shared) then Error "artifact visibility changed during the read"
    else if row <> expected then Error "artifact revision changed during the read"
    else Ok (`Assoc [
      "kind", `String "artifact"; "id", `String id; "revision", `Int row.revision;
      "author", `String row.author; "created_at", `String row.created_at;
      "format", `String (Published_artifact.format_name row.format);
      "title", `String row.title; "body", `String body ])

(* A report outside the grant has no effect on its cursor, even when
   every revision predates the first window. Check before opening a
   history. Selecting a body still checks access under the writer's lock. *)
let pending_revisions ~base_path ~id ~after ~audience (latest : Published_artifact.revision) =
  let* eligible = match audience with
    | Both -> Ok true
    | Shared | Private ->
      let* state = Reports.read_share ~base_path ~id
        |> Result.map_error Reports.share_error_message in
      Ok (visible audience state.shared) in
  if not eligible then Ok []
  else if after + 1 = latest.revision then Ok [latest]
  else
    let* state, history = Reports.revisions_with_share ~base_path ~id
      |> Result.map_error Reports.share_error_message in
    if not (visible audience state.shared) then Ok []
    else Ok (List.rev (List.take_while (fun (row : Published_artifact.revision) ->
      row.revision > after) history))

let publications ~base_path ~since ~seen audience =
  let* listing = Reports.list_latest ~base_path |> Result.map_error Reports.error_message in
  let* () = match listing.latest_diagnostics with
    | [] -> Ok ()
    | (_, detail) :: _ -> Error ("unreadable artifact metadata: " ^ detail) in
  let collect acc (id, (latest : Published_artifact.revision)) =
    let* positions, items = acc in
    let* after = match Ids.find_opt id seen with
      | None -> Ok 0
      | Some (Revision n) when n <= latest.revision -> Ok n
      | Some (Snapshot _ | Revision _) -> Error "artifact is older than its record cursor" in
    if after = latest.revision then Ok (positions, items)
    else
      let* history = pending_revisions ~base_path ~id ~after ~audience latest in
      let add acc (revision : Published_artifact.revision) =
        let* positions, items, previous_time = acc in
        let* written = timestamp revision.created_at in
        (* Keep one report's revisions in publication order even
           when its clock moved back. The record keeps its real time. *)
        let at = Float.max previous_time written in
        let mark = Revision revision.revision in
        if earlier since at then Ok (Ids.add id mark positions, items, at)
        else
          let load = report ~base_path ~id ~audience revision in
          Ok (positions, { id; at; mark; load } :: items, at) in
      let* positions, items, _ =
        List.fold_left add (Ok (positions, items, Float.neg_infinity)) history in
      Ok (positions, items) in
  List.fold_left collect (Ok (seen, [])) listing.latest_revisions

let compare_item a b =
  match Float.compare a.at b.at with
  | 0 -> (match String.compare a.id b.id with 0 -> Stdlib.compare a.mark b.mark | order -> order)
  | order -> order

let read ~(config : Workspace.config) ~store ~source_id ~source ~start =
  let* since, previous = resume ~store ~source ~scope:(scope source_id source) start in
  let seen = previous.seen in
  let* seen, pending = storage (match source with
    | Artifacts audience -> publications ~base_path:config.base_path ~since ~seen audience
    | Tasks ->
      let* backlog = Workspace_backlog.read_backlog_r config in
      changes ~since ~seen task backlog.tasks
    | Goals ->
      let* goals = Goal_store.list_goals_result config ()
        |> Result.map_error Goal_store.unavailable_to_string in
      changes ~since ~seen goal goals
    | World_memory ->
      let* claims = Lane_addon_records_memory.read ~base_path:config.base_path in
      changes ~since ~seen world_fact claims) in
  let initial = { previous with seen } in
  let next = function
    | _, [] -> None
    | position, item :: rest ->
      let position = { position with seen = Ids.add item.id item.mark position.seen } in
      Some ((position, item.load ()), (position, rest)) in
  Ok { initial; items = Seq.unfold next (initial, List.sort compare_item pending) }
