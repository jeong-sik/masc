(** What a hub event is about (RFC keeper-events-reach-their-readers D1).

    The hub gives a [Workspace] event to every session its target reaches.
    It gives a [Keeper] or [Operators] event only to the sessions whose reader
    function, supplied when they registered, admits that topic. *)

type t =
  | Workspace  (** The workspace as a whole: rosters, gates, tasks, the board. *)
  | Keeper of Authz_types.Engine_name.t
      (** One Keeper, named by its installation-wide engine name. *)
  | Operators  (** The operator view, which carries many Keepers at once. *)
