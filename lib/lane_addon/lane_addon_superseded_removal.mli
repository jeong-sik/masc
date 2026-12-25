(** Which saved records of ended instances a newer instance replaces, and their removal (RFC-0497). *)

type superseded_reading = { root : string; eligible : string list; kept : string list }

val superseded_reading : config:Workspace.config -> (superseded_reading, string) result
(** Read once at server start: the store root, the superseded instances to
    delete, and every other readable binding's instance. One whole reading
    with the instances this process holds now, outside the configuration
    lock. A binding without an instance id is in neither list. The error is
    a store that cannot be listed. *)

val superseded_count :
  now:float -> held:Lane_addon_inventory.held ->
  Lane_addon_retained_binding.retained_reading -> Lane_addon_superseded.count

type superseded_removal = { bindings : string list; folders : Lane_addon_store.instance_folder list }

val no_removal : superseded_removal

val superseded_removal :
  held:Lane_addon_inventory.held -> folders:Lane_addon_store.instance_folder list ->
  reading:Lane_addon_retained_binding.retained_reading -> Lane_addon_superseded.count ->
  superseded_removal

val keep_owed_receipts :
  Lane_addon_instance.manager -> config:Workspace.config -> superseded_removal ->
  superseded_removal
(** Without the receipt folders of the acts that a schedule still owes. All
    receipt folders stay when those acts cannot be read. *)

val remove_superseded : Lane_addon_instance.manager -> superseded_removal -> unit
