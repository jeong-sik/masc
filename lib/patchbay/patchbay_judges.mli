(** The judges a patch declares in [[[judges]]] (RFC
    a-patch-chooses-what-sits-in-an-agent-core-hook §2.3).

    A judge is a model with instructions of its own, asked once about one thing.
    It is no Keeper: it has no persona, memory, session or tools. It lives in its
    patch file only, so it comes and goes with the patch, and [runtime.toml] says
    nothing about it. *)

type judge = {
  id : Patchbay_first_class.slug;
      (** Only a cable of the same patch can name it. *)
  order : string option;
      (** The model order whose models are asked, one after another until one
          answers: a [[runtime.orders.<name>]] of [runtime.toml]. [None] is the
          order that [[runtime].default] names. *)
  instructions : string;  (** Never blank: they are all that a judge is. *)
}
[@@deriving eq]

(** Why a [[[judges]]] section was refused. *)
type parse_error =
  | Unknown_key of string  (** Not [id], [order] or [instructions]. *)
  | Repeated_key of string
  | Missing_key of string  (** [id] or [instructions]. *)
  | Not_a_string of { key : string; got : string }
      (** [got] is the kind of TOML value found. *)
  | Blank of string  (** [order] or [instructions] holds no word. *)
  | Invalid_id of string  (** {!Patchbay_first_class.validate_slug}'s reason. *)
  | Declared_twice of Patchbay_first_class.slug
      (** Two judges of the patch have one id, so a cable that names it would
          name both. *)

val parse_error_to_string : parse_error -> string

val parse : (string * Otoml.t) list list -> (judge list, int * parse_error) result
(** The judges of one patch, from the key-value pairs of each [[[judges]]] table
    in the order of the file. An error comes with the place of its table,
    counted from 0. *)

val to_toml : quote:(string -> string) -> judge -> string
(** One [[[judges]]] table, led by a blank line. A judge without an order has no
    [order] line. [quote] makes a TOML basic string of its argument. {!parse}
    reads the table back to the same judge. *)

(** Why a judge that was asked gave no verdict. *)
type silence =
  | Nobody_to_ask
      (** [runtime.toml] has no order of that name, or no model of the order can
          be asked. *)
  | Every_model_resting
      (** The accounts of all its models are at a limit, or wait for a time that
          their provider stated. *)
  | No_verdict  (** No model gave a verdict that can be read. *)
  | Call_withdrawn
      (** The client that made the call stopped waiting for it before the decision
          was final. It may make the same call again, so this one must not run. *)

val silence_name : silence -> string
(** The constructor in lower snake case, for an answer that a program reads. *)
