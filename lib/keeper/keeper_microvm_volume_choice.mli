(** Which work volume an Apple guest of a Keeper starts on, or why it does not
    start yet. Everything is decided from what the caller read: this module runs
    no command and writes nothing.

    The order of the checks is §3.1 of
    docs/rfc/RFC-a-volume-without-a-known-owner-is-not-guessed.md. *)

type claims =
  { paths : string list  (** The workspaces the volume's marker names. *)
  ; departed : string list
      (** Those that said they no longer use the volume. *)
  }

type question =
  | Shared of
      { volume : string
      ; others : string list
      }
      (** The volume has the older name, and these other workspaces may use it. *)
  | Moved of
      { volume : string
      ; from : string
      }
      (** The workspace folder was at [from] when it used the volume. *)
  | Removed_keeper of
      { volume : string
      ; must_copy : bool
      }
      (** A Keeper of this name created at another time used the volume.
          [must_copy]: the folder moved too, so a workspace made at the old path
          would use a volume of that name. *)
  | Copy_unfinished of
      { source : string
      ; copy : string  (** The one destination the operator is being asked about. *)
      ; source_present : bool
      ; can_keep : bool
      }
  | Missing of { volume : string }
      (** The Keeper used this volume, and it is not there. When the operator
          puts it back, the next boot uses it without an answer. *)

type decision =
  | Use of string
  | Make of string  (** An empty volume that is not there yet. *)
  | Ask of question
  | Unknown of string  (** What decides could not be read. Not an answer. *)

val answers : question -> Keeper_microvm_volume_record.answer list
(** What the operator can answer. {!Keeper_microvm_volume_record.Start_empty} is
    always one of them. *)

val source : question -> string
(** The volume the question is about. *)

val new_volume :
  base_path:string ->
  keeper_name:string ->
  listed:string list ->
  (string, string) result
(** The name for a new empty volume: this workspace's own, or the first numbered
    one that is not on disk. *)

val decide :
  base_path:string ->
  keeper_name:string ->
  created_at:string ->
  record:(Keeper_microvm_volume_record.t option, string) result ->
  listed:(string list, string) result ->
  legacy_claims:(unit -> (claims, string) result) ->
  decision
(** [listed] is every Apple volume of this machine. [legacy_claims] reads the
    marker of the volume with the older name, and is called only when the answer
    depends on it: reading it starts a helper container. *)
