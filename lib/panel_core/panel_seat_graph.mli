(** A patch is a graph of utilities. Utility ids identify both the steps and
    their results, even when several calls use the same model order. *)
type model = {
  order : string;
  instructions : string;
  web_tools : bool;
  max_output_tokens : int option;
  timeout_s : float option;
}

type 'a operation =
  | Input
  | Model of 'a
  | Collect of int
  | Compare of 'a
  | Output

type 'a declaration = {
  id : string;
  kind : 'a operation;
  inputs : string list;  (** Direct source ids in cable order. *)
}

type step_kind = model operation
type step = model declaration

type plan = private {
  waves : step list list;
    (** Groups by dependency depth, for stable traversal and reporting.
        A group is not a runtime synchronization point. *)
  output_id : string;
}

type error =
  | Invalid_declaration of string
  | Duplicate_step of string
  | Input_count of int
  | Output_count of int
  | Unknown_input of { source : string; target : string }
  | Invalid_cable of { source : string; target : string }
  | Duplicate_cable of { source : string; target : string }
  | Missing_input of string
  | Multiple_inputs of string
  | Insufficient_answers of { id : string; required : int; available : int }
  | Cycle of string
  | Panel_results_mismatch of { expected : string list; actual : string list }

val error_to_string : error -> string

val compile : step list -> (plan, error) result
(** Check all declared connections, then schedule the output and all its
    dependencies. Within each wave, steps keep their declaration order.
    A collection counts only its direct model and comparison inputs. *)

val compile_with :
  resolve:(id:string -> 'a -> (model, error) result) ->
  'a declaration list -> (plan, error) result
(** As {!compile}, resolving model settings only for steps that will run.
    A disconnected draft may still be waiting for a default order. *)
