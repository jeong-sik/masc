(** What one read of a Board source's file gave: the votes, the reactions and
    the sub-board policy. *)
open Board_types

type ('observation, 'row, 'row_error, 'diagnostic, 'failure) t =
  | Complete of {
      observation : 'observation;
      rows : 'row list;
      diagnostics : 'diagnostic list;
      entries : Source_file.entries;
    }
  | Partial of {
      observation : 'observation;
      rows : 'row list;
      errors : 'row_error list;
      diagnostics : 'diagnostic list;
      entries : Source_file.entries;
    }  (** Some lines are not rows. [rows] are the others. *)
  | Unavailable of {
      failure : 'failure;
      diagnostics : 'diagnostic list;
      seen : Source_file.seen;
    }

val of_bytes :
  row_of_json:(Yojson.Safe.t -> 'row option) ->
  invalid_json:(line:int -> detail:string -> 'row_error) ->
  invalid_row:(line:int -> 'row_error) ->
  observation:'observation ->
  diagnostics:'diagnostic list ->
  entries:Source_file.entries ->
  string ->
  ('observation, 'row, 'row_error, 'diagnostic, 'failure) t
(** [Complete], or [Partial] when a line that is not blank is not a row. Lines
    are counted from 1. *)

val diagnostics : ('observation, 'row, 'row_error, 'diagnostic, 'failure) t -> 'diagnostic list

val row_count : (_, _, _, _, _) t -> int option
(** The rows of a [Complete] read. *)
