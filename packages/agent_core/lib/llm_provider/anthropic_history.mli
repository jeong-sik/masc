(** The conversation a Messages request carries: which rows and blocks of the
    caller's history go out, and what each looks like on the wire. *)

val project
  :  ?tools_present:bool
  -> Provider_config.t
  -> 'source Types.message_with list
  -> ('source Reasoning_history_projection.projection, Reasoning_history_projection.error) result
(** The history before prefix binding: media the model cannot read is
    degraded, and reasoning this wire cannot carry or the replay policy
    excludes is gone. *)

type row =
  { message : Types.message
  ; sources : int list
    (** the occurrences in the caller's history that formed this row *)
  }

type t = private
  { projection : Reasoning_history_projection.t
  ; policy : Message_origin_lowering.policy
  ; rows : row list  (** what the request sends, in order *)
  ; prefix : Reasoning_history_projection.prefix_verdict option
    (** [None] for a provider that does not bind reasoning to its prefix *)
  ; expired : lowered  (** context rows left out before the merge *)
  ; unanswerable : lowered  (** context rows left out after the prefix fold *)
  }

and lowered =
  { dropped : int
  ; carried : int
  }

val read
  :  tools:Yojson.Safe.t list
  -> Provider_config.t
  -> Types.message list
  -> (t, Reasoning_history_projection.error) result
(** Pure. The serializer and the callers that only ask about a request read
    the same rows. *)

val observe : stream:bool -> t -> unit
(** Log what [read] left out. For whoever sends the request, once. *)

val content_block_to_json : Types.content_block -> Yojson.Safe.t

val message_to_json
  :  ?cache_control:Yojson.Safe.t
  -> policy:Message_origin_lowering.policy
  -> Types.message
  -> Yojson.Safe.t
(** The marker goes on the block {!Anthropic_cache.marked_block} names. *)
