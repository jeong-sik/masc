(** Live [subscriptions/listen] streams (MCP 2026-07-28).

    One entry per open stream, keyed by the JSON-RPC id of the request that
    opened it — the revision removed sessions, so the request is the only
    identity a subscription has.

    The transport hands in a [send] closure rather than this module reaching
    for a writer: masc_server depends on masc, and inverting that to let the
    registry write to a socket would point the notification vocabulary at the
    transport. *)

type delivery =
  | Notification of Yojson.Safe.t
  | Closing of Yojson.Safe.t list

type entry =
  { filter : Mcp_transport_protocol.subscription_filter
  ; subscription_id : Yojson.Safe.t
  ; send : delivery -> bool
  ; send_mutex : Eio.Mutex.t
  ; active : bool Atomic.t
  }

type token = { id : int; entry : entry }
type retired = entry

let mutex = Eio.Mutex.create ()
let with_lock f = Eio_guard.with_mutex mutex f
let entries : (int, entry) Hashtbl.t = Hashtbl.create 16
let next_token = ref 0

(* Set once, under the registry lock, by [shut_down]. A subscription
   registered after it is ended right after its acknowledgement. *)
let shutdown_reason : string option Atomic.t = Atomic.make None

let make_entry ~subscription_id ~filter ~send =
  { filter; subscription_id; send; send_mutex = Eio.Mutex.create ()
  ; active = Atomic.make true }

let register_unlocked entry =
    let token = !next_token in
    incr next_token;
    Hashtbl.replace entries token entry;
    { id = token; entry }

let register ~subscription_id ~filter ~send =
  let entry = make_entry ~subscription_id ~filter ~send in
  with_lock (fun () -> register_unlocked entry)
;;

(* The token's entry stops taking messages even when [shut_down] already
   took it out of the table, so nothing is sent to a stream its owner has
   retired. *)
let remove token =
  Atomic.set token.entry.active false;
  with_lock (fun () ->
    match Hashtbl.find_opt entries token.id with
    | None -> None
    | Some entry ->
      Hashtbl.remove entries token.id;
      Some entry)
;;

(* Transport writes must remain cancellable. Their callers catch exceptions
   inside this per-entry lock and re-raise after it is released, so Eio does
   not poison a lock needed by a concurrent publisher. *)
let with_send_lock mutex f =
  match Eio_guard.is_ready (), Eio_guard.execution_context () with
  | false, _ -> f ()
  | true, Eio_guard.Eio_fiber -> Eio.Mutex.use_rw ~protect:false mutex f
  | true, Eio_guard.Non_eio ->
    raise (Eio_guard.Non_eio_mutex_context Eio_guard.Read_write)

(* The cancellation page makes a server that tears a subscription down send
   [notifications/cancelled] naming the listen request; the subscriptions page
   adds the completion result for an end the server chose, which tells the
   client the stream ended on purpose rather than dropped. *)
let cancellation ~subscription_id ~reason =
  Mcp_transport_protocol.tag_notification_with_subscription
    ~subscription_id
    (Mcp_transport_protocol.jsonrpc_notification
       "notifications/cancelled"
       ~params:
         (`Assoc [ "requestId", subscription_id; "reason", `String reason ]))
;;

let completion ~subscription_id =
  Mcp_transport_protocol.make_response
    ~id:subscription_id
    (`Assoc
      [ ( "_meta"
        , `Assoc [ Mcp_transport_protocol.subscription_id_meta_key, subscription_id ] )
      ])
;;

(* Called with [entry]'s send lock held, so the closing follows any delivery
   already being written and, once [active] is false, nothing follows it. *)
let send_closing entry ~reason =
  if not (Atomic.exchange entry.active false) then Ok `Already_ended
  else
    let subscription_id = entry.subscription_id in
    match
      entry.send
        (Closing [ cancellation ~subscription_id ~reason; completion ~subscription_id ])
    with
    | true -> Ok `Closed
    | false -> Ok `Refused
    | exception exn -> Error exn
;;

let register_after_ack ~subscription_id ~filter ~send ~acknowledge =
  let entry = make_entry ~subscription_id ~filter ~send in
  let outcome =
    with_send_lock entry.send_mutex (fun () ->
      let token = with_lock (fun () -> register_unlocked entry) in
      match (try Ok (acknowledge ()) with exn -> Error exn) with
      | Ok true ->
        (match Atomic.get shutdown_reason with
         | None -> Ok (Some token)
         | Some reason ->
           (* The server is shutting down, so this subscription ends as soon
              as it is acknowledged; the transport still writes both. *)
           let closing = send_closing entry ~reason in
           Eio.Cancel.protect (fun () -> ignore (remove token : entry option));
           (match closing with
            | Ok (`Closed | `Refused | `Already_ended) -> Ok (Some token)
            | Error exn -> Error exn))
      | Ok false ->
        Eio.Cancel.protect (fun () -> ignore (remove token : entry option));
        Ok None
      | Error exn ->
        Eio.Cancel.protect (fun () -> ignore (remove token : entry option));
        Error exn)
  in
  match outcome with Ok result -> result | Error exn -> raise exn
;;

let retire token =
  ignore (remove token : entry option);
  token.entry

let await_retired entry =
  (* A snapshot may already be writing this subscriber. Wait for that
     delivery without retaining the shared registry mutex. *)
  Eio_guard.with_mutex entry.send_mutex (fun () -> ())

let unregister token =
  await_retired (retire token)
let count () = with_lock (fun () -> Hashtbl.length entries)

(* A send that fails means the peer is gone. Dropping the entry here keeps a
   closed stream from being retried on every later notification; the transport
   also unregisters on close, and [Hashtbl.remove] on an absent key is a no-op,
   so the two paths do not fight. *)
let deliver ~wants notification =
  let targets =
    with_lock (fun () ->
      Hashtbl.fold
        (fun token entry targets ->
           if not (wants entry.filter)
           then targets
           else ({ id = token; entry }, entry) :: targets)
        entries
        [])
  in
  List.iter
    (fun (token, entry) ->
       let outcome =
         with_send_lock entry.send_mutex (fun () ->
           if not (Atomic.get entry.active) then Ok true
           else
             let tagged =
               Mcp_transport_protocol.tag_notification_with_subscription
                 ~subscription_id:entry.subscription_id notification
             in
             try Ok (entry.send (Notification tagged)) with exn -> Error exn)
       in
       match outcome with
       | Ok true -> ()
       | Ok false -> unregister token
       | Error (Eio.Cancel.Cancelled _ as exn) -> raise exn
       | Error _ -> unregister token)
    targets
;;

let notify_tools_list_changed notification =
  deliver
    ~wants:(fun (f : Mcp_transport_protocol.subscription_filter) ->
      f.tools_list_changed)
    notification
;;

let notify_resource_updated ~uri notification =
  deliver
    ~wants:(fun (f : Mcp_transport_protocol.subscription_filter) ->
      List.exists (String.equal uri) f.resource_subscriptions)
    notification
;;

(* The union of every open stream's [resourceSubscriptions]. The emitter, not
   this module, decides which URIs a tool call touched -- it owns
   [resource_is_dynamic] and the id mapping -- so it asks which URIs anyone
   named and applies its own rules, the same shape the session table uses. *)
let subscribed_resource_uris () =
  with_lock (fun () ->
    Hashtbl.fold
      (fun _ entry acc ->
         List.rev_append entry.filter.Mcp_transport_protocol.resource_subscriptions acc)
      entries
      [])
  |> List.sort_uniq String.compare

(* Both transports build these. Keeping them here is the difference between
   one contract and two that agree today: HTTP/1 and h2c already drifted on the
   header-mismatch body until it moved to one place. *)

(* masc emits neither prompts/list_changed nor resources/list_changed -- its
   capabilities declare listChanged false for both -- and the acknowledgement
   reports "the subset the server agreed to honor", with unsupported types
   omitted rather than refused. *)
let honoured_filter (filter : Mcp_transport_protocol.subscription_filter) =
  { filter with
    Mcp_transport_protocol.prompts_list_changed = false
  ; resources_list_changed = false
  }
;;

(* MUST be the first message on the subscription, with no notification before
   it, so a caller sends this before registering. *)
let acknowledgement ~subscription_id filter =
  Mcp_transport_protocol.tag_notification_with_subscription
    ~subscription_id
    (Mcp_transport_protocol.jsonrpc_notification
       Mcp_transport_protocol.subscription_acknowledged
       ~params:
         (`Assoc
           [ ( "notifications"
             , Mcp_transport_protocol.subscription_filter_to_json filter )
           ]))
;;

type ended = { closed : int; refused : int; failed : exn list }

(* The shutdown reason is set and every entry taken out of the table under the
   registry lock, so a registration either lands in this snapshot or sees the
   reason after its acknowledgement; no publisher finds a taken entry again. *)
let shut_down ~reason =
  let ending =
    with_lock (fun () ->
      Atomic.set shutdown_reason (Some reason);
      let all = Hashtbl.fold (fun _ entry acc -> entry :: acc) entries [] in
      Hashtbl.reset entries;
      all)
  in
  List.fold_left
    (fun ended entry ->
       match with_send_lock entry.send_mutex (fun () -> send_closing entry ~reason) with
       | Ok `Closed -> { ended with closed = ended.closed + 1 }
       | Ok `Already_ended -> ended
       | Ok `Refused -> { ended with refused = ended.refused + 1 }
       | Error (Eio.Cancel.Cancelled _ as exn) -> raise exn
       | Error exn -> { ended with failed = exn :: ended.failed })
    { closed = 0; refused = 0; failed = [] }
    ending
;;

let reset_for_test () = with_lock (fun () ->
  Atomic.set shutdown_reason None;
  Hashtbl.iter (fun _ entry -> Atomic.set entry.active false) entries;
  Hashtbl.reset entries)
