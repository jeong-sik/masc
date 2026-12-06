(** Pure Read coordinate decoding and slicing of bytes acquired by a filesystem backend.
    This module does not resolve paths, read files, or render prompt guidance. *)

type read_line_window = private
  { start_line : int (* 1-based first line to return *)
  ; max_lines : int option (* cap on returned lines; None = to EOF *)
  }

type coordinate = Offset | Limit

type argument_error =
  | Invalid_integer of { coordinate : coordinate; value : Yojson.Safe.t }
  | Below_one of { coordinate : coordinate; value : int }
  | Not_an_object of Yojson.Safe.t

val of_args : Yojson.Safe.t -> (read_line_window, argument_error) result
(** The only constructor, so [start_line >= 1] holds for every window.
    Only absent coordinates use defaults. JSON integers, including integer
    literals and integral finite numbers, must fit the native index type.
    Present malformed or out-of-range values are errors, never absence. *)

type read_window_slice =
  { window_content : string
  ; returned_lines : int
  ; next_offset : int option
  ; window_truncated : bool
  ; last_line_partial : bool
  }

val slice_read_window :
  window:read_line_window -> first_line:int -> max_bytes:int ->
  scan_complete:bool -> string ->
  (read_window_slice, [ `Offset_beyond_scan ]) result
(** [first_line] identifies the first line in the supplied bytes.
    [scan_complete] proves EOF; a bounded prefix alone cannot do so.
    [Error `Offset_beyond_scan] means the requested line lies beyond a
    prefix whose EOF has not been observed. Byte truncation preserves complete
    lines where available; [last_line_partial] reports a cut inside one line.
    [next_offset] is absent only when the window has reached proven EOF. *)

val slice_read_window_fitting :
  fits:(read_window_slice -> bool) ->
  window:read_line_window -> first_line:int -> max_bytes:int ->
  scan_complete:bool -> string ->
  (read_window_slice, [ `Offset_beyond_scan ]) result
(** {!slice_read_window} cut to the most whole lines of the page at
    [max_bytes] whose slice satisfies [fits]. [fits] sees the slice that would
    be returned, including [next_offset], so the caller can render the whole
    result and compare its size with a ceiling. A slice that fits at
    [max_bytes] is returned unchanged. A slice this function shortens ends on a
    line break, so its [last_line_partial] is false. When no whole-line slice
    fits, or the
    first line alone exceeds [max_bytes], the slice at [max_bytes] is returned
    as {!slice_read_window} gives it. [scan_complete] keeps its meaning for the
    supplied bytes: lines left out are named by [next_offset]. *)
