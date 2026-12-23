(** Move settings between servers
    (RFC a-servers-settings-move-in-one-file-and-arrive-switched-off, 7).

    - GET [/api/v1/settings/transfer/items]: every item, how many documents it
      holds now or why it cannot be exported, and whether its box starts
      ticked.
    - POST [/api/v1/settings/transfer/export] with [{"items": [...]}]: the
      settings file of those items.
    - POST [/api/v1/settings/transfer/preview] with [{"bundle": <file>}]: what
      an import of the file would do here, one row per document.

    - POST [/api/v1/settings/transfer/apply] with [{"bundle": <file>,
      "selected": [{"item", "name", "seen"}]}]: writes those documents, [seen]
      being the preview's, and answers what became of each.

    Each needs an Admin token. A response can hold confidential settings and is
    not cached. Only the last changes a setting. *)
val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
