(** File destinations in a sandbox whose process descriptors are owned by
    a separate runner. *)

val deliver :
  stdout_to:Process_eio.output_destination ->
  stderr_to:Process_eio.output_destination ->
  stdout:string ->
  stderr:string ->
  output_files:Process_output_capture.files option ->
  (string * string * Process_output_capture.files option, string) result
(** Check both sources and open both destinations before truncating either.
    When a capture exists, only its complete bytes may go to a file.
    The runner supplies separate streams. Delivery writes stdout first, then
    stderr. As on the host, independent file opens have separate offsets
    even for hard links. A non-appending stderr overwrites the prefix of
    stdout on the same file. There is no record of child write interleaving.
    Unredirected streams keep their preview and source. A later I/O failure
    can leave a partial write. The command must not be resubmitted. *)
