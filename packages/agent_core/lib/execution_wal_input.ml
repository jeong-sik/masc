module Sha256 = Agent_core_sha256

type t =
  { file : Eio.File.ro_ty Eio.Resource.t
  ; limit : int64
  }

let create file ~limit = { file = (file :> Eio.File.ro_ty Eio.Resource.t); limit }
let limit t = t.limit

let check_range t ~offset ~length =
  if offset < 0L || length < 0L || offset > t.limit || length > Int64.sub t.limit offset
  then invalid_arg "Execution_wal_input: read outside the journal prefix"
;;

let read t ~offset length =
  check_range t ~offset ~length:(Int64.of_int length);
  let buffer = Cstruct.create length in
  Eio.File.pread_exact t.file ~file_offset:(Optint.Int63.of_int64 offset) [ buffer ];
  Cstruct.to_string buffer
;;

let sha256 t ~offset ~length =
  check_range t ~offset ~length;
  if Int64.equal length 0L
  then Sha256.(to_raw_string (get empty))
  else (
    let buffer_length =
      if Int64.compare length (Int64.of_int Sys.io_buffer_size) > 0
      then Sys.io_buffer_size
      else Int64.to_int length
    in
    let buffer = Cstruct.create buffer_length in
    let rec read context file_offset remaining =
      if Int64.equal remaining 0L
      then Sha256.(to_raw_string (get context))
      else (
        let chunk_length =
          if Int64.compare remaining (Int64.of_int buffer_length) > 0
          then buffer_length
          else Int64.to_int remaining
        in
        let chunk = Cstruct.sub buffer 0 chunk_length in
        Eio.File.pread_exact
          t.file
          ~file_offset:(Optint.Int63.of_int64 file_offset)
          [ chunk ];
        let context = Sha256.feed_bigstring context (Cstruct.to_bigarray chunk) in
        if Int64.compare remaining (Int64.of_int chunk_length) > 0 then Eio.Fiber.yield ();
        read
          context
          (Int64.add file_offset (Int64.of_int chunk_length))
          (Int64.sub remaining (Int64.of_int chunk_length)))
    in
    read Sha256.empty offset length)
;;
