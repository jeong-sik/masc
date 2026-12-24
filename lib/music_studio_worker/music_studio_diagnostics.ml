module Shape = Music_studio_shape
module Store = Music_studio_store

let ( let* ) = Result.bind

type t = { path : string }

let create ~songs = { path = Filename.concat (Filename.concat songs ".studio-diagnostics") "events.sqlite3" }

(* The whole of it fits one observation. *)
let kept = 256

type entry = { surface : string; event : string; outcome : string; reason : string; title : string }

type arrangement =
  | Request_arrangement
  | Propose_arrangement
  | Apply_arrangement
  | Discard_arrangement

type ending = Succeeded | Conflicted | Rejected | Unconfirmed

let of_arrangement what ending =
  let surface, event, title = match what with
    | Request_arrangement -> "lane", "request_arrangement", "Request arrangement"
    | Propose_arrangement -> "keeper", "propose_arrangement", "Submit arrangement"
    | Apply_arrangement -> "lane", "apply_arrangement", "Apply arrangement"
    | Discard_arrangement -> "lane", "discard_arrangement", "Discard arrangement" in
  let outcome, reason = match ending with
    | Succeeded -> "ok", "confirmed"
    | Conflicted -> "error", "conflict"
    | Rejected -> "error", "rejected"
    | Unconfirmed -> "outcome_unknown", "receipt_unconfirmed" in
  { surface; event; outcome; reason; title }

let of_arrangements =
  List.concat_map (fun what -> List.map (of_arrangement what) [ Succeeded; Conflicted; Rejected; Unconfirmed ])
    [ Request_arrangement; Propose_arrangement; Apply_arrangement; Discard_arrangement ]

(* What the editors record: where, what, and how it can end. *)
let of_editors =
  List.concat_map (fun (event, title, surfaces, endings) ->
      List.concat_map (fun surface ->
          List.concat_map (fun (outcome, reasons) ->
              List.map (fun reason -> { surface; event; outcome; reason; title }) reasons) endings) surfaces)
    [ "cpr_open", "Open Cubase project", [ "dashboard"; "tui" ],
      [ "ok", [ "inspected" ];
        "partial", [ "partial_tracks"; "partial_timeline" ];
        "error", [ "invalid_container"; "invalid_form"; "missing_arrangement"; "unreadable_layout"; "read_failed" ] ];
      "note_drag", "Drag note", [ "dashboard" ],
      [ "ok", [ "draft_changed" ]; "ignored", [ "read_only"; "unchanged" ]; "error", [ "invalid_edit" ] ];
      "track_drag", "Drag track", [ "dashboard" ], [ "unsupported", [ "not_implemented" ] ];
      "context_menu", "Open context menu", [ "dashboard" ],
      [ "unsupported", [ "not_implemented" ]; "ok", [ "arrangement_selection" ] ];
      "project_save", "Save project", [ "dashboard"; "tui" ],
      [ "ok", [ "saved" ]; "error", [ "conflict"; "save_rejected" ]; "outcome_unknown", [ "receipt_unconfirmed" ] ] ]

let all = of_arrangements @ of_editors

let entry ~surface ~event ~outcome ~reason =
  match List.find_opt (fun one ->
      String.equal one.surface surface && String.equal one.event event
      && String.equal one.outcome outcome && String.equal one.reason reason) all with
  | Some one -> Ok one
  | None -> Error "Unsupported Music Studio diagnostic"

let sent =
  Shape.(closed (that (fun ((surface, event), (outcome, reason)) -> entry ~surface ~event ~outcome ~reason)
                   (let+ surface = need "surface" text and+ event = need "event" text
                    and+ outcome = need "outcome" text and+ reason = need "reason" text in
                    (surface, event), (outcome, reason))))

let entry_of_json value = Shape.read sent "diagnostic" value

let tables = [
  "CREATE TABLE IF NOT EXISTS events (sequence INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, \
   observed_at REAL NOT NULL, surface TEXT NOT NULL, event TEXT NOT NULL, outcome TEXT NOT NULL, reason TEXT NOT NULL)" ]

let new_id () = Uuidm.v4_gen (Random.State.make_self_init ()) ()

let record { path } ~now one =
  Store.write path ~tables (fun db ->
      let* (_ : int) = Store.change db
          "INSERT INTO events (id, observed_at, surface, event, outcome, reason) VALUES (?, ?, ?, ?, ?, ?)"
          [ Store.bytes (Uuidm.to_binary_string (new_id ())); Store.real now; Store.text one.surface;
            Store.text one.event; Store.text one.outcome; Store.text one.reason ] in
      let* (_ : int) = Store.change db
          "DELETE FROM events WHERE sequence <= (SELECT sequence FROM events ORDER BY sequence DESC LIMIT 1 OFFSET ?)"
          [ Store.number kept ] in
      Ok ())

let row ~id ~kind ~lane ~subject ~title ~at fields : Yojson.Safe.t =
  `Assoc [ "id", `String id; "kind", `String kind; "lane_id", `String lane; "title", `String title;
           "subject_id", `String subject; "observed_at", `Float at; "clock", `Null; "actor", `Null;
           "fields", `Assoc fields; "evidence", `List []; "related_ids", `List [] ]

let shown from =
  let* id = Store.bytes_at from 0 in
  let* id = Option.to_result ~none:"a diagnostic has no id" (Uuidm.of_binary_string id) in
  let* at = Store.real_at from 1 in
  let* surface = Store.text_at from 2 in
  let* event = Store.text_at from 3 in
  let* outcome = Store.text_at from 4 in
  let* reason = Store.text_at from 5 in
  let* one = entry ~surface ~event ~outcome ~reason in
  Ok (row ~id:(Uuidm.to_string id) ~kind:"event" ~lane:"music/diagnostics" ~subject:one.event ~title:one.title ~at [
      "surface", `String one.surface; "event", `String one.event; "outcome", `String one.outcome;
      "reason", `String one.reason ])

let rows { path } =
  let* found = Store.read path (fun db ->
      Store.rows db "SELECT id, observed_at, surface, event, outcome, reason FROM events ORDER BY sequence DESC LIMIT ?"
        [ Store.number kept ] shown) in
  Ok (Option.value found ~default:[])
