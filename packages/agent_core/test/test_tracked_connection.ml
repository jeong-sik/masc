open Agent_core_test_deps
open Llm_provider

let slice_bytes = 65_536

(* A fiber that only yields takes one turn each time the fiber beside it
   yields, so its turn count is the other fiber's yield count. *)
let turns_beside work =
  let finished = ref false in
  let turns = ref 0 in
  Eio.Fiber.both
    (fun () ->
       work ();
       finished := true)
    (fun () ->
       while not !finished do
         incr turns;
         Eio.Fiber.yield ()
       done);
  !turns
;;

(* A peer that answers nothing and keeps what it is sent. *)
let recording_peer ~writes ~received : Http_client_cache.connection =
  let module Peer = struct
    type t = unit

    let read_methods = []
    let single_read () _ = raise End_of_file

    let single_write () buffers =
      writes := Cstruct.lenv buffers :: !writes;
      List.iter
        (fun buffer -> Buffer.add_string received (Cstruct.to_string buffer))
        buffers;
      Cstruct.lenv buffers
    ;;

    let copy () ~src = Eio.Flow.Pi.simple_copy ~single_write () ~src
    let shutdown () _ = ()
  end
  in
  Eio.Resource.T
    ( ()
    , Eio.Resource.handler
        (Eio.Resource.H (Eio.Resource.Close, fun () -> ())
         :: Eio.Resource.bindings (Eio.Flow.Pi.two_way (module Peer))) )
;;

let rules =
  [ holds "a large write reaches the connection in slices with a yield between them" (fun () ->
      Eio_main.run
      @@ fun _env ->
      let writes = ref [] in
      let received = Buffer.create 0 in
      let tracked =
        Tracked_connection.track
          ~wire:(Request_wire.create ())
          (recording_peer ~writes ~received)
      in
      let slices = 4 in
      let payload = String.init ((slices * slice_bytes) + 5) (fun i -> Char.chr (i mod 251)) in
      let turns =
        turns_beside (fun () -> Eio.Flow.write tracked [ Cstruct.of_string payload ])
      in
      String.equal (Buffer.contents received) payload
      && List.for_all (fun length -> length <= slice_bytes) !writes
      && List.length !writes = slices + 1
      && turns >= slices)
  ]
;;

let suites = [ "tracked connection", rules ]
