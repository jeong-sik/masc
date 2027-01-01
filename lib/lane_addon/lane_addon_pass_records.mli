(** What one configuration pass asks of the saved records of past instances.

    A store keeps a record for every instance that ended, hundreds of them, and
    a pass asks about each declaration in turn. So the records are gone through
    once, on the thread that read them, and the owner domain is handed what is
    left to decide. *)

type record = Lane_addon_retained_binding.configuration_owner * Lane_addon_retained_binding.retained_binding
(** The declaration a readable record names, and the record. *)

type t = {
  removal : Lane_addon_superseded_removal.superseded_removal;
  faults : Lane_addon_retained_binding.retained_fault list;
  runtimes : Lane_addon_types.runtime list;
      (** The container runtimes the past records ran on, each once. *)
  unfinished : record list;
      (** The past records that are not detached, in the order of the reading. *)
  past : record list Map.Make (String).t;
      (** Every past record under the id of its declaration, detached ones
          included, in the order of the reading. *)
  ran : record list;
      (** The records of the instances this process ran at the reading. They
          are in none of the lists above. *)
  beside : Lane_addon_inventory.String_set.t;
      (** The instances this process ran when the reading began, and those
          whose cleanup it was running when the reading began or ended. *)
}

val none : t

val runtime_of_record : record -> Lane_addon_types.runtime option
(** The container runtime the record's worker ran on. [None] is a native
    worker, or a package whose runtime cannot be read. *)

val read :
  Lane_addon_instance.manager -> folders:Lane_addon_store.instance_folder list ->
  (Lane_addon_superseded.count * t, string) result
(** Reads the store. [folders] were listed before this call
    ({!Lane_addon_superseded_removal.superseded_removal}). [Error] is a store
    that cannot be listed. *)

val of_declaration : Lane_addon_instance.manager -> t -> string -> record list
(** The records under one declaration id of the instances this process does not
    run now. One that ran at the reading and has ended since is among them: who
    may read what it leaves is in its record, though its state is an old one. *)

val ended_beside : Lane_addon_instance.manager -> t -> string -> bool
(** Whether the worker or the cleanup of this instance ended while the store
    was read or since. Its record may then hold a state from before that end, and
    cleaning it up again would write that state over the outcome. The next
    pass reads the outcome. *)
