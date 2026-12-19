type state =
  | Idle | Requested | Opening | Live | Stopping | Stopped | Declined | Denied | Cancelled
  | Expired | Unavailable | Lost | Unconfirmed

let state_name = function
  | Idle -> "idle" | Requested -> "requested" | Opening -> "opening" | Live -> "live"
  | Stopping -> "stopping" | Stopped -> "stopped" | Declined -> "declined" | Denied -> "denied"
  | Cancelled -> "cancelled" | Expired -> "expired" | Unavailable -> "unavailable"
  | Lost -> "lost" | Unconfirmed -> "unconfirmed"

(* Seconds a request waits for the operator, and seconds the page that holds
   the camera may go without a heartbeat. *)
let request_seconds = 120.
let heartbeat_seconds = 15.
let epoch_bytes = 16
let lease_bytes = 24

type t = {
  port : int;
  monotonic : unit -> float;
  wall : unit -> float;
  token : int -> string;
  on_change : unit -> unit;
  epoch : string;
  mutable state : state;
  mutable revision : int;
  mutable changed : float;
  mutable owner : string option;
  mutable deadline : float option;
}

let create ~port ~monotonic ~wall ~token ~on_change =
  { port; monotonic; wall; token; on_change; epoch = token epoch_bytes; state = Idle;
    revision = 0; changed = wall (); owner = None; deadline = None }

let move t state =
  t.revision <- t.revision + 1;
  t.changed <- t.wall ();
  t.state <- state;
  t.on_change ()

let expire t =
  match t.deadline with
  | Some deadline when t.monotonic () >= deadline ->
    move t (match t.owner with Some _ -> Unconfirmed | None -> Expired);
    t.owner <- None;
    t.deadline <- None
  | Some _ | None -> ()

type snapshot = { epoch : string; revision : int; state : state }

let current (t : t) = { epoch = t.epoch; revision = t.revision; state = t.state }
let snapshot t = expire t; current t
let remaining t = Option.map (fun deadline -> Float.max 0. (deadline -. t.monotonic ())) t.deadline

let snapshot_fields { epoch; revision; state } =
  [ "epoch", `String epoch; "revision", `Int revision; "state", `String (state_name state) ]

let snapshot_json snapshot = `Assoc (snapshot_fields snapshot)

let rows t =
  expire t;
  [ `Assoc [
      "id", `String (Printf.sprintf "preview-%d" t.revision); "lane_id", `String "camera/status";
      "kind", `String "value"; "title", `String "Camera"; "observed_at", `Float t.changed;
      "subject_id", `String "preview";
      "fields", `Assoc [ "state", `String (state_name t.state); "revision", `Int t.revision;
                         "preview_url", `String (Printf.sprintf "http://127.0.0.1:%d/" t.port) ];
      "actor", `Null; "clock", `Null; "evidence", `List []; "related_ids", `List [] ] ]

type request = Request_preview | Disconnect
type asked = Stale_row | Asked of state

let ask t request ~revision =
  expire t;
  match revision with
  | Some revision when revision <> t.revision -> Stale_row
  | Some _ | None ->
    (match request, t.owner with
     | Request_preview, None when t.state <> Requested ->
       move t Requested;
       t.deadline <- Some (t.monotonic () +. request_seconds)
     | Request_preview, (None | Some _) -> ()
     | Disconnect, Some _ -> if t.state <> Stopping then move t Stopping
     | Disconnect, None ->
       if t.state = Requested then begin
         move t Cancelled;
         t.deadline <- None
       end);
    Asked t.state

type report = Denied_report | Unavailable_report | Lost_report | Stopped_report | Playing | Keep

type event =
  | Start of { epoch : string; revision : int }
  | Decline of { epoch : string; revision : int }
  | Report of { lease : string; report : report }

let event_of_json = function
  | `Assoc fields ->
    let keys = List.sort String.compare (List.map fst fields) in
    let consent make =
      match keys, List.assoc_opt "epoch" fields, List.assoc_opt "revision" fields with
      | [ "epoch"; "event"; "revision" ], Some (`String epoch), Some (`Int revision) ->
        Ok (make epoch revision)
      | _, _, _ -> Error "invalid consent" in
    let leased report =
      match keys, List.assoc_opt "lease" fields with
      | [ "event"; "lease" ], Some (`String lease) -> Ok (Report { lease; report })
      | _, _ -> Error "invalid lease" in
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
  expire t;
  let conflict () = Error (Conflict (current t)) in
  let snapshot () = Ok (snapshot_json (current t)) in
  let consented ~epoch ~revision =
    Option.is_none t.owner && String.equal epoch t.epoch && revision = t.revision in
  match event with
  | Start { epoch; revision } ->
    if not (consented ~epoch ~revision) then conflict ()
    else begin
      let lease = t.token lease_bytes in
      t.owner <- Some lease;
      move t Opening;
      t.deadline <- Some (t.monotonic () +. heartbeat_seconds);
      Ok (`Assoc (snapshot_fields (current t) @ [ "lease", `String lease ]))
    end
  | Decline { epoch; revision } ->
    if not (consented ~epoch ~revision) || t.state <> Requested then conflict ()
    else begin
      move t Declined;
      t.deadline <- None;
      snapshot ()
    end
  | Report { lease; report } ->
    (match t.owner with
     | Some owner when String.equal owner lease ->
       let finish ended =
         move t (if t.state = Stopping then Stopped else ended);
         t.owner <- None;
         t.deadline <- None in
       (match report with
        | Denied_report -> finish Denied
        | Unavailable_report -> finish Unavailable
        | Lost_report -> finish Lost
        | Stopped_report -> finish Stopped
        | Playing | Keep ->
          if t.state <> Stopping then begin
            if report = Playing && t.state = Opening then move t Live;
            t.deadline <- Some (t.monotonic () +. heartbeat_seconds)
          end);
       snapshot ()
     | Some _ | None -> conflict ())
