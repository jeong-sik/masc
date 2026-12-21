(** File identities shared by the append and process lock registries. *)

val canonical : string -> string
(** Resolve existing parent directories while preserving the leaf name,
    even if the leaf is a link. This may block on the filesystem. *)

val directory_name : string
val config_patch_name : string
(** The durable config patch lock lives alongside lease files. *)

val suffix : string
val sidecar : string -> string
val target : string -> string option

val with_sidecar_mutexes :
  try_with:(string -> (unit -> 'a) -> 'a option) ->
  busy:'a -> string -> (unit -> 'a) -> 'a
(** Try the process and append registries for the lock file and the
    data name that can own it. Return [busy] without waiting if any of
    these keys is in use. *)

module Append : sig
  val with_canonical : string -> (unit -> 'a) -> 'a
  val try_with_canonical : string -> (unit -> 'a) -> 'a option
  val count : unit -> int
end
(** The shared append registry. Supply the result of {!canonical} so
    the key and the file accessed by the callback stay in agreement. *)
