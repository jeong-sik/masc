(** The end of a private JSONL log: one row read there, and rows appended there
    by a writer that says which end it read.

    Raises what {!Fs_compat.read_private_jsonl_window_locked_result} and
    {!Fs_compat.append_private_jsonl_durable_locked_at_end_offset_result}
    raise. *)

val window :
  string ->
  from:int ->
  previous_row_wanted:Fs_compat.Private_jsonl_window.previous_row_wanted ->
  (Fs_compat.Private_jsonl_window.t, string) result
(** At most one row from [from], under the store's lock. *)

type append_error =
  | End_moved of
      { expected : int
      ; actual : int
      }
      (** The file does not end where the writer read its end. [expected] and
          [actual] are equal when the file ends there in a fragment. *)
  | Directory_unavailable of
      { path : string
      ; detail : string
      }
  | Write_failed of
      { path : string
      ; detail : string
      }

val append :
  ?validate_last_row:(string option -> (unit, string) result) ->
  string ->
  at_end:int ->
  string ->
  (int, append_error) result
(** Makes the directory and appends the rows, each ending in ['\n'], in one
    durable write. The answer is the file's new end. *)
