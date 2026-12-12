module Sha256 = Agent_core_sha256

type window =
  { bytes : Cstruct.t
  ; mutable start : int64
  ; mutable valid : int
  }

type t =
  { file : Eio.File.ro_ty Eio.Resource.t
  ; limit : int64
  ; window : window option
  }

let create file ~limit =
  { file = (file :> Eio.File.ro_ty Eio.Resource.t); limit; window = None }
;;

let for_scan file ~limit =
  let capacity = Int64.to_int (Int64.min (Int64.of_int Sys.io_buffer_size) limit) in
  let window = { bytes = Cstruct.create capacity; start = 0L; valid = 0 } in
  { (create file ~limit) with window = Some window }
;;

let limit t = t.limit

let check_range t ~offset ~length =
  if offset < 0L || length < 0L || offset > t.limit || length > Int64.sub t.limit offset
  then invalid_arg "Execution_wal_input: read outside the journal prefix"
;;

let direct t ~offset length =
  let buffer = Cstruct.create length in
  Eio.File.pread_exact t.file ~file_offset:(Optint.Int63.of_int64 offset) [ buffer ];
  Cstruct.to_string buffer
;;

let window_position window offset =
  let delta = Int64.sub offset window.start in
  if delta >= 0L && delta < Int64.of_int window.valid
  then Int64.to_int delta
  else window.valid
;;

let buffered_suffix t ~offset =
  match t.window with
  | None -> ""
  | Some window ->
    let pos = window_position window offset in
    if pos = window.valid
    then ""
    else Cstruct.to_string ~off:pos ~len:(window.valid - pos) window.bytes
;;

let read_window t window ~offset length =
  Eio.Fiber.check ();
  let pos = window_position window offset in
  let available = window.valid - pos in
  if length <= available
  then Cstruct.to_string ~off:pos ~len:length window.bytes
  else (
    (* A header or body can straddle windows. Keep its prefix and fetch
       just the missing bytes. A failed refill must leave no valid range. *)
    let capacity = Int64.of_int (Cstruct.length window.bytes) in
    let span = Int64.to_int (Int64.min capacity (Int64.sub t.limit offset)) in
    window.valid <- 0;
    if available > 0 then Cstruct.blit window.bytes pos window.bytes 0 available;
    let next = Int64.add offset (Int64.of_int available) in
    Eio.File.pread_exact
      t.file
      ~file_offset:(Optint.Int63.of_int64 next)
      [ Cstruct.sub window.bytes available (span - available) ];
    window.start <- offset;
    window.valid <- span;
    Cstruct.to_string ~off:0 ~len:length window.bytes)
;;

let read t ~offset length =
  check_range t ~offset ~length:(Int64.of_int length);
  match t.window with
  | Some window when length <= Cstruct.length window.bytes ->
    read_window t window ~offset length
  | None | Some _ -> direct t ~offset length
;;

(* The header read can already contain the start of a large payload.
   Retire the window and hash that prefix before reusing the buffer for
   the rest of this pass. The decoder's second read stays direct. *)
let checksum_buffer t ~offset ~length =
  match t.window with
  | Some window when length > Int64.of_int (Cstruct.length window.bytes) ->
    Eio.Fiber.check ();
    let pos = window_position window offset in
    let available = window.valid - pos in
    window.valid <- 0;
    let context =
      if available = 0
      then Sha256.empty
      else (
        let prefix = Cstruct.sub window.bytes pos available in
        Sha256.feed_bigstring Sha256.empty (Cstruct.to_bigarray prefix))
    in
    window.bytes, context, Int64.of_int available
  | None | Some _ ->
    let size = Int64.min length (Int64.of_int Sys.io_buffer_size) in
    Cstruct.create (Int64.to_int size), Sha256.empty, 0L
;;

let sha256 t ~offset ~length =
  check_range t ~offset ~length;
  if Int64.equal length 0L
  then Sha256.(to_raw_string (get empty))
  else (
    let buffer, context, covered = checksum_buffer t ~offset ~length in
    let buffer_length = Cstruct.length buffer in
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
    read context (Int64.add offset covered) (Int64.sub length covered))
;;
