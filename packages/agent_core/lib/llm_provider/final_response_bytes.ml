module Response_io = Cohttp.Response.Private.Make (Cohttp_eio.Private.IO)

type state =
  | Before_final_head
  | From_final_head of Cstruct.t (* read from the connection, not yet passed up *)

type t =
  { read : Cstruct.t -> int
  ; mutable state : state
  }

let create read = { read; state = Before_final_head }

let is_interim response =
  match Http.Response.status response with
  | `Switching_protocols -> false
  | status ->
    let code = Http.Status.to_int status in
    code >= 100 && code < 200
;;

let max_head_bytes = 256 * 1024
let max_interim_responses = 16

(* A final head that is cut short, and bytes that are not HTTP, are passed
   up as they arrived: cohttp-eio reads them again and reports them as it
   did before. After an interim head that is cut short nothing is left to
   pass up, and cohttp-eio meets the end of file. *)
let read_to_final_head read =
  let pulled = Buffer.create 0 in
  let module Pulled = struct
    type t = unit

    let read_methods = []

    let single_read () buffer =
      let count = read buffer in
      if Buffer.length pulled + count > max_head_bytes
      then raise (Http_error.Response_head_too_large { limit_bytes = max_head_bytes });
      Buffer.add_string pulled (Cstruct.to_string ~len:count buffer);
      count
    ;;
  end
  in
  let source = Eio.Resource.T ((), Eio.Flow.Pi.source (module Pulled)) in
  let input = Eio.Buf_read.of_flow ~max_size:max_head_bytes source in
  let rec final_head_offset ~interim_count () =
    let offset = Eio.Buf_read.consumed_bytes input in
    match Response_io.read input with
    | `Ok response when is_interim response ->
      if interim_count >= max_interim_responses
      then raise (Http_error.Too_many_interim_responses { limit = max_interim_responses })
      else final_head_offset ~interim_count:(interim_count + 1) ()
    | `Ok _ | `Eof | `Invalid _ -> offset
    | exception Eio.Buf_read.Buffer_limit_exceeded ->
      raise (Http_error.Response_head_too_large { limit_bytes = max_head_bytes })
  in
  let offset = final_head_offset ~interim_count:0 () in
  Cstruct.of_string ~off:offset (Buffer.contents pulled)
;;

let single_read t buffer =
  let pulled =
    match t.state with
    | Before_final_head -> read_to_final_head t.read
    | From_final_head pulled -> pulled
  in
  if Cstruct.is_empty pulled
  then (
    t.state <- From_final_head pulled;
    t.read buffer)
  else (
    let count = min (Cstruct.length pulled) (Cstruct.length buffer) in
    Cstruct.blit pulled 0 buffer 0 count;
    t.state <- From_final_head (Cstruct.shift pulled count);
    count)
;;
