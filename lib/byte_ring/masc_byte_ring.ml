type t = {
  mutable data : bytes;
  mutable start : int;
  mutable length : int;
}

let create ?(capacity = 0) () =
  let data = if capacity = 0 then Bytes.empty else Bytes.create capacity in
  { data; start = 0; length = 0 }
let length t = t.length

let clear t ~release =
  t.start <- 0;
  t.length <- 0;
  if release then t.data <- Bytes.empty

let blit t dst pos =
  if pos < 0 || pos > Bytes.length dst - t.length then
    invalid_arg "Masc_byte_ring.blit: destination too small";
  let first = min t.length (Bytes.length t.data - t.start) in
  Bytes.blit t.data t.start dst pos first;
  if first < t.length then Bytes.blit t.data 0 dst (pos + first) (t.length - first)

let contents t =
  let snapshot = Bytes.create t.length in
  blit t snapshot 0;
  (* Only the fresh copy is transferred. The ring keeps its own bytes. *)
  Bytes.unsafe_to_string snapshot

(* Cursor plus one retained span is always less than two capacities. *)
let wrap n cap = if n < cap then n else n - cap

let keep_suffix t ~max_bytes ~skip =
  if max_bytes < 0 then invalid_arg "Masc_byte_ring.keep_suffix: negative limit";
  let cap = Bytes.length t.data in
  let rec first offset =
    if offset < t.length && skip (Bytes.get t.data (wrap (t.start + offset) cap))
    then first (offset + 1)
    else offset in
  let drop = first (max 0 (t.length - max_bytes)) in
  t.length <- t.length - drop;
  t.start <- if t.length = 0 then 0 else wrap (t.start + drop) cap

let append t ~limit src ~pos ~len =
  if limit < 0 || limit > Sys.max_string_length then
    invalid_arg "Masc_byte_ring.append: invalid limit";
  if pos < 0 || len < 0 || pos > Bytes.length src - len then
    invalid_arg "Masc_byte_ring.append: invalid slice";
  if limit = 0 then clear t ~release:true
  else (
    let cap = Bytes.length t.data in
    let incoming = min len limit in
    let old = min t.length (limit - incoming) in
    let needed = old + incoming in
    (* Discard the oldest bytes by advancing the cursor. Even one input
       many times larger than the limit is copied only from its tail. *)
    t.start <- if old = 0 then 0 else wrap (t.start + t.length - old) cap;
    t.length <- old;
    if needed > cap || cap > limit then (
      let next = if cap > limit then needed else min limit (max needed (2 * cap)) in
      let data = Bytes.create next in
      blit t data 0;
      t.data <- data;
      t.start <- 0);
    if incoming > 0 then (
      let cap = Bytes.length t.data in
      let at = wrap (t.start + old) cap in
      let src_pos = pos + len - incoming in
      let first = min incoming (cap - at) in
      Bytes.blit src src_pos t.data at first;
      if first < incoming then Bytes.blit src (src_pos + first) t.data 0 (incoming - first));
    t.length <- needed)
