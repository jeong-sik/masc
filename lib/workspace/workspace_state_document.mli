(** Shared state contract for boot repair and ordinary updates. *)

val decode : Yojson.Safe.t -> (Masc_domain.workspace_state, string) result

val recover_sequence : floor:int -> Yojson.Safe.t -> int
(** Keep an unambiguous recorded integer and every committed message. *)

val require_writable : Yojson.Safe.t -> unit
(** A repeated or unrepresentable sequence cannot authorize a new number. *)

val commit : Workspace_utils_backend_setup.config -> string -> Yojson.Safe.t -> unit
(** Recheck the held lease at publication. A failed primary write raises
    [Sys_error]. A failed mirror after acceptance is only a warning. *)
