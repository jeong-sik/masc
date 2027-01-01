(** Move settings between servers
    (RFC a-servers-settings-move-in-one-file, 7).

    - GET [/api/v1/settings/transfer/items]: every item, how many documents it
      holds now or why it cannot be exported.
    - POST [/api/v1/settings/transfer/export] with [{"items": [...]}]: the
      settings file of those items.
    - POST [/api/v1/settings/transfer/preview] with [{"bundle": <file>}]: what
      an import of the file would do here, one row per document.

    - POST [/api/v1/settings/transfer/apply] with [{"bundle": <file>,
      "selected": [{"item", "name", "seen"}]}]: writes those documents, [seen]
      being the preview's, and answers what became of each.

    - POST [/api/v1/settings/workflow/export] with [{"items": [...]}]: editable
      operator workflow TOML without schedule messages or return channels.
    - POST [/api/v1/settings/workflow/draft] with [patch], [wake] and
      [schedules] of [{id, keeper}]: a new patch and its recurring wakes.
    - POST [/api/v1/settings/workflow/preview] with [{"toml": "..."}] and
      [/api/v1/settings/workflow/apply] with the same TOML and [selected].

    Each needs an Admin token. A response can hold confidential settings and is
    not cached. Only apply operations change settings. *)
val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
