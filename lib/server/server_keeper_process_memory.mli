(** What a Keeper's Memory writer shows, between the server, which runs the
    writers, and the Keeper's process. *)

type view =
  ( Librarian_writer.view
  , [ `Booting | `Stopped of Librarian_store.stop | `No_writer ] )
  result

val view_to_wire : view -> Keeper_process_wire.memory_answer

val view_of_wire : Keeper_process_wire.memory_answer -> view
(** A view that does not decode is a store that is stopped, with the reason. *)
