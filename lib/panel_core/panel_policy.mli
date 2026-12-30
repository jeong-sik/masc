(** Limits on a single model or comparison call. *)

val valid_max_output_tokens : int option -> bool
(** A token limit must be positive when supplied. *)

val valid_timeout_s : float option -> bool
(** A deadline must be finite and positive when supplied. *)
