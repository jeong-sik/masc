(** Backend_types — shared types for Backend modules.

    Single source of truth for error types, config, and shared utilities
    used by all [_eio] backend implementations. *)

(** {1 Error Types — no silent failures} *)

type error =
  | NotFound of string
  | AlreadyExists of string
  | IOError of string
  | InvalidKey of string
[@@deriving show]

(** Result alias pinned to [error]. *)
type 'a result = ('a, error) Stdlib.result

(** {1 Health} *)

type health_result = {
  latency_ms : float;
  (** Elapsed monotonic milliseconds through the cleanup attempt, including
      a failed cleanup. *)
  is_healthy : bool;
}

(** {1 Config} *)

type config = {
  base_path : string;
  node_id : string;
}

(** Generate a node identifier of the form
    ["<hostname>-<pid>-<rand4hex>"], suitable for
    single-instance disambiguation in logs. *)
val node_id_suffix_bytes : int
(** Entropy bytes in the suffix of {!generate_node_id}. Exposed so a test
    states the width against this value instead of copying the number. *)

val generate_node_id : unit -> string
