(** Editing an Excel attachment in an ONLYOFFICE server at another host.

    - [GET /api/v1/office-editor] ([CanReadState]): whether an editor is set up,
      [{ "state": "not_set_up" }], [{ "state": "ready", "editor": <address> }] or
      [{ "state": "misconfigured", "detail": <sentence> }].
    - [POST /api/v1/office-editor/edits/<sha256>] ([CanBroadcast], and the right to
      read the attachment): starts an edit of a workbook that {!opens_for_editing}
      and returns its [ticket], the [editor] and the signed [configuration] to
      open it with.
    - [POST /api/v1/office-editor/trials/<sha256>] (as for [edits]): has the
      editor save that workbook with nothing changed and tells what it lost, as
      [{ "features": [{ "feature", "had", "lost", "examples" }], "gone": [...] }]
      ({!Document_renderer.workbook_losses}).
    - [GET /api/v1/office-editor/saves/<ticket>] ([CanReadState]):
      {!Office_edit_saves.t} as [{ "being_edited": <bool>, "closings": <int>,
      "saves": [...] }]. A save has the fields of {!Office_edit_saves.save_fields},
      and the new [attachment] or the [attachment_error] that keeps it from being
      shown.
    - [GET /api/v1/office-editor/documents/<ticket>]: the workbook, for the
      editor's server alone.
    - [GET /api/v1/office-editor/trials/<name>.docbuilder] and [<name>.xlsx]: the
      script and the workbook of a trial that runs now, for the editor's server.
    - [POST /api/v1/office-editor/saves/<ticket>]: what the editor's server says
      about the edit. A save becomes a new attachment; the original stays.

    The last three check that server's signature themselves. It does not sign its
    request for the workbook of a trial; the secret name in that address stands
    for the signature ({!Office_editor.Trial}). *)

type connected =
  { editor : Public_base_url.t
  ; masc : Public_base_url.t
  ; secret : Office_editor.Secret.t
  }

type connection =
  | Not_set_up
  | Connected of connected
  | Misconfigured of string

val connection : base_path:string -> connection
(** Read from the settings and the secret's file at each call, so what is saved
    there holds at the next request. *)

val editor_for_dashboard : unit -> Public_base_url.t option
(** The editor the dashboard of this request may frame: the address that is set
    up, unless it would receive the dashboard's cookies. The secret does not
    decide it, so a dashboard that is open needs no reload once that is right. *)

val opens_for_editing : Attachment_store.meta -> (unit, Httpun.Status.t * string) result
(** An [.xlsx] that every member can read. The edited copy is read by every
    member, so a file kept for a few of them does not open. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
