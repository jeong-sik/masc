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
  ; sending : Eio.Mutex.t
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
  { flow = Flow flow; sending = Eio.Mutex.create (); encode; decode }

let keeper_end flow =
  make flow Keeper_process_wire.to_server_to_yojson Keeper_process_wire.to_keeper_of_yojson

let server_end flow =
  make flow Keeper_process_wire.to_keeper_to_yojson Keeper_process_wire.to_server_of_yojson

let send t message =
  let body = Yojson.Safe.to_string (t.encode message) in
  let header = Bytes.create length_bytes in
  Bytes.set_int32_be header 0 (Int32.of_int (String.length body));
  let (Flow flow) = t.flow in
  Eio.Mutex.use_ro t.sending (fun () ->
    Eio.Cancel.protect (fun () ->
      guarded (fun () ->
        Eio.Flow.write flow [ Cstruct.of_bytes header; Cstruct.of_string body ])))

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
