(** Server_routes_http_routes_play_pad — the masc pad over HTTP.

    [GET /api/v1/play/pad] ([CanPlayMachine] bearer) answers the layout of the
    DOS program loaded now, [{saves_name, source, buttons, revision}], where [source]
    is ["workspace"] for [<.masc>/dos/pads/<saves name>.toml] and ["builtin"]
    for one masc ships. No program loaded is [409 {code: "no_machine"}]; a
    program with no layout is [404 {code: "no_layout", saves_name}]; a
    workspace layout that does not parse is [500 {code: "layout_invalid"}].

    [POST /api/v1/play/pad] [{button, saves_name, expected_revision}] ([masc_dos_press]'s
    permission) presses the bound keys through
    {!Server_routes_http_routes_dos.press_into}. [saves_name] is the one the
    GET answered. When another program is loaded it is
    [409 {code: "program_changed", saves_name}] with the loaded one's name;
    a load that lands during the press itself is refused by the lane, a 400.
    [expected_revision] must be copied from the displayed layout. A change
    to its ordered keys, labels or source returns [409 {code: "layout_changed"}].
    The successful press includes the checked [revision].
    An unknown or unbound button is a 400. None of these presses anything. *)

val pad_path : string

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
