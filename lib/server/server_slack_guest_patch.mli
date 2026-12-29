(** Checks the Keeper's connector path when issuing or redeeming an invitation.
    See [docs/guides/slack-keeper-app.ko.md] for the Rack settings. *)

val open_path
  :  base_path:string
  -> zone:Authz_zone.t
  -> author:Authz_types.User_id.t
  -> Authz_types.Engine_name.t
  -> (unit, Slack_guest_routes.path_refusal) result
(** Sees that a patch wires the Keeper's guest path, before [author] lets a
    guest in.

    An existing connector path stays as configured, on or off.
    An invitation cannot reopen a disabled path. When the Keeper has no
    path, the [connector-path] template is enabled under [connector-path-] and
    the Keeper's name, or a drawn id when that one is taken or is no patch id.
    An Operator Keeper's is an operator's patch, and a person's Keeper's
    belongs to that person. The right to let guests in is enough: whether the
    person may save patches is not asked. The save leaves an audit row with
    [author] ({!Patchbay_patch_audit}).

    Nothing is saved, and the reason is logged, when a patch was refused: it
    may be the one that wires the path, with a reviewer the template would
    pass by. *)

val path_state
  :  base_path:string
  -> Authz_types.Engine_name.t
  -> Slack_guest_routes.path_state
(** How the Keeper's guest path stands by the patches on disk and the accounts
    now. A file that was refused is named when it may hold the path, or when
    it would keep {!open_path} from saving one. An open path also says what
    its Keeper's rules hold for a person because of a guest, read as a turn
    reads them, and whether the answer cable names a reviewer. *)
