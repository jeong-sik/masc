(** The host's runner for a Lane Add-on package's exact-output requests (RFC
    operator-quiz §4.3, Execution). The package schema with [Json_syntax] is
    the requirement. The lane's slots are walked one slot per step
    ({!Exact_lane_slots.walk}, RFC exact-lane-walks-one-slot-list): an HTTP
    slot as a flow of its one candidate, a CLI slot as a one-shot official
    client, and an answer that does not match the schema advances to the next
    slot. A full slot gives its turn to the next slot with a free seat. HTTP
    preserves each user/assistant role and ordered images. Only HTTP
    targets advertising image input can take pictures. The one-shot CLI
    requires text-only user turns. A lane with no usable target reports a
    configuration refusal. A future event can retry the original request
    through a newly configured target.

    How the call ends:
    - a slot's answer matches the schema: [answered];
    - any slot failed in a way that may pass without changing the input
      (transient, credentials, configuration): not final, with the reason;
    - otherwise, a slot refused the input itself: [input_refused];
    - otherwise, a slot exhausted its output limit: [output_limit_reached];
    - otherwise every slot answered and none could be used: [invalid_output].

    Every call returns a mandatory host-only original walk receipt alongside
    its unchanged worker outcome. It lists every slot the walk passed or
    ended on, in walk order, with each HTTP slot's complete generation,
    measurement and semantic evidence; diagnostic summaries are not used to
    reconstruct that proof. The common owner confirms the receipt durably
    before publishing the outcome. Resolution sends nothing. A lane that is unconfigured, off, without
    slots, or a registry that is not published, is reported before any call.
    So is a lane with no slot to send this request to now and at least one
    slot waiting for a time its provider stated ([every_slot_held],
    RFC-exact-lane-waits-for-a-stated-reset).

    While a slot waits, an HTTP slot whose provider refused this request
    for its size is left out of the walk, as long as its id and target are
    the ones that refused. A change outside those two -- the lane's output
    limit or thinking, a credential, a limit the provider raised -- reaches
    that slot once no slot waits. With no slot waiting, each usable slot
    is eligible (RFC-exact-request-skips-a-slot-that-refused-its-input 3.2
    and 9 D1). *)

val runner : base_path:string -> Lane_addon_exact.runner
val authorize_request : base_path:string -> Lane_addon_exact.execution_authority
(** Host-owned consumer authority. Register together with [runner]. Every
    request receives Standard admission, and its answer is checked only by the
    package and request schemas the common Exact owner applies. Worker
    package/lane names never select another class. [runner] preserves the
    supplied host class through the real HTTP flow. *)

module For_testing : sig
  val runner : base_path:string -> cli_runner:Keeper_lane_cli_oneshot.runner -> Lane_addon_exact.runner
end
