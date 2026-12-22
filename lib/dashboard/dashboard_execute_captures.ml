module Ring = Masc_byte_ring

let task_limit = 50
let stream_limit = 256 * 1024

type 'a summary = {
  latest : 'a option;
  task_count : int;
  since_stdout : int;
  since_stderr : int;
  bytes_dropped_stdout : int;
  bytes_dropped_stderr : int;
}

type 'a t = {
  lengths : (int * int) Queue.t;
  stdout : Ring.t;
  stderr : Ring.t;
  mutable current : 'a summary;
}

let empty =
  { latest = None; task_count = 0; since_stdout = 0; since_stderr = 0;
    bytes_dropped_stdout = 0; bytes_dropped_stderr = 0 }

let create () =
  { lengths = Queue.create (); stdout = Ring.create (); stderr = Ring.create ();
    current = empty }

let summary t = t.current

(* Both cuts can only move forward in the original byte stream: appending
   advances the byte window and expiring a task advances the task window.
   A continuation byte skipped at either cut can never be needed again.
   The ring copies only the bounded suffix and never owns an input string. *)
let update ring total text =
  Ring.append ring ~limit:stream_limit (Bytes.unsafe_of_string text)
    ~pos:0 ~len:(String.length text);
  Ring.keep_suffix ring ~max_bytes:total ~skip:Utf8_boundary.is_continuation;
  total - Ring.length ring

let append t ~latest ~stdout ~stderr =
  let out, err = String.length stdout, String.length stderr in
  let old_out, old_err =
    if Queue.length t.lengths = task_limit then Queue.pop t.lengths else 0, 0 in
  Queue.push (out, err) t.lengths;
  let since_stdout = t.current.since_stdout - old_out + out
  and since_stderr = t.current.since_stderr - old_err + err in
  let bytes_dropped_stdout = update t.stdout since_stdout stdout in
  let bytes_dropped_stderr = update t.stderr since_stderr stderr in
  t.current <-
    { latest = Some latest; task_count = Queue.length t.lengths;
      since_stdout; since_stderr; bytes_dropped_stdout; bytes_dropped_stderr }
