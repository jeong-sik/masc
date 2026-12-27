module A = External_activity

type payload =
  | Traffic of
      { event : A.event; source : A.chat_source option
      ; uploads : Connector_upload.t list; webhook_run : string option }
  | Gate_identity of { provider_id : string; remote_name : string }
  | Settlement of {
      tool : string;
      asked_at : float;
      outcome : Keeper_chat_events.approval_settlement;
    }

type observation = {
  base_path : string;
  owner : A.owner;
  key : string;
  at : float;
  receipt_id : string option;
  arrival : External_activity_arrival.t option;
  detail : A.detail_code option;
  event : payload;
}

let write { base_path; owner; key; at; receipt_id; arrival; detail; event } =
  match event with
  | Traffic { event; source; uploads; webhook_run } ->
      A.observe ~base_path ~owner ~key ~at ?receipt_id ?arrival ?detail ?source ~uploads ?webhook_run event
  | Gate_identity { provider_id; remote_name } ->
    (* Auto-resolution may already have published its Gate event. Refresh
       that same projection once its service label is actually readable. *)
    if A.observe_gate_identity ~base_path ~owner ~approval_id:key ~provider_id ~remote_name
    then Dashboard_observation_commit.written ~base_path ~scope:`Workspace `Gate_queue
  | Settlement { tool; asked_at; outcome } ->
    A.observe_settlement ~base_path ~owner ~approval_id:key ~tool ~asked_at ~at outcome;
    (* Registry removal can race ahead of the asynchronous write. Readers
       can now refresh the recorded outcome as well as the wait list. *)
    (match owner with
     | Keeper { name; _ } -> Keeper_tool_approval_broadcast.waits_changed ~keeper_name:name
     | Installation -> ())

let sink = Atomic.make write

(* Keep one bounded window of metadata in memory. The source itself owns
   retry and delivery, even when this index is busy or unavailable. *)
let install ~sw =
  let capacity = 100 in
  let pending = Eio.Stream.create capacity in
  let producers = Stdlib.Mutex.create () in
  let offer row =
    let accepted = Stdlib.Mutex.protect producers (fun () ->
      if Eio.Stream.length pending >= capacity then false
      else (Eio.Stream.add pending row; true)) in
    if not accepted then Log.Keeper.warn "external activity queue full, observation dropped" in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec loop () = write (Eio.Stream.take pending); loop () in
    loop ());
  Eio.Switch.on_release sw (fun () ->
    ignore (Atomic.compare_and_set sink offer write : bool);
    let leftover = Eio.Stream.length pending in
    if leftover > 0 then
      Log.Keeper.warn "external activity shutdown dropped %d queued observations" leftover);
  Atomic.set sink offer

let observe build =
  match (Atomic.get sink) (build ()) with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception _ -> Log.Keeper.warn "external activity capture unavailable"

let room = function
  | Surface_ref.Discord { guild_id = Some _; channel_name; _ }
  | Surface_ref.Slack { channel_name; _ } -> channel_name
  | Discord { guild_id = None; _ } | Dashboard _ | Webhook _
  | Agent | Broadcast | Gate _ -> None

let post_channel service ~channel_id continuation =
  match continuation with
  | Some (Keeper_continuation_channel.Slack
            { channel_id = origin; team_id; direct_messages_team_id; _ })
    when service = `Slack && String.equal origin channel_id ->
      (* A DM carries the workspace of the binding that admitted it, even
         when the gateway's auth.test had no team or named a different one. *)
      let team_id = match direct_messages_team_id with
        | Some _ as bound -> bound
        | None -> team_id in
      A.Slack { team_id }
  | Some (Keeper_continuation_channel.Discord { channel_id = origin; guild_id; _ })
    when service = `Discord && String.equal origin channel_id ->
      A.Discord { guild_id }
  | Some (Keeper_continuation_channel.Slack _ | Discord _ | Dashboard _ | Telegram _
         | Imessage _ | Gate _ | Keeper _ | Unrouted _)
  | None ->
      match service with
      | `Slack -> A.Slack { team_id = None }
      | `Discord -> A.Discord { guild_id = None }

let reply_key ~operation_id ~first_seq =
  Yojson.Safe.to_string (`List [`String operation_id; `Int first_seq])

let owner_of keeper =
  match A.keeper keeper with
    | result -> result
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception _ -> None

let gate_identity ~base_path ~keeper ~provider_id ~remote_name =
  let owner = owner_of keeper in
  fun ~approval_id ->
    Option.iter (fun owner ->
      observe (fun () ->
        { base_path; owner; key = approval_id; at = Time_compat.now ();
          receipt_id = None; arrival = None; detail = None;
          event = Gate_identity { provider_id; remote_name } })) owner

let decision ~base_path ~keeper ~approval_id ~tool =
  let owner = owner_of keeper in
  fun ~asked_at ~at outcome ->
    Option.iter (fun owner ->
      observe (fun () ->
        { base_path; owner; key = approval_id; at; receipt_id = None; arrival = None; detail = None;
          event = Settlement { tool; asked_at; outcome } })) owner

let chat ~base_path ~keeper ?room ?key channel =
  let owner = owner_of keeper in
  fun ?source ?(uploads = []) interaction ->
    Option.iter (fun owner ->
      observe (fun () ->
        let key = match key with Some id -> id | None -> Random_id.uuid_v7 () in
        { base_path; owner; key; at = Time_compat.now ();
          receipt_id = None; arrival = None; detail = None;
          event = Traffic { event = A.Chat { channel; room; interaction }; source; uploads; webhook_run = None } })) owner

let webhook ~base_path ~(connection : Lane_webhook_binding.connection) ~key ~at
    ?receipt_id ?arrival ?detail delivery =
  observe (fun () ->
    let owner = match connection.identity with
      | Installation -> A.Installation
      | Keeper name -> A.Keeper { name; principal = connection.principal_fingerprint } in
    let installation = connection.installation_id and binding = connection.binding_id in
    let key = Yojson.Safe.to_string (`List [`String installation; `String binding; `String key]) in
    { base_path; owner; key; at; receipt_id; arrival; detail;
      event = Traffic { event = A.Webhook { installation; binding; delivery }; source = None; uploads = [];
        webhook_run = Some connection.run_id } })
