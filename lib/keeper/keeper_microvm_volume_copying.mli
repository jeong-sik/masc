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
  (string, string) result
(** Copies [source] and returns the name of the copy, which is then the
    Keeper's volume. [source] is the volume the record names as last used, or
    any when it names none. It is only read.

    [run_helper] runs the copy itself and has no time limit: how long it takes
    depends on the files. [available_bytes] is the room left on the disk that
    holds a path.

    Nothing is written when a container that may use [source] is listed, when
    the disk has less room than [source] takes, or when one of these cannot be
    read. An unfinished copy of an earlier try is deleted first; no Keeper
    started on it.

    The caller has stopped the Keeper's own guest, and does not call this twice
    at once for one Keeper. *)

val available_bytes : string -> (int, string) result
