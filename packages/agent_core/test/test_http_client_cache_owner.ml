open Agent_core_test_deps
open Llm_provider
open Http_client_cache

(* A connection's owner is a fiber on the cache's switch. When it raises, the
   cache drops that connection and the switch stays on. *)

exception Owner_failed

let key = { Key.scheme = "http"; host = "owner.test"; port = 80 }

(* A connection with no peer: reads end at once and writes are dropped. *)
let peerless_connection ~closed : connection =
  let module Flow = struct
    type t = unit

    let read_methods = []
    let single_read () _ = raise End_of_file
    let single_write () buffers = Cstruct.lenv buffers
    let copy () ~src:_ = ()
    let shutdown () _ = ()
  end
  in
  Eio.Resource.T
    ( ()
    , Eio.Resource.handler
        (Eio.Resource.H (Eio.Resource.Close, fun () -> closed := true)
         :: Eio.Resource.bindings (Eio.Flow.Pi.two_way (module Flow))) )
;;

(* A [create] that leaves on the given switch a fiber holding the
   connection, which raises once [fail] is resolved. *)
let create_failing_after ~fail ~opened ~closed ~sw : (connection, unit) result =
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Promise.await fail;
    raise Owner_failed);
  incr opened;
  Ok (peerless_connection ~closed)
;;

let lease_of = function
  | Ok lease -> lease
  | Error () -> failwith "checkout returned the Error of a create that has none"
;;

(* [logged] is resolved when the cache logs a warning. *)
let with_cache f =
  Eio_main.run
  @@ fun env ->
  let logged, log = Eio.Promise.create () in
  Diag.with_sink
    (fun level ~ctx _message ->
       match level with
       | Diag.Warn when String.equal ctx "http_client_cache" ->
         ignore (Eio.Promise.try_resolve log () : bool)
       | Diag.Debug | Diag.Info | Diag.Warn | Diag.Error -> ())
    (fun () ->
       Eio.Switch.run
       @@ fun sw ->
       let cache = create ~sw ~mono_clock:(Eio.Stdenv.mono_clock env) () in
       f ~sw ~cache ~logged)
;;

let rules =
  [ holds "an owner that fails while its connection is parked leaves the switch on" (fun () ->
      with_cache
      @@ fun ~sw ~cache ~logged ->
      let fail, fail_owner = Eio.Promise.create () in
      let never, _ = Eio.Promise.create () in
      let opened = ref 0 in
      let first_closed = ref false in
      let first =
        lease_of
          (checkout cache key ~create:(create_failing_after ~fail ~opened ~closed:first_closed))
      in
      release first Park;
      Eio.Promise.resolve fail_owner ();
      Eio.Promise.await logged;
      let switch_on = Option.is_none (Eio.Switch.get_error sw) in
      let second =
        lease_of
          (checkout cache key
             ~create:(create_failing_after ~fail:never ~opened ~closed:(ref false)))
      in
      let ({ reuse_count_total; total_idle; _ } : stats) = stats cache in
      release second (Close Request_failed);
      switch_on && !opened = 2 && reuse_count_total = 0 && total_idle = 0 && !first_closed)
  ; holds "a connection whose owner failed while it was leased is closed, not parked" (fun () ->
      with_cache
      @@ fun ~sw ~cache ~logged ->
      let fail, fail_owner = Eio.Promise.create () in
      let closed = ref false in
      let lease =
        lease_of
          (checkout cache key ~create:(create_failing_after ~fail ~opened:(ref 0) ~closed))
      in
      Eio.Promise.resolve fail_owner ();
      Eio.Promise.await logged;
      release lease Park;
      Option.is_none (Eio.Switch.get_error sw) && (stats cache).total_idle = 0 && !closed)
  ]
;;

let suites = [ "http_client_cache_owner", rules ]
