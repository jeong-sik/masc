(* Store callbacks may run outside Eio and must not wait for SSE fanout.
   Keep one pending and one active publication per typed key. A publisher
   waiting cooperatively does not prevent another key from starting. *)
module Make (Key : Map.OrderedType) = struct
  module Keys = Set.Make (Key)

  let start ~sw ~mono_clock ~name ~publish =
    let pending = ref Keys.empty in
    let active = ref Keys.empty in
    let wake = Eio.Stream.create 1 in
    let mu = Stdlib.Mutex.create () in
    let signal_locked () =
      if Eio.Stream.is_empty wake then Eio.Stream.add wake () in
    let enqueue key =
      Stdlib.Mutex.protect mu (fun () ->
        pending := Keys.add key !pending;
        signal_locked ())
    in
    let finish key =
      Stdlib.Mutex.protect mu (fun () ->
        active := Keys.remove key !active;
        if not (Keys.is_empty (Keys.diff !pending !active))
        then signal_locked ())
    in
    (* Bound retries after a transport failure; an idle source has no timer. *)
    let retry_initial_s = Server_observation_retry.initial_delay_s in
    let publish_one key =
      let rec attempt delay =
        match publish key with
        | () -> ()
        | exception exn ->
          (match exn with
           | Eio.Cancel.Cancelled _ -> Eio.Fiber.check ()
           | _ -> ());
          (* The text of a transport exception can contain source data, such as
             a confirmation token, so the log names the exception and no more. *)
          Log.Server.warn "%s: workspace invalidation publish failed (%s); retrying"
            name (Printexc.exn_slot_name exn);
          Eio.Time.Mono.sleep mono_clock delay;
          attempt (Server_observation_retry.next_delay_s delay)
      in
      Fun.protect ~finally:(fun () -> finish key)
        (fun () -> attempt retry_initial_s)
    in
    (* A key waits in [pending] until its publication starts, and the ready
       fibers run between two starts: a change to a waiting key joins it, and
       a publisher that never suspends does not hold the domain for every key. *)
    let start_publication key =
      Stdlib.Mutex.protect mu (fun () ->
        pending := Keys.remove key !pending;
        active := Keys.add key !active);
      Eio.Fiber.fork_daemon ~sw (fun () ->
        publish_one key;
        `Stop_daemon);
      Eio.Fiber.yield ()
    in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      let rec loop () =
        Eio.Stream.take wake;
        Keys.iter start_publication
          (Stdlib.Mutex.protect mu (fun () -> Keys.diff !pending !active));
        loop ()
      in
      loop ());
    enqueue
  ;;

end

module Workspaces = Make (String)

let start ~sw ~mono_clock ~name ~publish =
  let enqueue = Workspaces.start ~sw ~mono_clock ~name
      ~publish:(fun base_path -> publish ~base_path) in
  fun ~base_path -> enqueue base_path
;;
