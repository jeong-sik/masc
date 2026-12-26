(** Exact output alongside the process runner's bounded previews.
    One capture belongs to one actual process attempt. Named files remain
    owned by the caller. Temporary stdout never publishes a path. *)

type source =
  | Complete_file of { path : string; byte_length : int }
  | Redirected_file of { path : string; byte_length : int }
      (** The complete capture was delivered to a separate destination.
          [path] still identifies the private source for release. There
          are no bytes left to publish from this stream. *)
  | Incomplete_file of { path : string; byte_length : int }
  | Capture_failed of { path : string option; message : string; limit_exceeded : bool }

type files = { stdout : source; stderr : source }
type stream = Stdout | Stderr
type t

val with_capture :
  ?stdout_limit:int -> ?stderr_limit:int -> capture_dir:string -> (t -> 'a) -> 'a * files
(** Create fresh 0600 stream files below [capture_dir], creating that
    directory lazily. Close descriptors on every exit, including cancellation.
    When [f] raises, remove the files, whose names nobody learns, and let the
    exception through. File I/O errors and an optional per-stream byte limit become
    [Capture_failed] and never prevent [f] from running or the pipe draining.
    Limits must be nonnegative; the default leaves a stream unbounded.
    The caller must eventually publish or remove the returned files. *)

val remove : files -> unit
(** Remove the files of a capture that nobody will publish, also when the
    calling fiber is cancelled. A file that cannot be removed is logged and
    left behind. *)

module Checked_file : sig
  type t

  val with_open : ?expected_bytes:int -> string -> (t -> 'a) -> 'a
  (** Open a regular file once and check the optional EOF count. The
      descriptor is valid only inside the callback. This and {!copy} are
      synchronous operations for a blocking I/O worker. *)

  val aliases : t -> Unix.file_descr -> bool
  (** Compare device and inode on the two open descriptors. *)

  val copy : t -> (string -> unit) -> unit
  (** Emit the original extent once in bounded chunks. A short read,
      a change in size, or a change in file metadata raises [Sys_error]. *)
end

type stdout_error =
  | Stdout_incomplete
  | Stdout_limit_exceeded
  | Stdout_unavailable
  | Stdout_io_failed of Unix.error option
  | Stdout_length_mismatch

val stdout_error_message : stdout_error -> string
(** Safe to display. No command, file path or captured bytes. *)

val with_stdout_bytes :
  ?stdout_limit:int -> capture_dir:string -> (t -> 'a) -> 'a * (string, stdout_error) result
(** Return stdout only after confirmed EOF. Ignore stderr while the runner
    still drains both pipes. Keep up to one I/O block in memory during the
    run and spill larger payloads to a private descriptor unlinked before
    the first write under an existing [capture_dir]. Never create or remove
    the parent. Release the descriptor on every exit, including cancellation.
    A nonnegative [stdout_limit] is inclusive. Exceeding it invalidates the
    result and stops storage while the runner continues to drain both streams.
    Without it the caller must bound production for a single OCaml string. *)

val with_reserved_stdout_bytes :
  ?stdout_limit:int -> capture_dir:string -> (t -> 'a) ->
  ('a * (string, stdout_error) result, stdout_error) result
(** As {!with_stdout_bytes}, reserving an unlinked private descriptor before
    invoking [f]. The outer error means that [f] did not run. Use this when
    availability of temporary storage is a prerequisite for an effect. *)

val append : t -> stream:stream -> string -> unit
(** Preserve a raw pipe chunk. I/O failure is sticky, and does not raise into
    the child runner or stop pipe draining. Each stream has one producer. *)

val end_of_stream : t -> stream:stream -> unit
(** Record an observed pipe EOF. In file mode close that stream. Only
    successful close after this call can produce [Complete_file]. *)

val unavailable : t -> message:string -> unit
(** Record that execution switched to a path without authoritative chunk/EOF
    delivery, such as completion-captured Unix fallback. Never label its
    retained previews or any earlier attempt's bytes complete. *)
