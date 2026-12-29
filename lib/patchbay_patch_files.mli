(** Shared serialization point for mutations of the patch directory. *)
val with_lock : config_root:string -> (unit -> 'a) -> ('a, string) result

(** After a new mention matches a list with no identity, establish the
    identity in the same file under the store lock. The caller must look up
    the path again. Does not accept an edited document or grant access. *)
val register_mentions
  :  config_root:string
  -> Patchbay_toml.patch_doc
  -> (unit, Patchbay_toml.cable_read_error) result
