(* Retain each byte once. The head grows until it fills. Only subsequent
   bytes need the ring. Reads of the last [tail_cap] bytes can span both. *)
type t = {
  head_cap : int;
  tail_cap : int;
  mutable prefix : Buffer.t option;
  mutable ring : bytes;
  mutable total : int;
}

let create ~head_cap ~tail_cap =
  if head_cap < 0 || tail_cap < 0 || tail_cap > Sys.max_string_length then
    invalid_arg "Exec_buffer.create: invalid capture bounds";
  { head_cap; tail_cap; prefix = None; ring = Bytes.empty; total = 0 }

let total_bytes t = t.total
let head_length t = min t.total t.head_cap
let overflow t = t.total - head_length t
let ring_length t = min (overflow t) t.tail_cap
let bytes_dropped t = overflow t - ring_length t

let add_bytes t buf off len =
  if off < 0 || len < 0 || len > Bytes.length buf - off then
    invalid_arg "Exec_buffer.add_bytes: out-of-range slice";
  let take = min len (t.head_cap - head_length t) in
  if take > 0 then (
    let prefix =
      match t.prefix with
      | Some buffer -> buffer
      | None ->
        let buffer = Buffer.create take in
        t.prefix <- Some buffer;
        buffer
    in
    Buffer.add_subbytes prefix buf off take);
  let extra = len - take in
  let keep = min extra t.tail_cap in
  if keep > 0 then (
    if Bytes.length t.ring = 0 then t.ring <- Bytes.create t.tail_cap;
    (* Skip even a multi-wrap prefix without copying it. The stream
       position after the head determines every ring offset. *)
    let pos = (overflow t + extra - keep) mod t.tail_cap in
    let src = off + len - keep in
    let first = min keep (t.tail_cap - pos) in
    Bytes.blit buf src t.ring pos first;
    if first < keep then Bytes.blit buf (src + first) t.ring 0 (keep - first));
  t.total <- t.total + len

let add_string t s =
  add_bytes t (Bytes.unsafe_of_string s) 0 (String.length s)

let head t = match t.prefix with None -> "" | Some buffer -> Buffer.contents buffer

(* Append the occupied ring in stream order to the requested suffix of
   the head. With full coverage this also renders the whole stream. *)
let contents t ~from_head =
  let count = ring_length t in
  let out = Bytes.create (from_head + count) in
  (match t.prefix with
   | Some buffer when from_head > 0 ->
     Buffer.blit buffer (head_length t - from_head) out 0 from_head
   | None | Some _ -> ());
  if count > 0 then (
    let start = bytes_dropped t mod t.tail_cap in
    let first = min count (t.tail_cap - start) in
    Bytes.blit t.ring start out from_head first;
    if first < count then Bytes.blit t.ring 0 out (from_head + first) (count - first));
  Bytes.unsafe_to_string out

let tail t =
  contents t ~from_head:(min t.total t.tail_cap - ring_length t)

let truncation_marker dropped = Printf.sprintf "\n...(truncated %d bytes)...\n" dropped

let max_render_bytes ~head_cap ~tail_cap =
  let marker = String.length (truncation_marker max_int) in
  if head_cap < 0 || tail_cap < 0 || tail_cap > max_int - marker
     || head_cap > max_int - marker - tail_cap then
    invalid_arg "Exec_buffer.max_render_bytes: invalid capture bounds";
  head_cap + tail_cap + marker

let render t =
  if t.total <= t.head_cap then head t
  else if bytes_dropped t = 0 then contents t ~from_head:(head_length t)
  else
    (* Both cuts sit mid-stream, so either can land inside a character.
       The split bytes go into the marker's count with the dropped ones. *)
    let prefix_len = head_length t in
    (* Inspect the last character in place of materializing a second
       copy of the whole prefix just to decide where to cut it. *)
    let head_split =
      match t.prefix with
      | None -> 0
      | Some buffer ->
        let lookback = min prefix_len Uchar.max_utf_8_decode_length in
        let last = Buffer.sub buffer (prefix_len - lookback) lookback in
        lookback - String.length (String_util.utf8_complete_prefix last)
    in
    let tail_raw = tail t in
    let tail_s =
      String_util.utf8_suffix ~max_bytes:(String.length tail_raw) tail_raw
    in
    let tail_split = String.length tail_raw - String.length tail_s in
    let marker = truncation_marker (bytes_dropped t + head_split + tail_split) in
    let prefix_len = prefix_len - head_split in
    let after_marker = prefix_len + String.length marker in
    let out = Bytes.create (after_marker + String.length tail_s) in
    (match t.prefix with
     | Some buffer -> Buffer.blit buffer 0 out 0 prefix_len
     | None -> ());
    Bytes.blit_string marker 0 out prefix_len (String.length marker);
    Bytes.blit_string tail_s 0 out after_marker (String.length tail_s);
    Bytes.unsafe_to_string out
