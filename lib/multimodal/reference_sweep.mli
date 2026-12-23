(** Deletes the files of one directory that nothing refers to any more, in two
    passes.

    One complete pass over the entries gives the candidates, the entries that
    are not live. They are saved in a snapshot beside the entries, and only an
    entry that was already a candidate in the pass before is deleted. One that
    stops being referred to and comes back within a pass is therefore kept.

    An unknown is where a live entry would hide. A symlink, an unreadable entry
    or snapshot, or an entry whose liveness cannot be told ends the pass before
    anything is deleted. *)

type error =
  | Invalid_store_root of
      { dir : string
      ; detail : string
      }
  | Entry_unreadable of
      { name : string
      ; detail : string
      }  (** The entry, or whether something refers to it. *)
  | Snapshot_read_failed of { detail : string }
  | Snapshot_write_failed of { detail : string }
  | Delete_failed of
      { name : string
      ; detail : string
      }

val error_to_string : store:string -> error -> string
(** [store] names what the directory holds, at the start of the sentence. *)

type report =
  { scanned : int  (** Entries seen in the directory. *)
  ; live : int  (** Entries something still refers to. *)
  ; candidates_recorded : int  (** Entries recorded for the next pass. *)
  ; deleted : int  (** Entries deleted: candidates of the pass before too. *)
  ; reclaimed_bytes : Int64.t
  ; remaining_count : int
  ; remaining_bytes : Int64.t
  }

val root_is_directory : string -> (bool, error) result
(** [false] when nothing is there. A symlink is refused, not followed. *)

val run :
  snapshot:string ->
  is_entry:(string -> bool) ->
  is_live:(string -> (bool, string) result) ->
  dir:string ->
  (report, error) result
(** Sweep [dir]. [is_entry] tells the store's own file names; everything else
    in the directory is left alone. [snapshot] is the candidate file's name,
    which must not be an entry's. An absent [dir] is an empty report. *)
