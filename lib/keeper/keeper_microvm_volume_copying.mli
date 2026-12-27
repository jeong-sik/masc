(** Moving a Keeper from one Apple work volume to a copy of it, in steps that
    can stop anywhere.

    {!Keeper_microvm_volume_record} says that a copy is being made before the
    volume exists, and that the Keeper uses it only after the copy was compared
    with the original. In between, {!Keeper_microvm_volume_choice.decide} asks
    the operator what to do, and answering "copy" again starts over from the
    same original.

    §3.2 of docs/rfc/RFC-a-volume-without-a-known-owner-is-not-guessed.md. *)

type run = timeout_sec:float -> string list -> Unix.process_status * string * string

val copy :
  run:run ->
  run_helper:(string list -> Unix.process_status * string * string) ->
  available_bytes:(string -> (int, string) result) ->
  timeout_sec:float ->
  base_path:string ->
  keeper_name:string ->
  created_at:string ->
  now:(unit -> string) ->
  source:string ->
  image:string ->
  expected:Keeper_microvm_volume_record.t option ->
  while_working:bool ->
  (string, string) result
(** Copies [source] and returns the name of the copy, which is then the
    Keeper's volume. [source] is the volume the record names as last used, or
    any when it names none. It is only read. [expected] is the record the
    operator answered about. A retry cannot clear a different destination.
    After creating the destination, both volumes must appear in the same
    inventory before the helper runs. A missing original leaves the copy
    unfinished for the next decision.

    [run_helper] runs the copy itself and has no time limit: how long it takes
    depends on the files. [available_bytes] is the room left on the disk that
    holds a path.

    Nothing is written when a container that may use [source] is listed, when
    the disk has less room than [source] takes, or when one of these cannot be
    read. An unfinished copy of an earlier try is deleted first; no Keeper
    started on it.

    [while_working]: the Keeper can go on with [source] when the copy stops, which
    {!go_on_without_copy} makes so.

    The caller has stopped the Keeper's own guest, and does not call this twice
    at once for one Keeper. *)

val available_bytes : string -> (int, string) result

val on_disk : run:run -> timeout_sec:float -> volume:string -> (int, string) result
(** How many bytes the volume takes on this machine now. *)

val room :
  run:run ->
  available_bytes:(string -> (int, string) result) ->
  timeout_sec:float ->
  source:string ->
  going:string option ->
  (int * int, string) result
(** The bytes a copy of [source] takes now, and those its disk has left. [going] is
    a volume that is deleted before the copy starts: what it takes now counts as
    left, and as nothing when that cannot be read. *)

val delete_unfinished :
  run:run -> timeout_sec:float -> base_path:string -> keeper_name:string -> copy:string ->
  (unit, string) result
(** Deletes only [copy], and only if it is still an unfinished leftover
    of this workspace and no copy is being made. *)

val go_on_without_copy :
  run:run ->
  timeout_sec:float ->
  base_path:string ->
  keeper_name:string ->
  created_at:string ->
  record:Keeper_microvm_volume_record.t option ->
  (unit, string) result
(** [record] is the one for which the question was saved. Confirm the same
    owner and the original volume after stopping the helper. A missing original
    leaves the copy pending for the next decision. A failed check also keeps
    the marker and returns [Error]. Only after confirmation does an unfinished
    destination become a leftover that may be deleted. *)

val tell_the_original :
  run:run -> timeout_sec:float -> base_path:string -> keeper_name:string -> image:string ->
  (unit, string) result
(** Writes on the volume of the older name that this workspace no longer uses
    it, when the record says that this is still to be done. The Keeper may start
    before it is. *)
