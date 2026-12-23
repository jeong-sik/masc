module Laws = Camera_preview_laws

type state = Laws.state

let state_name = Laws.(function
  | Free Idle -> "idle" | Requested -> "requested" | Held Opening -> "opening" | Held Live -> "live"
  | Held Stopping -> "stopping" | Free Stopped -> "stopped" | Free Declined -> "declined"
  | Free Denied -> "denied" | Free Cancelled -> "cancelled" | Free Expired -> "expired"
  | Free Unavailable -> "unavailable" | Free Lost -> "lost" | Free Unconfirmed -> "unconfirmed")

(* Milliseconds a request waits for the operator, and milliseconds the page
   that holds the camera may go without a heartbeat. *)
let request_ms = 120_000
let heartbeat_ms = 15_000
let epoch_bytes = 16
let lease_bytes = 24

type t = {
  port : int;
  monotonic_ms : unit -> int;
  wall : unit -> float;
  token : int -> string;
  on_change : unit -> unit;
  epoch : string;
  mutable preview : Laws.preview;
  mutable changed : float;
}

let create ~port ~monotonic_ms ~wall ~token ~on_change =
  { port; monotonic_ms; wall; token; on_change; epoch = token epoch_bytes;
    preview = Laws.fresh; changed = wall () }

(* The laws count each change that anyone can see. *)
let keep t (next : Laws.preview) =
  let changed = next.revision <> t.preview.revision in
  t.preview <- next;
  if changed then begin t.changed <- t.wall (); t.on_change () end

let settle t = keep t (Laws.settle (t.monotonic_ms ()) t.preview)

type snapshot = { epoch : string; revision : int; state : state }

let current (t : t) = { epoch = t.epoch; revision = t.preview.revision; state = Laws.shown t.preview }
let snapshot t = settle t; current t

let remaining t =
  Option.map (fun ms -> float_of_int ms /. 1000.) (Laws.remaining (t.monotonic_ms ()) t.preview)

let snapshot_fields { epoch; revision; state } =
  [ "epoch", `String epoch; "revision", `Int revision; "state", `String (state_name state) ]

let snapshot_json snapshot = `Assoc (snapshot_fields snapshot)

let rows t =
  let { epoch = _; revision; state } = snapshot t in
  [ `Assoc [
      "id", `String (Printf.sprintf "preview-%d" revision); "lane_id", `String "camera/status";
      "kind", `String "value"; "title", `String "Camera"; "observed_at", `Float t.changed;
      "subject_id", `String "preview";
      "fields", `Assoc [ "state", `String (state_name state); "revision", `Int revision;
                         "preview_url", `String (Printf.sprintf "http://127.0.0.1:%d/" t.port) ];
      "actor", `Null; "clock", `Null; "evidence", `List []; "related_ids", `List [] ] ]

type request = Laws.request = Request_preview | Disconnect
type asked = Laws.asked = Stale_row | Asked of state

let ask t request ~revision =
  let next, asked = Laws.ask (t.monotonic_ms ()) request_ms request revision t.preview in
  keep t next;
  asked

let taken = Laws.taken

type report = Laws.report =
  | Denied_report | Unavailable_report | Lost_report | Stopped_report | Playing | Keep

type event =
  | Start of { epoch : string; revision : int }
  | Decline of { epoch : string; revision : int }
  | Report of { lease : string; report : report }

let event_of_json = function
  | `Assoc fields ->
    let open Result.Syntax in
    let consent make =
      let* () = Json_decode_fields.object_members ~context:"camera consent"
        ~required:[ "event"; "epoch"; "revision" ] fields in
      match List.assoc "epoch" fields, List.assoc "revision" fields with
      | `String epoch, `Int revision -> Ok (make epoch revision)
      | _, _ -> Error "invalid consent" in
    let leased report =
      let* () = Json_decode_fields.object_members ~context:"camera report"
        ~required:[ "event"; "lease" ] fields in
      match List.assoc "lease" fields with
      | `String lease -> Ok (Report { lease; report })
      | _ -> Error "invalid lease" in
    (match List.assoc_opt "event" fields with
     | Some (`String "start") -> consent (fun epoch revision -> Start { epoch; revision })
     | Some (`String "decline") -> consent (fun epoch revision -> Decline { epoch; revision })
     | Some (`String "denied") -> leased Denied_report
     | Some (`String "unavailable") -> leased Unavailable_report
     | Some (`String "lost") -> leased Lost_report
     | Some (`String "stopped") -> leased Stopped_report
     | Some (`String "playing") -> leased Playing
     | Some (`String "keep") -> leased Keep
     | Some _ | None -> Error "unknown event")
  | _ -> Error "expected an object"

type refused = Conflict of snapshot

let event t event =
  let said = match event with
    | Start { epoch; revision } -> Laws.Start (epoch, revision, t.token lease_bytes)
    | Decline { epoch; revision } -> Laws.Decline (epoch, revision)
    | Report { lease; report } -> Laws.Tell (lease, report) in
  let next, answer = Laws.hear t.epoch (t.monotonic_ms ()) heartbeat_ms said t.preview in
  keep t next;
  let seen = current t in
  match answer with
  | Laws.Refused -> Error (Conflict seen)
  | Laws.Heard -> Ok (snapshot_json seen)
  | Laws.Leased lease -> Ok (`Assoc (snapshot_fields seen @ [ "lease", `String lease ]))
