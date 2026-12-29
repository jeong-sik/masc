(** What a hub event is about (RFC keeper-events-reach-their-readers D1).

    The hub gives a [Workspace] event to every session its target reaches.
    Every other event requires the session's reader function, supplied at
    registration, to admit that topic at delivery. *)

type t =
  | Workspace  (** The workspace as a whole: rosters, gates, tasks, the board. *)
  | State_readers  (** Activity visible only to current [CanReadState] readers. *)
  | Keeper of Authz_types.Engine_name.t
      (** One Keeper, named by its installation-wide engine name. *)
  | Operators  (** The operator view, which carries many Keepers at once. *)
