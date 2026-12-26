(** A program that a worker runs beside itself. It reads lines from its input
    and writes lines to its output; what stands in them is for the worker to
    say. *)

(** A program that runs. An [Error] says why the line did not go through. *)
type t = {
  send : string -> (unit, string) result;
  next_line : unit -> (string, string) result;
  stop : unit -> unit;
  (** Closes its input and its output, and kills it when it has not ended a
      few seconds later. No other fiber may still be in [send] or
      [next_line]. *)
}

type place = { node : string; program : string }

val with_node : built_without:string -> string -> (place, string) result
(** This JavaScript file with the Node that is on [PATH]. [Error] says what is
    missing; [built_without] names what a masc without the file lacks. *)

val start :
  sw:Eio.Switch.t -> Eio_unix.Stdenv.base -> longest_line:int -> string list -> (t, string) result
(** Runs this command. It is killed when the switch ends. *)
