val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Signed inbound POSTs, credential-scoped receipt GETs and activity
    indexes. [external-activity] requires an administrator session and
    covers operator Keepers and the administrator's own Keepers.
    [external-activity/mine] requires a member session and covers only
    that member's Keepers. Installation traffic is workspace-only.

    The first unanchored workspace page may include [slack_mention_checks].
    These describe the latest failed channel check in each readable operator
    app opening, separate from the history, its count and its cursor.

    [/latest] returns the newest recorded outcomes by service and operation
    under the same scope as the timeline, without pagination or message bodies.

    In both scopes, [from_id] starts at an activity id, inclusive, and
    reads older receipts from that source. Keep it on the next request
    with [before]. It is mutually exclusive with [webhooks].
    [message_for] takes a single activity ID and no other selector. The
    same session and current Keeper read scope limit the one-row response.
    This fetches the masked text of a Slack or Discord record on demand.

    In each scope, [/decisions] lists tool settlements without arguments.
    [/answer] returns the canonical response kinds and selected choice IDs
    without free text or responder identity. A missing, open or withdrawn
    question has no recorded answer and returns 404.
    [external-activity/mine/calls] returns tool names, times, durations,
    outcomes and Task IDs for an owned Keeper. A [turn_ref] in place of a
    period selects the calls before applying the limit. The response still
    omits trace IDs and execution references. *)
