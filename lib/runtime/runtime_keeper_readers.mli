(** The [\[keeper_readers\]] table of runtime.toml: who reads an Operator
    Keeper's private records besides an Admin session (RFC
    keeper-events-reach-their-readers D6).

    {v
[keeper_readers]
operator_keepers = "admins"
    v}

    The repository's runtime.toml, which the binary carries, writes the
    value. An installation whose runtime.toml has no table reads the binary's
    value; the code holds none. *)

type operator_keepers =
  | Admins  (** Only an Admin session reads an Operator Keeper. *)
  | Everyone
      (** Every credential that holds [CanReadState] reads an Operator Keeper,
          raw content included: a secret inside a tool result reaches all of
          them. Sending a turn and stopping stay with Admin sessions. *)
[@@deriving show, eq, enumerate]

val operator_keepers_path : string
(** ["keeper_readers.operator_keepers"]. *)

val spelling : operator_keepers -> string
(** The text runtime.toml holds: ["admins"], ["everyone"]. *)

val parse : Otoml.t -> (operator_keepers, string) result
(** [keeper_readers.operator_keepers] of a runtime.toml document; the value of
    the runtime.toml the binary carries when the document has no table. A key
    other than [operator_keepers], a table without it, or a value other than
    ["admins"] or ["everyone"] is an error. So is a binary runtime.toml
    without the value. *)
