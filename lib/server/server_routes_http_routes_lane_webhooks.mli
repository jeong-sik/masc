val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Signed inbound POSTs, credential-scoped receipt GETs and activity
    indexes. [external-activity] requires an administrator session. The
    [external-activity/mine] reads only the session owner's receipts.
    [external-activity/mine/calls] returns just names, times, durations and
    outcomes for an owned Keeper. Neither route grants raw tool access. *)
