(** Board JSON wire encoders and reaction parsers. *)

open Board_types

val post_to_yojson : post -> Yojson.Safe.t

val comment_to_yojson : comment -> Yojson.Safe.t

val audience_to_yojson : audience -> Yojson.Safe.t
val audience_of_yojson : Yojson.Safe.t -> audience option
(** Exact persisted audience shape, with the current Agent ID rejection
    diagnostic emitted once for the first invalid target. *)

val post_of_yojson : Yojson.Safe.t -> post option
val comment_of_yojson : Yojson.Safe.t -> comment option
(** Exact current persisted row decoders. Nested field diagnostics are retained
    on rejected outer rows and emitted once at this boundary. *)

val reaction_to_yojson : reaction -> Yojson.Safe.t
val reaction_of_yojson : Yojson.Safe.t -> reaction option
(** Accepts only the exact current {!reaction_to_yojson} persistence shape. *)
val reaction_summary_to_yojson : reaction_summary -> Yojson.Safe.t
val reaction_toggle_result_to_yojson : reaction_toggle_result -> Yojson.Safe.t
val reaction_target_type_to_string : reaction_target_type -> string
val reaction_target_type_of_string_opt : string -> reaction_target_type option
(** Lenient boundary parse (trim + lowercase) for tool/HTTP arguments. *)

val reaction_target_type_of_string_exact : string -> reaction_target_type option
(** Exact parse for persisted rows. *)
val valid_reaction_target_type_strings : string list
val board_reaction_emojis : string list

val reaction_key : target:reaction_target -> user_id:string -> emoji:string -> string
