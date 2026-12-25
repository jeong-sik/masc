(** What the server answers {!Keeper_gate_cable} about a tool call that a
    patch's cable takes (RFC
    a-patch-chooses-what-sits-in-an-agent-core-hook §2.3).

    - Whether the cable is open is read as for a connector path
      ({!Patchbay_connector_gate.followed_cable_withheld}).
    - The judge is asked by {!Patchbay_judgment.ask}.
    - Each taken call adds one line to the cable's passage record. The line has
      the tool, the kind of call and a closed reason. It holds nothing of the
      arguments and none of the judge's words, since the whole workspace reads
      it. *)

val host : Keeper_gate_cable.host
