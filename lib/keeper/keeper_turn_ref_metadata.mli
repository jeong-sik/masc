(** The message metadata that names the Keeper turn a message belongs to.

    Two writers stamp it. A turn's own input carries {!canonical_key}
    ({!Keeper_run_prompt}, {!Keeper_agent_run}), and so does every message
    {!Keeper_canonical_turn_store} rebuilds from a stored turn. An
    official-client turn bridged into the checkpoint afterwards carries
    {!bridged_key} on each of its messages ({!Keeper_turn_bridge}).

    Both values are the turn's reference ([<trace>#<turn>],
    {!Ids.Turn_ref.to_string}). ACP stores the Keeper turn reference in its
    replay row. ACP session settlement retains the vendor's turn identity
    separately. *)

val canonical_key : string
val bridged_key : string

val turn_of_message : Agent_core.Types.message -> Ids.Turn_id.t option
(** The non-blank {!canonical_key} string of the message, else its non-blank
    {!bridged_key} string. A value of another JSON type names no turn. *)

val turn_number_of_message : Agent_core.Types.message -> int option
(** The number of the turn {!turn_of_message} names; [None] too when the value
    is no turn reference. *)
