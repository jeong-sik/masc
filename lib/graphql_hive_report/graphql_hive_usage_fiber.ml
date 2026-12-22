module Reporter = Graphql_hive_usage_reporter

type t =
  { ask : unit Eio.Promise.u  (** resolved when the last send is wanted *)
  ; over : unit Eio.Promise.t  (** resolved when it is over or cannot run *)
  }

type ended =
  | Shut_down
  | Died of Graphql_hive_fiber.ended

type woken =
  | Interval
  | Last_send

(* Both promises may be resolved twice: [send_last] can be called again, and
   the fiber can end after its last send. *)
let resolve_once promise = ignore (Eio.Promise.try_resolve promise () : bool)

let start ~sw ~clock ~interval_seconds ~on_mode ~on_end reporter =
  let asked, ask = Eio.Promise.create () in
  let over, finish = Eio.Promise.create () in
  let rec send_every_interval () =
    match
      Eio.Fiber.first
        (fun () ->
          Eio.Time.sleep clock interval_seconds;
          Interval)
        (fun () ->
          Eio.Promise.await asked;
          Last_send)
    with
    | Interval ->
      Option.iter on_mode (Reporter.tick reporter);
      send_every_interval ()
    | Last_send -> Reporter.shutdown reporter
  in
  let ended how =
    resolve_once finish;
    (* The fiber may be cancelled here; the report of its end is not. *)
    Eio.Cancel.protect (fun () -> on_end how ~not_sent:(Reporter.buffered reporter))
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    (try
       Graphql_hive_fiber.run
         ~now:(fun () -> Eio.Time.now clock)
         ~on_end:(fun died -> ended (Died died))
         (fun () ->
           send_every_interval ();
           resolve_once finish;
           (* Requests are answered until the switch ends. Their records wait
              in the buffer, so [on_end] counts them as not sent. *)
           Eio.Fiber.await_cancel ())
     with
     | Eio.Cancel.Cancelled _ as cancelled ->
       ended Shut_down;
       raise cancelled);
    `Stop_daemon);
  { ask; over }
;;

let send_last t =
  resolve_once t.ask;
  Eio.Promise.await t.over
;;
