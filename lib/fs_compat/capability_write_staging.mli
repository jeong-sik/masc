(** What a publication keeps beside its target until the rename.

    A write makes one stage directory in the target's own parent and puts its
    payload there. The recovery record is written first, so a process that dies
    leaves a record that names whatever is still on disk. Every change to the
    disk is noted in {!t} before anything can stop the write, for
    [Capability_write_cleanup] to undo.

    The records are private: other modules read them, and only the functions
    here change them. This module is private to [fs_compat_internal]. *)

open Capability_write_model
open Capability_write_step

type path = Eio.Fs.dir_ty Eio.Path.t

(** [identity] is [None] until the write has looked at the file it made. *)
type file = private
  { entry : path
  ; mutable identity : resource_identity option
  }

(** For a directory payload the stage directory is itself what will be renamed.
    [seal] is a second handle on it, to change its mode and to sync it. *)
type staged_directory = private
  { root : path
  ; root_identity : resource_identity
  ; inside : path
  ; captured : directory_payload
  ; seal : Eio.File.ro_ty Eio.Resource.t
  ; mutable files : file list
  }

(** A file is written as an entry of the stage directory. *)
type staged =
  | Staged_file of file
  | Staged_directory of staged_directory

(** Which recovery record stands for a stage directory that was made. *)
type progress =
  | Prepared of Recovery.prepared
  | Binding (** The store may hold either record. *)
  | Bound of
      { bound : Recovery.bound
      ; staged : staged option
      }
  | Discharging

(** [identity] is [None] only when looking at the new directory failed. *)
type directory = private
  { path : path
  ; leaf : string
  ; handle : Eio.File.ro_ty Eio.Resource.t option ref
  ; mutable identity : resource_identity option
  ; mutable progress : progress
  ; mutable gone : bool (** Removed, or renamed to the target. *)
  ; mutable parent_synced : bool (** Since the last change of its name. *)
  }

type stage =
  | Unnamed
  | Named of
      { path : path
      ; prepared : Recovery.prepared
      }
  (** Recorded, and not known to be ours: the mkdir has not answered, or it
      found the name taken. *)
  | Made of directory

type t = private
  { before_stage : capability_write_stage -> unit
  ; sw : Eio.Switch.t
  ; parent : path
  ; target : capability_publication_target
  ; publication : Recovery.publication
  ; payload : publication_payload
  ; store : Recovery.store
  ; target_effect : capability_write_target_effect ref
  ; mutable stage : stage
  ; writer : Eio.File.rw_ty Eio.Resource.t option ref
  ; sealer : Eio.File.ro_ty Eio.Resource.t option ref
  }

val create
  :  before_stage:(capability_write_stage -> unit)
  -> sw:Eio.Switch.t
  -> parent:path
  -> target:capability_publication_target
  -> publication:Recovery.publication
  -> payload:publication_payload
  -> store:Recovery.store
  -> target_effect:capability_write_target_effect ref
  -> t

(** {1 The steps of a write, in order} *)

type made = private
  { directory : directory
  ; made_identity : resource_identity
  ; prepared : Recovery.prepared
  }

(** Records a name and makes the directory. A name that is taken is kept as
    evidence and another one is tried. *)
val make_directory : t -> locator:Recovery.locator -> made

type opened = private
  { within : path
  ; handle_file : Eio.File.ro_ty Eio.Resource.t
  ; opened_identity : resource_identity
  }

val open_directory : t -> made -> opened

(** From here the record also says which directory it is. *)
val bind : t -> made -> opened -> Recovery.bound

val write_payload : t -> directory -> opened -> Recovery.bound -> staged

(** Checks, at the last moment before the rename, that the directory holds what
    was captured and nothing else. *)
val check_sealed : t -> staged_directory -> unit

(** After the rename: removes what is left, syncs the parent and discharges the
    record. *)
val settle : t -> staged -> directory -> opened -> Recovery.bound -> unit

(** {1 For the rename and the cleanup} *)

(** The name of a file payload in the stage directory. *)
val payload_leaf : string

(** What was staged, while its record is bound. *)
val staged : t -> staged option

val verify_file
  :  before_stage:(capability_write_stage -> unit)
  -> stage:capability_write_stage
  -> file
  -> unit

val verify_staged
  :  before_stage:(capability_write_stage -> unit)
  -> stage:capability_write_stage
  -> staged
  -> unit

val note_gone : directory -> unit
val note_parent_synced : directory -> unit
