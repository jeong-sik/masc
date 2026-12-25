(** Keeper_request_wire_observation — the serialized request body size AGENT_CORE
    prepared for one Keeper request attempt.

    AGENT_CORE's provider-specific serialization observer measures every request
    just before dispatch. Nothing MASC already computes substitutes: the
    canonical checkpoint's bytes cover [{system_prompt, messages}] and exclude
    tool schemas and every provider-specific stream field, and
    [last_input_tokens] is a different unit from a byte count.

    AGENT_CORE measures after provider-specific serialization and after every
    stream-field injection, so [body_bytes] describes the exact
    prepared body. It does not prove transport entry or peer acknowledgement;
    native HTTP observations retain those distinct boundaries. The observation
    is diagnostic. Whether the provider accepts that body is the provider's verdict,
    delivered as a typed refusal at the provider-attempt result boundary. *)

val metric : Keeper_metrics.t
(** Histogram the byte count lands in, labelled by keeper and the exact
    runtime whose provider configuration sent the request. *)

val record : keeper_name:string -> runtime_id:string -> body_bytes:int -> unit
(** Record one exact wire observation at the upper Keeper consumer. Provider
    dispatch only forwards the typed boundary value and does not depend on the
    metric store. *)

