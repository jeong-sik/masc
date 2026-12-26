type closed =
  | Peer_closed
  | Frame_refused of string

let closed_to_string = function
  | Peer_closed -> "the peer closed the connection"
  | Frame_refused detail -> "the peer sent no message of this wire: " ^ detail

type greeting =
  | Same_wire
  | Other_wire of string
  | No_greeting of closed

type flow = Flow : [> [> `Generic ] Eio.Net.stream_socket_ty ] Eio.Resource.t -> flow

type ('out, 'in_) t =
  { flow : flow
  ; outgoing : 'out Eio.Stream.t  (** Unbounded, so a sender never waits. *)
  ; encode : 'out -> Yojson.Safe.t
  ; decode : Yojson.Safe.t -> ('in_, string) result
  }

let length_bytes = 4

let guarded run =
  match run () with
  | value -> Ok value
  | exception End_of_file -> Error Peer_closed
  | exception Eio.Io (Eio.Net.E (Eio.Net.Connection_reset _), _) -> Error Peer_closed

let read_exactly (Flow flow) length =
  let buffer = Cstruct.create length in
  Eio.Flow.read_exact flow buffer;
  Cstruct.to_string buffer

let greet flow =
  let mine = Keeper_process_wire_digest.value in
  let exchanged =
    guarded (fun () ->
      Eio.Flow.copy_string mine flow;
      read_exactly (Flow flow) (String.length mine))
  in
  match exchanged with
  | Error closed -> No_greeting closed
  | Ok peer when String.equal peer mine -> Same_wire
  | Ok peer -> Other_wire peer

let make flow encode decode =
  { flow = Flow flow; outgoing = Eio.Stream.create max_int; encode; decode }

let keeper_end flow =
  make flow Keeper_process_wire.to_server_to_yojson Keeper_process_wire.to_keeper_of_yojson

let server_end flow =
  make flow Keeper_process_wire.to_keeper_to_yojson Keeper_process_wire.to_server_of_yojson

let send t message = Eio.Stream.add t.outgoing message

let write_frame t message =
  let body = Yojson.Safe.to_string (t.encode message) in
  let header = Bytes.create length_bytes in
  Bytes.set_int32_be header 0 (Int32.of_int (String.length body));
  let (Flow flow) = t.flow in
  guarded (fun () -> Eio.Flow.write flow [ Cstruct.of_bytes header; Cstruct.of_string body ])

let rec write_all t =
  match write_frame t (Eio.Stream.take t.outgoing) with
  | Ok () -> write_all t
  | Error closed -> closed

let receive t =
  let frame =
    guarded (fun () ->
      let header = read_exactly t.flow length_bytes in
      let length = Int32.to_int (String.get_int32_be header 0) in
      if length < 0 then None else Some (read_exactly t.flow length))
  in
  match frame with
  | Error _ as closed -> closed
  | Ok None -> Error (Frame_refused "a negative frame length")
  | Ok (Some body) ->
    (match Yojson.Safe.from_string body with
     | exception Yojson.Json_error detail -> Error (Frame_refused detail)
     | json -> Result.map_error (fun detail -> Frame_refused detail) (t.decode json))

let run t ~receive:take =
  let rec read_all () =
    match receive t with
    | Ok message ->
      take message;
      read_all ()
    | Error closed -> closed
  in
  Eio.Fiber.first read_all (fun () -> write_all t)

let run_out t =
  let rec drop () =
    match guarded (fun () -> read_exactly t.flow 1) with
    | Ok (_ : string) -> drop ()
    | Error closed -> closed
  in
  ignore (Eio.Fiber.first drop (fun () -> write_all t) : closed)
