open Result.Syntax
module Ids = Map.Make (String)
module Reports = Published_artifact_store

type audience = Shared | Private | Both
type source = Artifacts of audience | Tasks | Goals
type start = From_beginning | After of string | Since of float
type error = Invalid_cursor | Unreadable of string

(* Task releases can restore a much older timestamp. A report and its
   revision can be written in the same second. Compare with what was
   actually read rather than treating a wall clock as a sequence number. *)
type mark = Revision of int | Snapshot of string
type position = { scope : Yojson.Safe.t; seen : mark Ids.t; previous : string option }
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
    | Goals -> "goals" in
  `List [`String source_id; `String kind]

let keep ~store { scope; seen; previous } =
  let encode (id, mark) =
    id, (match mark with Revision n -> `Int n | Snapshot hash -> `String hash) in
  let json = `Assoc (List.map encode (Ids.bindings seen)) in
  match previous with
  | Some hash when String.equal hash (Agent_core_sha256.hex (Yojson.Safe.to_string json)) -> Ok hash
  | None | Some _ -> Lane_addon_store.keep_record_cursor store ~scope json

let restore source = function
  | `Assoc fields ->
    let item acc (id, value) =
      let* seen = acc in
      if Ids.mem id seen then Error "duplicate record cursor identity"
      else match source, value with
        | Artifacts _, `Int n when n > 0 && Published_artifact.valid_id id -> Ok (Ids.add id (Revision n) seen)
        | (Tasks | Goals), `String hash when String_util.is_lowercase_sha256_hex hash ->
          Ok (Ids.add id (Snapshot hash) seen)
        | (Artifacts _ | Tasks | Goals), _ -> Error "invalid record cursor position" in
    List.fold_left item (Ok Ids.empty) fields
  | _ -> Error "invalid record cursor"

let storage result = Result.map_error (fun detail -> Unreadable detail) result

let resume ~store ~source ~scope = function
  | From_beginning -> Ok (None, { scope; seen = Ids.empty; previous = None })
  | Since at -> Ok (Some (Float.floor at), { scope; seen = Ids.empty; previous = None })
  | After hash ->
    let* saved = storage (Lane_addon_store.read_record_cursor store ~scope hash) in
    (match saved with
     | None -> Error Invalid_cursor
     | Some json ->
       let* seen = storage (restore source json) in
       Ok (None, { scope; seen; previous = Some hash }))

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
      let* latest_at = timestamp latest.created_at in
      (* The latest timestamp bounds the whole history only for a single
         revision. A later publication can carry an earlier wall clock. *)
      if latest.revision = 1 && earlier since latest_at then
        Ok (Ids.add id (Revision latest.revision) positions, items)
      else
        let* state, history = Reports.revisions_with_share ~base_path ~id
          |> Result.map_error Reports.share_error_message in
        if not (visible audience state.shared) then Ok (positions, items)
        else
          let add acc (revision : Published_artifact.revision) =
            let* positions, items, previous_time = acc in
            if revision.revision <= after then Ok (positions, items, previous_time)
            else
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
            List.fold_left add (Ok (positions, items, Float.neg_infinity)) (List.rev history) in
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
      changes ~since ~seen goal goals) in
  let initial = { previous with seen } in
  let next = function
    | _, [] -> None
    | position, item :: rest ->
      let position = { position with seen = Ids.add item.id item.mark position.seen } in
      Some ((position, item.load ()), (position, rest)) in
  Ok { initial; items = Seq.unfold next (initial, List.sort compare_item pending) }
