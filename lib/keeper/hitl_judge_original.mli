(** The three pieces of one HITL Auto Judge request: the judgment system prompt,
    the output contract and the context bundle the host observed.

    {!messages_of} is the one place the three messages of the judgment request
    are spelled. *)

val system_prompt :
  tells_place:bool ->
  tells_instructions:bool ->
  tells_results:bool ->
  (string, string) result
(** The judgment system prompt as the template renders it now. [tells_place]: whether
    the context bundle says where the call leaves its words. [tells_instructions]:
    whether it holds the Keeper's instructions. [tells_results]: whether it holds what
    the finished calls gave back. *)

val canonical_output_contract : unit -> string
(** The output-contract sentence with the canonical schema. A template that does
    not render is logged and falls back to the bare schema JSON. *)

val messages_of
  :  system_prompt:string
  -> output_contract:string
  -> context_bundle:Yojson.Safe.t
  -> Llm_provider.Types.message list
(** The system message, the output contract and the context bundle, in that
    order. *)
