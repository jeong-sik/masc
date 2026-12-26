(** A captured provider response, owned by its live execution boundary.
    Runtime aliases and later catalog lookups cannot construct this evidence.
    For a submission it identifies the submitting tool's response, not every
    model or collaborator that contributed to the submitted artifact. *)
type t = private
  { execution_id : string
  ; actor : string
  ; runtime_id : string
  ; response_id : string
      (** SDK [api_response.id] correlation label. It may be synthesized or
          repeated, including an Ollama JSON response's model name; it is not
          an attestation of a provider-native or globally unique ID. The host
          execution, turn and original ToolUse ordinal bind the occurrence. *)
  ; provider_id : string
  ; model_id : string
  ; tool_use_id : string
  ; provider_turn : int
  ; source_tool_use_ordinal : int
  }

val make :
  execution_id:string -> actor:string -> runtime_id:string -> response_id:string ->
  provider_id:string -> model_id:string -> tool_use_id:string -> provider_turn:int ->
  source_tool_use_ordinal:int ->
  (t, string) result
(** Every identity component must be present and nonempty. [model_id] is the
    model reported by the live provider response. [source_tool_use_ordinal]
    is the original ToolUse ordinal retained by Agent Core's admission map;
    it is independent of the post-admission invocation's planned index. *)

val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
