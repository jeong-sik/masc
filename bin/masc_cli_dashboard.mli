(* [masc dashboard]: opens the dashboard of this computer's server, signed in
   as the local operator (RFC sign-in-after-rbac 3.1). *)

(** Turns [<base_path>/.masc/auth/local-operator.key] into a one-time link
    through [POST /api/v1/auth/local-login-links], prints the link, and opens
    it in the default browser. The link signs one browser in, once, within
    {!Local_login_link.lifetime_ms}.

    The key goes only to the server the kernel names as owner of [base_path]
    on [port] ({!Masc_cli_owner_upgrade.confirmed_origin}). The browser is
    handed the path of an owner-only page that sends it on to the link
    ({!Authz_local_operator.write_link_page}), never the link itself, which
    the arguments of the opener would show to every account of the computer.

    The link signs the browser in and then opens [page]
    ({!Dashboard_page.path}).

    Returns [0] when the server gave a link, whether or not a browser opened
    (the printed link is then the way in), and [1] with the reason on stderr
    when it gave none. *)
val run : base_path:string -> port:int -> page:Dashboard_page.t -> int

val cmd : int Cmdliner.Cmd.t
