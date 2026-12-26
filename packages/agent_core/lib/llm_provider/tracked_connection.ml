(* A provider request body is megabytes of JSON. cohttp-eio copies it into the
   connection's write buffer in one go, and the buffer's flusher then hands
   everything that accumulated to one write, which TLS encrypts without
   suspending: one request held its domain for the whole encryption (64-125 ms
   at a time on a live server). A write is passed down this many bytes at a
   time, and the flusher yields between slices so the other fibers on the
   domain run. The bytes on the wire and their order are unchanged. This is
   the most plaintext a TLS record carries (RFC 8446 §5.1), so a slice is
   encrypted as one record and a smaller one would only make more of them.

   The slicing sits in the flusher, not in the body source. cohttp-eio closes
   the write buffer as soon as it has read the response head, and the fiber
   copying the body would then write to a closed buffer if it had suspended
   mid-copy. The flusher drains what is buffered after the close. *)
let request_slice_bytes = 16_384

(* The leading [limit] bytes of [buffers]; [limit] is positive. *)
let rec leading_bytes limit = function
  | [] -> []
  | buffer :: rest ->
    let length = Cstruct.length buffer in
    if length >= limit
    then [ Cstruct.sub buffer 0 limit ]
    else buffer :: leading_bytes (limit - length) rest
;;

let track ~wire connection =
  let eof_seen = Request_wire.eof_seen wire in
  let module Flow = struct
    type t = unit

    (* Expose no alternate read path: every transport read must pass through
       [transport_read] below so raw EOF cannot bypass the observation. *)
    let read_methods = []

    let transport_read buffer =
      match Eio.Flow.single_read connection buffer with
      | count ->
        Request_wire.bytes_read wire count;
        count
      | exception End_of_file ->
        eof_seen := true;
        raise End_of_file
    ;;

    let final_response = Final_response_bytes.create transport_read
    let single_read () buffer = Final_response_bytes.single_read final_response buffer

    (* Every write passes through here so an error a write raises is seen
       where it is raised, not guessed from the exception that finally
       escapes (tls-eio stores an error from one side and raises it again on
       the other). Cancellation is not a write failure. *)
    let observed_write write =
      Request_wire.write_began wire;
      try write () with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
        let backtrace = Printexc.get_raw_backtrace () in
        Request_wire.write_raised wire exn;
        Printexc.raise_with_backtrace exn backtrace
    ;;

    (* The previous call left part of its batch unwritten, so this call
       continues it. The yield comes before the write: a cancellation there
       leaves this call with nothing written. *)
    let batch_continues = ref false

    let single_write () buffers =
      if !batch_continues then Eio.Fiber.yield ();
      let slice = leading_bytes request_slice_bytes buffers in
      let written =
        observed_write (fun () -> Eio.Flow.single_write connection slice)
      in
      batch_continues := written < Cstruct.lenv buffers;
      written
    ;;

    let copy () ~src = observed_write (fun () -> Eio.Flow.copy src connection)
    let shutdown () command = Eio.Flow.shutdown connection command
  end
  in
  let operations =
    Eio.Resource.handler
      (Eio.Resource.H (Eio.Resource.Close, fun () -> Eio.Resource.close connection)
       :: Eio.Resource.bindings (Eio.Flow.Pi.two_way (module Flow)))
  in
  Eio.Resource.T ((), operations)
;;
