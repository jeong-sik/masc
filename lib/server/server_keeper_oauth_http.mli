(** Where the operator's browser comes back to after consenting.

    The public client metadata route serves only MASC's configured client
    details, so a provider can identify MASC before login.

    The callback request arrives from the
    provider's redirect and carries no token this server issued. What stands
    in for one is the state it echoes -- unguessable, minted by this process,
    redeemable once, and gone when the window closes. A request that does not
    carry a live one gets nothing.

    Starting a login is authenticated and lives with the other Keeper POSTs
    ([POST /api/v1/keepers/<keeper>/oauth-login]); only the half the browser
    reaches is here.

    Beside it, two reads. [GET /api/v1/keepers/oauth/providers] looks like the
    rest of the operator snapshot: it lists what a Keeper can be attached
    to -- file names and labels that ship with the binary.
    [GET /api/v1/keepers/oauth/attached-tools?keeper=<name>] lists what each
    of them currently offers that Keeper, to whoever may read the Keeper's
    private records, and names other Keepers by the same rule. Tool names
    only: a screen has no use for a credential and every use for knowing
    whether one is there.

    [POST /api/v1/keepers/oauth/share] gives a login that was made already to
    more Keepers: the [keeper]'s own, or without it the shared one of that
    name. [POST /api/v1/keepers/oauth/logins/delete] deletes a shared login for
    everybody. [GET /api/v1/keepers/oauth/share-choices?provider=<id>&account=<name>]
    lists the Keepers that can be chosen and what each holds under that name
    now, so a screen can say which logins the choice replaces. *)

val add_routes :
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t
(** [clock] bounds the code exchange and the catalog refresh the callback
    performs; see {!Server_keeper_oauth.finish}. *)

module For_testing : sig
  type completion_signal =
    { ok : bool
    ; keeper : string
    ; provider : string
    ; auto_close : bool
    }

  val render_page
    :  ?completion:completion_signal
    -> title:string
    -> heading:string
    -> detail:string
    -> unit
    -> (string * string) list * string
end
