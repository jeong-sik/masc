(** Server_routes_http_routes_play — invites to the shared machine.

    [POST], [GET] and [DELETE <name>] under {!invites_path}, each needing
    [CanAdmin]. An invite is a [Player] credential in the authorization log.
    A refusal is a {!Server_refusal.json} body: [error] is the sentence and
    the names below are its [code]. An authorization log that cannot be read
    answers [503 {code: "credentials_unreadable"}].

    Issuing answers [201 {name, expires_at, link}]. When [transport.http_base_url]
    is set but is not an http(s) origin, or no request origin is known, it
    answers [409 {code: "not_ready", missing}]. A name a Keeper has, or an
    active invite already has, answers [409 {code: "name_taken", taken_by}].
    One issue or revoke runs at a time, so two requests for one name cannot
    both be issued.

    Listing answers [200 {invites, controller}]: each open invite is
    [{name, expires_at, expired}], and [controller] says once who holds the
    DOS controller: [{state: "held", name}], [{state: "free"}],
    [{state: "no_machine"}] when no program is loaded, or
    [{state: "unobserved", reason}] when the machine cannot be asked. Every
    invite is listed in all four cases.

    Revoking revokes every open invite under the name and frees the DOS
    controller the name still holds:
    [200 {name, revoked: true, released_controller}]. A name with no open
    invite and no Keeper that holds the controller -- taken back by a request
    sent before the revoke, or kept by a release that failed -- is freed:
    [200 {name, revoked: false, released_controller: true}]. Otherwise it
    answers [404 {code: "no_such_invite"}]. *)

(** TUI issue requests carry [expected_workspace] in their JSON body;
    list and revoke requests carry [expected_base_path] and
    [expected_masc_root] query fields, both or neither. A mismatch returns 409
    before any credential is listed or any credential/controller mutation. *)
val invites_path : string

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
