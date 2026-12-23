(** The patch that opens a Keeper to its Slack guests (RFC
    connector-requests-and-human-approval §3.9). *)

val open_path
  :  base_path:string
  -> zone:Authz_zone.t
  -> author:Authz_types.User_id.t
  -> Authz_types.Engine_name.t
  -> (unit, Slack_guest_routes.path_refusal) result
(** Sees that a patch wires the Keeper's guest path, before [author] lets a
    guest in.

    A patch that wires a guest jack of the Keeper is left as it is, on or off:
    whoever turned it off closed the Keeper to its guests, and letting one
    more in does not open it again. When there is none, the [connector-path]
    template is saved for the Keeper, turned on, under [connector-path-] and
    the Keeper's name, or a drawn id when that one is taken or is no patch id.
    An Operator Keeper's is an operator's patch, and a person's Keeper's
    belongs to that person. The right to let guests in is enough: whether the
    person may save patches is not asked.

    Nothing is saved, and the reason is logged, when a patch was refused: it
    may be the one that wires the path, with a reviewer the template would
    pass by. *)

val path_state
  :  base_path:string
  -> Authz_types.Engine_name.t
  -> Slack_guest_routes.path_state
(** How the Keeper's guest path stands by the patches on disk and the accounts
    now. A file that was refused is named when it may hold the path, or when
    it would keep {!open_path} from saving one. *)
