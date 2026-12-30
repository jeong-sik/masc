module Pool = Server_workspace_pool
module Headers = Server_mcp_transport_http_headers

type stop = Finished | Disconnected | Denied | Changed | Protocol | Stalled | Time_limit | Unavailable
type event = Ready | Written | Output of string | Ping | Closed of stop
type incoming = Control of string | Input of string | Pong | Disconnect
type serve =
  input:Eio.Flow.source_ty Eio.Resource.t ->
  output:Eio.Flow.sink_ty Eio.Resource.t -> unit

let max_frame = 0xffff

type control = Open of Pool.terminal_target | Resize of int * int | Ack

let decode raw =
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error _ -> None
  | `Assoc fields ->
    let get name = List.assoc_opt name fields in
    (match get "type", List.length fields with
     | Some (`String "open"), 6 ->
       (match get "worker", get "keeper", get "generation", get "revision", get "confirmed" with
        | Some (`String worker), Some (`String keeper), Some (`String generation),
          Some (`String revision), Some (`Bool true) when Keeper_config.validate_name keeper ->
          Some (Open { worker; keeper; generation; revision })
        | _ -> None)
     | Some (`String "resize"), 3 ->
       let valid n = n > 0 && n <= max_frame in
       (match get "rows", get "cols" with
        | Some (`Int rows), Some (`Int cols) when valid rows && valid cols -> Some (Resize (rows, cols))
        | _ -> None)
     | Some (`String "ack"), 1 -> Some Ack
     | _ -> None)
  | _ -> None
;;

let word n =
  let bytes = Bytes.create 2 in
  Bytes.set_uint16_be bytes 0 n;
  Bytes.unsafe_to_string bytes
;;

type phase = Confirming | Connecting | Attached
exception End of stop

let connect ~sw ~clock ~allowed ~assigned ~launch ~send =
  let phase = ref Confirming in
  let start, accept = Eio.Promise.create () in
  let stopped, stop = Eio.Promise.create () in
  let writes = Eio.Stream.create 1 in
  let writing = ref false in
  let ack = ref None in
  let pong_due = ref false in
  let close reason =
    if not (Eio.Promise.is_resolved stopped) then Eio.Promise.resolve stop reason
  in
  let check target =
    match Eio.Promise.peek stopped with
    | Some status -> raise (End status)
    | None -> if not (allowed target) then raise (End Denied)
  in
  let check_assignment target =
    if not (assigned target) then raise (End Changed);
    check target
  in
  let write record =
    (* No callback may block the socket reader. Do not buffer a second
       keystroke batch while the guest is still processing the first. *)
    if !phase <> Attached || !writing then close Protocol
    else (
      writing := true;
      Eio.Stream.add writes record)
  in
  let receive message =
    if not (Eio.Promise.is_resolved stopped) then (
      match message with
      | Disconnect -> close Disconnected
      | Pong -> pong_due := false
      | Input bytes ->
        let length = String.length bytes in
        if length = 0 || length > max_frame then close Protocol
        else write (word length ^ bytes)
      | Control raw ->
        match decode raw with
        | None -> close Protocol
        | Some (Open target) ->
          if !phase <> Confirming then close Protocol
          else (phase := Connecting; Eio.Promise.resolve accept target)
        | Some (Resize (rows, cols)) -> write (word 0 ^ word rows ^ word cols)
        | Some Ack ->
          match !ack with
          | None -> close Protocol
          | Some resolve -> ack := None; Eio.Promise.resolve resolve ())
  in
  let bounded fn = Eio.Time.with_timeout_exn clock Headers.sse_stalled_after_s fn in
  let serve target ~input ~output =
    let ready = "masc-pty-v1\n" in
    let hello = Cstruct.create (String.length ready) in
    bounded (fun () -> Eio.Flow.read_exact input hello);
    if not (String.equal (Cstruct.to_string hello) ready) then raise (End Unavailable);
    check_assignment target;
    phase := Attached;
    send Ready;
    let rec to_guest () =
      let record = Eio.Stream.take writes in
      bounded (fun () -> check target; Eio.Flow.copy_string record output);
      check target;
      writing := false;
      send Written;
      to_guest ()
    in
    let buffer = Cstruct.create 16384 in
    let rec from_guest () =
      match Eio.Flow.single_read input buffer with
      | exception End_of_file -> ()
      | n ->
        check target;
        let received, resolve = Eio.Promise.create () in
        ack := Some resolve;
        send (Output (Cstruct.to_string ~len:n buffer));
        bounded (fun () -> Eio.Promise.await received);
        from_guest ()
    in
    Eio.Fiber.first from_guest to_guest
  in
  let rec heartbeat target () =
    Eio.Time.sleep clock Headers.sse_ping_interval_s;
    if !pong_due then raise (End Stalled);
    check_assignment target;
    pong_due := true;
    send Ping;
    heartbeat target ()
  in
  let run () =
    let target = bounded (fun () -> Eio.Promise.await start) in
    check target;
    Eio.Fiber.first (heartbeat target) (fun () -> launch target (serve target))
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Fiber.yield ();
    let status =
      try Eio.Fiber.first (fun () -> Eio.Promise.await stopped) run with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | End reason -> reason
      | Eio.Time.Timeout -> Stalled
      | exn ->
        Llm_provider.Reserved_exn.reraise_if_reserved exn;
        (* Never put the frame, process diagnostic or user input in a log. *)
        Unavailable
    in
    close status;
    send (Closed status);
    `Stop_daemon);
  receive
;;
