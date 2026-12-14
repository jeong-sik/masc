(** The bytes of a Slack guest inbox row ({!Keeper_slack_guest_inbox_line}).

    The member names and the [kind] and reason words are on disk: renaming
    one makes every row written with it unreadable, and an inbox with an
    unreadable row does not load. Members are written, and must be read, in
    one fixed order. *)

module Line = Keeper_slack_guest_inbox_line

val to_yojson : Line.t -> Yojson.Safe.t

(** The row: {!to_yojson} and a line break. *)
val to_row : Line.t -> string

type decode_error =
  | Not_json of string
  | Not_a_line  (** Not an object whose first member is a string [kind]. *)
  | Unknown_kind of string
  | Bad_shape of Line.kind
      (** A known kind whose members are not exactly that kind's, in order. *)
  | Invalid_value of
      { kind : Line.kind
      ; field : string
      ; detail : string
      }

val decode_error_to_string : decode_error -> string

(** A row without its line break. *)
val of_row : string -> (Line.t, decode_error) result
