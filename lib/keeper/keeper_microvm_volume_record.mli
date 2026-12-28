(** Which Apple work volume a Keeper last used in this workspace, kept in
    [.masc/microvm/volumes/apple_container/<keeper>.json]. Choosing a volume,
    boot and removal read it, so that a new Keeper does not start on the files
    a removed Keeper of its name left behind.

    Decisions: docs/rfc/RFC-a-volume-without-a-known-owner-is-not-guessed.md. *)

type state =
  | Making
      (** An empty volume of this name is to be made. No Keeper started on it
          here, though a version that does not read the record may have. *)
  | In_use

type used =
  { volume : string
  ; keeper_created_at : string
  ; state : state
  }

type answer =
  | Copy
  | Start_empty
  | Keep  (** Stay on the volume as it is. *)

val answer_to_string : answer -> string

type chosen =
  { answer : answer
  ; at : string
  }

type leaving =
  { old_volume : string
  ; because : chosen
  }

type removal =
  | Settled
  | Unfinished
      (** A Keeper of this name was removed, and its volumes are not dealt with
          yet. [used] is the volume it last used, or [None] when no boot had
          recorded one. *)

type leftover_kind =
  | Superseded
      (** A Keeper of this name used it before, and a new one does not start
          on it. *)
  | Partial_copy  (** A copy that did not finish. No Keeper started on it. *)
  | Removed_keeper_legacy
      (** The volume of the older name, which was there when a Keeper of this
          name was removed. Another workspace may use it too. *)

type leftover =
  { left_volume : string
  ; kind : leftover_kind
  ; origin_gone : bool
      (** The operator said that no workspace comes back to the path the volume
          was made at. Without it a path with no folder may be a disk that is not
          attached. *)
  }

type t =
  { workspace : string  (** The folder's path when the record was written. *)
  ; earlier_paths : string list
      (** Where the folder was before. A volume's name carries only a hash of the
          path it was made at, and this says which path that is. *)
  ; used : used option
  ; copying_to : string option
      (** The copy being made of [used]. [used] stays the volume copied from
          until the copy is checked, so a version that does not read this field
          starts on the original and not on half a copy. *)
  ; copy_while_working : bool
      (** The Keeper worked on [used] when the operator chose the copy, so it goes
          on there when the copy stops. Otherwise it waits for an answer. *)
  ; chosen : chosen option  (** [None] when nothing was asked about [used]. *)
  ; shared_with : string list
      (** The workspaces the operator was warned about when they answered
          {!Keep} for a volume of the older name. *)
  ; leaving : leaving option
      (** The volume of the older name this workspace no longer uses, while the
          volume does not say so yet. *)
  ; removal : removal
  ; leftovers : leftover list
  }

val workspace_of : base_path:string -> string
(** The path a record written now names. *)

val path : base_path:string -> keeper_name:string -> string

val recorded_keepers : base_path:string -> (string list, string) result
(** The distinct Keeper names with a primary or preservation file. An absent
    directory is empty. An unreadable directory is an error. Use {!load} to
    decide whether a Keeper's record is readable. *)

val load : base_path:string -> keeper_name:string -> (t option, string) result
(** [Ok None] only when both files are absent. A lone [.kept] is evidence
    of a write, never enough to reconstruct the last committed decision.

    The first version of the record starts a Keeper on another volume than its
    copy and drops the fields it does not know. After such a version ran, the
    Keeper is back on the volume it had here, and the one used meanwhile is a
    leftover. In a copy of another folder it had none here, and stays on the one
    used meanwhile. *)

val load_with_primary_volume :
  base_path:string -> keeper_name:string -> (t option * string option, string) result
(** The result of {!load} and the volume in the primary file's [used] field,
    read from the same primary snapshot. A downgraded workspace may still use
    that volume when [load] recovers a different selection from [.kept]. *)

val require_current :
  base_path:string -> keeper_name:string -> expected:t option -> (unit, string) result
(** Recheck the decision after an external command, before acting on a
    volume. [None] requires that there still be no record. *)

val current_copy :
  base_path:string -> keeper_name:string -> expected:t -> (t, string) result
(** Read the same pending copy after a command. Only leftovers other than the
    source and destination may have changed. Pass the returned record to
    {!update} so those changes survive publication. *)

val update :
  base_path:string -> keeper_name:string -> ?expected:t option -> (t option -> t option) ->
  (unit, string) result
(** Reads, changes and writes the record, or writes nothing when it stays the
    same. With [expected], refuses the change if the read no longer matches
    the decision. A record with no volume in it is deleted. *)

val of_this_folder : base_path:string -> t option -> t option
(** [None] for a record that came with a copy of another folder: its path is
    not this one, and another folder still stands there. A moved folder keeps
    its record. *)

val names : t option -> volume:string -> bool
(** Whether the record knows of [volume], whatever it says about it. *)

val require_listed_work_volumes :
  base_path:string -> keeper_name:string -> listed:string list -> t option ->
  (unit, string) result
(** Every numbered work volume and copy in this workspace's listing must
    appear in its record. Otherwise the default may be a preserved original.
    Use the local record returned by {!of_this_folder}. *)

type at_path =
  | No_folder
  | This_folder  (** This workspace, by that path or a link there. *)
  | Another_folder
  | Not_known of string  (** The path could not be looked at. *)

val at_path : base_path:string -> string -> at_path

val path_of_volume : base_path:string -> t option -> volume:string -> string option
(** The path of this workspace that [volume] was made at: the present one or an
    earlier one. [None] when its name carries no path, or one the record does not
    know. *)

val left_by_removed_keeper : t option -> volume:string -> bool

val left_behind : t option -> volume:string -> bool
(** Whether [volume] is on the list of leftovers, of either kind. *)

val withheld : t option -> volume:string -> bool
(** Whether a Keeper must not start on [volume]: it is {!left_behind}, or a
    removal is not finished and any volume may be the removed Keeper's. *)

val last_in_use : base_path:string -> t option -> string option
(** The work volume recorded as [In_use] in this workspace. A [Making]
    record can precede the creation of the volume. *)

val recorded_numbered : base_path:string -> keeper_name:string -> t option -> string option
(** The volume last used, when it is a numbered one of this workspace, made
    empty or as a copy. Only the record says which number a Keeper uses. *)

val partial_copies : t option -> string list
(** Copies that did not finish, the one being made included. *)

type previous_keeper =
  | Nothing_left
  | Removal_given_up
      (** The Keeper marked as removed is this one: its removal stopped before
          the Keeper was gone. The volume it last used is still its own. *)
  | Removal_unfinished
      (** A volume of this workspace may hold the removed Keeper's files. It may
          also hold a later Keeper's: a version that does not read the record
          starts a new Keeper on it. *)
  | Record_not_marked of string
      (** The volume a Keeper created at another time last used. It was removed
          without marking the record: the write failed, or an older version
          removed it. *)

val previous_keeper : base_path:string -> created_at:string -> t option -> previous_keeper
(** What an earlier Keeper of this name left for the one created at
    [created_at]. An unfinished removal is [Nothing_left] after the folder
    moved: another workspace may stand at the old path and use a volume of
    that name. *)

(** {1 Changes} *)

val in_use :
  base_path:string -> created_at:string -> volume:string -> legacy_work:string -> t option -> t

val check_destination : source:string -> copy:string -> (unit, string) result
(** A retry may remove its old destination. It must never be the source.
    The reader, writer and both copy paths enforce this before any cleanup. *)

val copying :
  base_path:string ->
  created_at:string ->
  source:string ->
  copy:string ->
  given_up:bool ->
  at:string ->
  t option ->
  (t, string) result
(** [copy] is to be made from [source], which stays the volume last used. The
    answer {!Copy} counts as carried out from here: when the copy stops, the
    operator is asked anew and it does not start over by itself.
    [given_up]: the unfinished copy the record names is kept on the list of
    leftovers, not replaced. [Error] for identical endpoints, when the record
    names a different source, or when removal of another Keeper is unfinished. *)

val copying_while_working : t -> t
(** What {!copying} returned, for a Keeper that could work without the copy. *)

type stopped_copy =
  { copy : string
  ; working_on : string  (** The volume the Keeper goes on with. *)
  }

val stopped_while_working :
  base_path:string -> created_at:string -> t option -> stopped_copy option
(** The copy that is named as being made although the Keeper can go on without
    it. When no copy is running, it stopped. *)

val copy_given_up : t option -> t option
(** The copy the record names did not finish. It goes on the list of leftovers. *)

val copied :
  base_path:string -> created_at:string -> copy:string -> legacy_work:string -> at:string ->
  t option -> t
(** [copy] is checked and in use. The volume it was made from goes on the list
    of leftovers, or is {!t.leaving} when it has the older name. *)

val partial_copy_left : base_path:string -> copy:string -> t option -> t
(** [copy] did not finish, and the record does not name it. *)

val starting_empty :
  base_path:string ->
  created_at:string ->
  source:string option ->
  volume:string ->
  legacy_work:string ->
  at:string ->
  t option ->
  t
(** The operator answered {!Start_empty}: [volume] is to be made. [source] is
    the volume the question was about, when it is still on disk, and is left as
    {!copied} leaves the volume it was made from. *)

val staying :
  base_path:string ->
  created_at:string ->
  volume:string ->
  shared_with:string list ->
  legacy_work:string ->
  at:string ->
  t option ->
  t
(** The operator answered {!Keep} about [volume], warned that [shared_with] may
    use it too. *)

val switching :
  base_path:string ->
  created_at:string ->
  source:string ->
  volume:string ->
  legacy_work:string ->
  at:string ->
  t option ->
  t
(** The operator chose [volume], which is there already, instead of [source],
    the one in use. [source] is left as {!copied} leaves the volume it was made
    from. *)

val deleted : volume:string -> t option -> t option
(** [volume], a leftover, is not on disk any more. *)

val origin_gone : volume:string -> t option -> t option
(** {!leftover.origin_gone} for [volume], a leftover. *)

val origin_returned : volume:string -> t option -> t option
(** Clear {!leftover.origin_gone} for a volume whose origin was observed to return. *)

val origin_seen : base_path:string -> t option -> t option
(** {!leftover.origin_gone} is taken back where another folder is at the path: it
    was not gone, and may be out of sight again later. *)

val left : volume:string -> t option -> t option
(** [volume] now says itself that this workspace no longer uses it. *)

val removing : base_path:string -> t option -> t

val removal_given_up : t option -> t option
(** The mark of the removal is taken off. The volume last used stays in use. *)

val removed :
  base_path:string ->
  deleted:string list ->
  kept:string list ->
  legacy_work:string ->
  legacy_present:bool ->
  t option ->
  t option
(** No volume is in use any more. [deleted] ones leave the list, and the one
    last used and those [kept] go on it. *)

val note_in_use :
  base_path:string ->
  keeper_name:string ->
  created_at:string ->
  volume:string ->
  (unit, string) result

val note_making :
  base_path:string ->
  keeper_name:string ->
  created_at:string ->
  volume:string ->
  (unit, string) result
(** Written before an empty [volume] is made, so that a boot that stops in
    between goes on with it. *)

val note_keeper_removed : base_path:string -> keeper_name:string -> (unit, string) result
(** {!removing}. It writes a record for a Keeper that had none: such a Keeper
    may have left volumes too. *)
