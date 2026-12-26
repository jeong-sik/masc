(** The write itself, and what is known when it does not end well. *)

open Keeper_tool_filesystem_runtime_write_types

val publish :
  Keeper_host_write_place.t ->
  content_publication ->
  written:(unit -> file_write_attempt) ->
  file_write_attempt
(** Change the file. [written] answers for a write that succeeded. A write that
    failed, or that a cancellation interrupted, leaves in the log what it did to
    the file and to the directories it made; the failure also says it to the
    Keeper.

    A [Recovery_guarded] write asks for the recovery lane here, after the Gate
    allowed the write. *)
