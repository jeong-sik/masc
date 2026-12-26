(** What follows a person's answer to an installation's question that was
    asked for a Keeper ({!Lane_addon_asks.asked_for}): the Keeper gets the
    answer as that person's own chat message.

    The answer is recorded first
    ({!Lane_addon_host_cycle.answer_installation_question}) and the message
    goes after it. It cannot go before: it holds the answer, and an answer
    that came second is refused, so the Keeper would have read an answer
    nobody gave. A server that dies between the two keeps the answer and hands
    it to the package, but the Keeper is not told, and nothing tells it later.
    Once the message is in the Keeper's durable chat queue a restart does not
    lose it. *)

val tell :
  state:Mcp_server.server_state ->
  caller:Keeper_access.caller ->
  principal:Authz_types.Principal.t ->
  pat_binding:Authz_types.Pat_binding.t ->
  Lane_addon_asks.ask ->
  Keeper_ask.answer list ->
  (Keeper_id.Keeper_name.t * (unit, string) result) option
(** [None] when the question was asked for nobody in particular. Otherwise the
    Keeper, with [Ok] once its chat queue holds the message, or why it does
    not: the host had not seen the Keeper call the installation, the person
    may not write to it, or its queue refused the message. The refusal is also
    logged, since the person may be gone before they read it.

    [caller], [principal] and [pat_binding] are what the route's gate verified
    of the person who answered. *)
