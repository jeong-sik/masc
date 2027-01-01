module Form = Keeper_mcp_form
module Input = Mcp_client_input
module Subject = Keeper_connection_subject

type pending = {
  id : string;
  base_path : string;
  keeper : string;
  subject : string;
  current : unit -> bool;
  deadline : Monotonic_deadline.t;
  details : (string * Yojson.Safe.t) list;
  form : Form.t;
  resolve : (Input.reply, Input.stop) result Eio.Promise.u;
  received : bool Eio.Promise.t;
}

type host = current:(unit -> bool) -> Input.handler
type decision = Stop | Resume | Actions of Mcp_protocol.Mcp_types.elicitation_action list
type result = Recorded of decision | Invalid | Unavailable

let lock = Stdlib.Mutex.create ()
let live : (string, pending) Hashtbl.t = Hashtbl.create 8
let locked f = Stdlib.Mutex.protect lock f
let changed p =
  Dashboard_observation_commit.written ~base_path:p.base_path ~scope:(`Keeper p.keeper) `Connector_inputs

let present p = match Hashtbl.find_opt live p.id with Some item -> item == p | None -> false

(* Keep filesystem reads, validation and Eio callbacks outside the lock.
   The live entry is the only right to resolve a round. Cancellation also
   removes it under this lock, so two tabs cannot both record an answer. *)
let take p =
  let taken = locked (fun () ->
    if present p then (Hashtbl.remove live p.id; true) else false) in
  if taken then changed p;
  taken

let settle p result =
  if not (take p) then false
  else if Eio.Promise.is_resolved p.received then false
  else if Monotonic_deadline.passed p.deadline then (
    Eio.Promise.resolve p.resolve (Error Input.Expired);
    false)
  else (Eio.Promise.resolve p.resolve result; true)

let authorized ~base_path ~authorize p =
  String.equal base_path p.base_path
  && not (Monotonic_deadline.passed p.deadline)
  && authorize ~keeper:p.keeper = Some p.subject

let available ~base_path ~authorize p =
  if not (authorized ~base_path ~authorize p) then false
  else if not (p.current ()) then (ignore (settle p (Error Input.Superseded)); false)
  else authorized ~base_path ~authorize p && locked (fun () -> present p)

let visible ~base_path ~authorize =
  let all = locked (fun () -> Hashtbl.to_seq_values live |> List.of_seq) in
  all |> List.sort (fun a b -> String.compare a.id b.id)
      |> List.filter_map (fun p ->
        if not (available ~base_path ~authorize p) then None else
          let seconds = Monotonic_deadline.remaining_seconds p.deadline in
          if seconds <= 0. then None else
            Some (`Assoc (("id", `String p.id) :: ("remaining_seconds", `Float seconds) ::
              ("prompt", Form.view p.form) :: p.details)))

let answer ~base_path ~authorize ~id ~response =
  match locked (fun () -> Hashtbl.find_opt live id) with
  | None -> Unavailable
  | Some p ->
    if not (authorized ~base_path ~authorize p) then Unavailable else
    let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name:p.keeper in
    let redact = Keeper_secret_redaction.redact_text redaction in
    let reply = match response with
      | `String "stop" -> Some (Error Input.Unanswered, Stop)
      | _ ->
        match Form.answer ~redact p.form response with
        | Error () -> None
        | Ok Input.Resume -> Some (Ok Input.Resume, Resume)
        | Ok (Input.Replies replies as validated) ->
          let actions = List.map (fun (r : Mcp_protocol.Mcp_types.elicitation_result) ->
            r.action) replies in
          Some (Ok validated, Actions actions) in
    if not (available ~base_path ~authorize p) then Unavailable else
    match reply with
    | None -> Invalid
    | Some (value, decision) ->
      (* Winning the live id only grants the right to offer a reply.
         Cancellation may still win inside the waiter's timeout. *)
      if settle p value && Eio.Promise.await p.received then Recorded decision
      else Unavailable

let wait ~clock ~promise ~acknowledge p =
  let registered = locked (fun () ->
      if Hashtbl.mem live p.id then false
      else (Hashtbl.add live p.id p; true)) in
  if not registered then Error Input.Unanswered else
  (* Only this fiber acknowledges. Cleanup also releases an answerer
     that already removed the entry before the wait was cancelled. *)
  let received = ref false in
  let finish () =
    Eio.Promise.resolve acknowledge !received;
    ignore (take p) in
  Fun.protect ~finally:finish (fun () ->
    changed p;
    let remaining = Monotonic_deadline.remaining_seconds p.deadline in
    if remaining <= 0. then Error Input.Expired
    else match Eio.Time.with_timeout clock remaining (fun () -> Ok (Eio.Promise.await promise)) with
      | Error `Timeout -> Error Input.Expired
      | Ok reply ->
        Eio.Fiber.check ();
        if Monotonic_deadline.passed p.deadline then Error Input.Expired
        else (received := true; reply))

let host ~clock ~base_path ~keeper ~(provider : Keeper_oauth_provider.t)
    ~account ~tool ~arguments ~declared =
  match Subject.keeper_subject keeper, Keeper_mcp_uri.server_origin provider.mcp_url with
  | Error _, _ | Ok _, None -> None
  | Ok subject, Some server ->
    let bind ~current:attachment =
      let current () =
        declared ()
        && Keeper_identity_switch.is_disabled ~base_path ~keeper_name:keeper ~provider_id:provider.id = Ok false
        && Subject.keeper_subject keeper = Ok subject
        && attachment () in
      let ask ~deadline prompt =
        let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name:keeper in
        let redact = Keeper_secret_redaction.redact_text redaction in
        match Form.prepare ~redact prompt with
        | Error () -> Error Input.Unsupported
        | Ok form ->
          (* Redaction also rewrites keys. Two distinct input keys can
             collapse, making a decision ambiguous and breaking the JSON
             envelope for every other live question. Check the masked copy
             recursively without rewriting its order or numbers. *)
          let masked = Keeper_secret_redaction.redact_approval_json redaction arguments in
          let publishable = match masked with
            | `Assoc _ -> Result.is_ok (Lane_addon_json.canonical masked)
            | `Null | `String _ | `Bool _ | `List _ | `Int _ | `Intlit _ | `Float _ -> false in
          if not publishable then Error Input.Unsupported else
          let details =
            ["keeper", `String keeper; "provider", `String provider.id;
             "label", `String (redact provider.label); "server", `String (redact server);
             "account", `String (Keeper_oauth_account.to_string account);
             "tool", `String (redact tool);
             "arguments", masked;
             "requested_at", `String (Time_codec.rfc3339_of_unix_ms (Time_compat.now ()))] in
          if not (current ()) then Error Input.Superseded else
          let promise, resolve = Eio.Promise.create () in
          let received, acknowledge = Eio.Promise.create () in
          let id = Random_id.uuid_v7 () in
          wait ~clock ~promise ~acknowledge
            { id; base_path; keeper; subject; current; deadline; details; form; resolve; received }
      in
      { Input.current; ask }
    in
    Some bind

let bind (host : host) ~current = host ~current
