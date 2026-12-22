(* The registry lock only protects membership. No Eio operation or network
   request runs under it. A lease lasts through the entire status call so
   another adapter cannot acquire an unrelated lock while close is pending. *)
module Threads = Map.Make (struct
  type t = (string * string * string) * (string * string)

  let compare (left : t) right = Stdlib.compare left right
end)

type thread =
  { writes : Eio.Mutex.t
  ; mutable turns : bool ref list
  ; mutable confirmed : Connector_laws.session_status
  ; mutable leases : int
  }

type t = { thread : thread; closed : bool ref }

let registry = ref Threads.empty
let mutex = Mutex.create ()

let key ~keeper_name ~token ~channel_id ~thread_ts =
  match Slack_apps.open_keeper_bot ~keeper_name with
  | Some (bot, current) when String.equal token current ->
    Some ((keeper_name, bot.bot_app_id, bot.team_id), (channel_id, thread_ts))
  | Some _ | None -> None

let with_thread key use =
  let thread =
    Mutex.protect mutex (fun () ->
      let thread =
        match Threads.find_opt key !registry with
        | Some thread -> thread
        | None ->
          (* Only a retired turn consults [confirmed]. Retirement and
             the first confirmed close happen under [writes] together. *)
          let thread =
            { writes = Eio.Mutex.create (); turns = []; leases = 0; confirmed = Session_closed }
          in
          registry := Threads.add key thread !registry;
          thread
      in
      thread.leases <- thread.leases + 1;
      thread)
  in
  Fun.protect
    ~finally:(fun () ->
      Mutex.protect mutex (fun () ->
        thread.leases <- thread.leases - 1;
        if thread.leases = 0 then registry := Threads.remove key !registry))
    (fun () -> use thread)

let with_turn ~keeper_name ~token ~channel_id ~thread_ts use =
  match Option.bind thread_ts (fun thread_ts -> key ~keeper_name ~token ~channel_id ~thread_ts) with
  | None -> use None
  | Some key ->
    with_thread key (fun thread ->
      let closed = ref false in
      Mutex.protect mutex (fun () -> thread.turns <- closed :: thread.turns);
      Fun.protect
        ~finally:(fun () ->
          Mutex.protect mutex (fun () ->
            thread.turns <- List.filter (fun cell -> cell != closed) thread.turns))
        (fun () -> use (Some { thread; closed })))

(* Do not let a late stop undo a later turn's status. On an explicit
   close this starts out as [Session_closed]. If the next turn has already
   entered processing, keep processing when stopping the old stream. *)
let write turn send =
  match turn with
  | None -> snd (send None)
  | Some { thread; closed } ->
    Eio.Mutex.use_ro thread.writes (fun () ->
      let preserve = if !closed then Some thread.confirmed else None in
      let sent, result = send preserve in
      (match sent, result with
       | Some status, Ok () -> thread.confirmed <- status
       | None, _ | Some _, Error _ -> ());
      result)

let update turn ~previous ~requested send =
  write turn (fun preserve ->
    let status = Connector_laws.session_activity preserve previous requested in
    status, match status with None -> Ok () | Some status -> send ~status)

let stop turn ~requested send =
  write turn (fun preserve ->
    let status = Connector_laws.session_stop preserve requested in
    Some status, send ~status)

let close ~keeper_name ~token ~channel_id ~thread_ts send =
  let binding () = key ~keeper_name ~token ~channel_id ~thread_ts in
  let withdrawn = Error (Slack_chat_stream.Transport Slack_rest_client.Delivery_withdrawn) in
  match binding () with
  | None -> withdrawn
  | Some key ->
    with_thread key (fun thread ->
      let targets = Mutex.protect mutex (fun () -> thread.turns) in
      Eio.Mutex.use_ro thread.writes (fun () ->
        if binding () <> Some key then withdrawn
        else
          match send () with
          | Error _ as error -> error
          | Ok () ->
            thread.confirmed <- Session_closed;
            List.iter (fun closed -> closed := true) targets;
            Ok ()))
