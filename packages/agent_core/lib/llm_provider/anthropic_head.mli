(** What a Messages request says before its messages: the system prompt and
    the tools. *)

val system : cache_control:Yojson.Safe.t option -> Provider_config.t -> Yojson.Safe.t option
(** [None] for a blank prompt. The marker goes on the first block only: the
    static prefix when [system_prompt_cache_prefix] splits the prompt, so the
    part that changes every turn is billed as plain input. *)

val tools : Provider_config.t -> Yojson.Safe.t list -> Yojson.Safe.t list
(** The tools as the provider accepts them. *)

val all_deferred : Yojson.Safe.t list -> bool
(** Whether every tool waits to be searched for. The API refuses a request
    that loads none. *)

val holds_marker : Yojson.Safe.t -> bool

val mark_last_loaded_tool
  :  cache_control:Yojson.Safe.t
  -> Yojson.Safe.t list
  -> Yojson.Safe.t list

val digested : tools:Yojson.Safe.t list -> Provider_config.t -> (string * Yojson.Safe.t) list
(** The fields the creation-prefix digest starts from, without cache markers. *)
