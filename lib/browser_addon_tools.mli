type read_mode =
  [ `Text
  | `Html
  | `Elements
  | `Scene
  | `Regions
  | `Snapshot
  | `Screenshot
  | `Downloads
  | `Cookies
  | `Network
  | `Console
  | `Dialog
  ]
[@@deriving enumerate]

val read_mode_to_string : read_mode -> string

(** Commit a [scene] or [regions] read result as a durable observation receipt.
    Non-scene reads pass through unchanged. *)
val retain_read_result :
  base_path:string ->
  tool_name:string ->
  start_time:Tool_timing.started ->
  Yojson.Safe.t ->
  Tool_result.result ->
  Tool_result.result

val workflow_addresses : Yojson.Safe.t -> string list
(** {!Browser_lane.Native_workflow.addresses} of [masc_browser_interact]
    arguments that ask for a workflow. Empty for every other action, and for a
    workflow that does not parse: {!handle} refuses it before the browser. *)

(** Existing public browser tools on the installation's advertised command.
    Arguments cannot select an installation or supply caller authority. Each
    call retains one original host; failures never replay or use builtin queues. *)
val handle :
  ?upload_paths:string list ->
  config:Workspace.config -> access:Lane_addon_sources.access ->
  principal:Lane_addon_call_context.principal -> reserved:string list ->
  keeper_name:string option -> tool:Browser_capabilities.tool ->
  tool_name:string -> start_time:Tool_timing.started -> Yojson.Safe.t ->
  Tool_result.result * Attachment_store.meta list
(** A Keeper's call that names no browser goes to the Space of the Keeper's own
    name, which is opened first when it is not open
    (RFC-a-keeper-keeps-its-browser-space 3.1): the tab list, a text or element
    read of the active tab, and [open_tab]. When it does not open, no browser
    command is sent and the failure says which Space it was. The receipt gives
    [own_space] as the reason of its [browserSelection]. For every other
    [principal] the host chooses the browser ({!Browser_addon_host.issue}).

    An [open_space] receipt reports the resolved [profile] and whether it
    came from an already attached installation serving that name, the
    caller or an operator declaration. A Space can outlive the attachment.
    [spaceIsolatesSiteData] describes the Space boundary alone. It says
    nothing about which sites are signed in or which account is active.

    A Keeper's screenshot is persisted to its workspace, and the attachment
    it was stored as comes back beside the result; every other call stores
    none. With [keeper_name=None]
    the checked PNG is an image block of the result; it is never persisted
    for an arbitrary owner.
    Scene retention and result manifests remain the verified caller's existing
    responsibility. Explicit live [mode=dialog] uses the existing Page_context
    route, admitted only by a transport serving native dialog reads.
    [upload_paths] comes only from the host's staged-file
    authority, never the tool body. The bundled owned-Gecko path copies them into
    a one-use worker lease before invoking the ordinary exported tool/hooks.
    Other backends must support their own scoped transfer before admission. *)
