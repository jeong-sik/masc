(** The Apple volumes a Keeper of this workspace no longer starts on, and
    whether the operator may delete each. Everything is decided from what the
    caller read: this module runs no command and writes nothing.

    The rules are Q4 of
    docs/rfc/RFC-a-volume-without-a-known-owner-is-not-guessed.md. *)

type kind =
  | Older_work  (** The work volume of the older name, which carries no workspace. *)
  | Older_build
      (** The build volume of the older name, listed while the work volume of
          that name is there. It has no marker and follows the work volume. *)
  | Superseded
  | Partial_copy

(** What a workspace named on a volume of the older name does with it. *)
type standing =
  | Uses_it  (** Also while its guest is off. *)
  | Not_answered
  | Folder_missing
      (** Nothing is at its path. The operator may know that it is gone for good
          and say so; until then it holds the volume. *)
  | Unverified of string
      (** The folder or its record could not be read. A previous departure
          cannot rule out a later return. *)
  | Left

(** Why a volume cannot be chosen. *)
type obstacle =
  | In_use_here  (** This workspace's record names it as the Keeper's volume. *)
  | Keeper_may_start_on_it
      (** This workspace has a Keeper of the name and no record of its volume. The
          Keeper may start on this one, without asking. *)
  | Build_volume_beside of string
      (** The build volume of the older name, still there. It is found through its
          work volume, so the work volume goes last. Only a deletion says this:
          both can be named together. *)
  | Containers of string list
  | Held_by of (string * standing) list
  | Nobody_named
      (** Neither the marker nor the list beside it names a workspace, so who
          uses the volume is not known. *)
  | Leaving_not_written
      (** This workspace left the volume, which does not say so yet. *)
  | Another_workspace_at of string
      (** Another folder stands where this workspace was when the volume was
          made, and may use a volume of that name. *)
  | Origin_unknown  (** Its name carries a path that the record does not know. *)
  | Unreadable of string

type t =
  { volume : string
  ; kind : kind
  ; workspaces : (string * standing) list
      (** For the older names: every workspace named on the volume. Empty when it
          was not read, which an obstacle then says. For the others: the path the
          volume was made at, when this workspace is not there. *)
  ; obstacles : obstacle list  (** Empty when the operator may delete it. *)
  }

val list :
  base_path:string ->
  keeper_name:string ->
  record:(Keeper_microvm_volume_record.t option, string) result ->
  listed:string list ->
  keeper_here:(unit -> (bool, string) result) ->
  users:(string -> (string list, string) result) ->
  claims:(string -> (Keeper_microvm_volume_choice.claims, string) result) ->
  standing_of_other:(string -> standing) ->
  (t list, string) result
(** [listed] is every Apple volume of this machine; only volumes on it are
    returned. [keeper_here]: whether this workspace has a Keeper of that name,
    asked only when it matters.
    [users] are the containers that may have the volume mounted, and
    [claims] what is written on it. [claims] starts a helper on the volume, so it
    is not called while a container may use it. [standing_of_other] is asked
    only about a different folder. An old name still pointing at this folder
    uses the same record with its own claim. Even one that said it left still
    holds the volume when it uses it again or that check failed.

    [Error] only when [keeper_name] cannot name a volume. A record that cannot be
    read is an obstacle of the volumes of the older name; the leftovers it names
    are not known then. *)

val left_here :
  base_path:string ->
  keeper_name:string ->
  record:Keeper_microvm_volume_record.t option ->
  listed:string list ->
  (string list, string) result
(** Those of {!list} that this workspace's record says its Keeper left. One whose
    name carries a path is not among them while another folder stands there,
    which may use it. Whether another workspace still uses one of the older name
    is not known without reading it.

    A volume of the older name is not among them while the record names no volume
    in use: the Keeper may still start on it, or ask about it. *)
