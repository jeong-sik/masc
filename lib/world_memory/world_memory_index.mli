(** Writes the index: the Wiki pages, the published artifacts and the MCP
    resources that World Memory can name. *)

open World_memory_types

type input =
  { entry_id : string
  ; kind : index_entry_kind
  ; title : string
  ; uri : string
  ; summary : string
  ; facets : string list
  ; sha256 : string option
  }

val sync
  :  base_path:string
  -> now:float
  -> actor:string
  -> unread:string list
  -> input list
  -> (int * int * world_digest * bool, World_memory_db.error) result
(** Makes the index hold these entries and no others, in one transaction, and
    commits the digest. Also reconciles the derived search table against the
    complete shared inventory. A repair alone neither changes an authoritative
    entry nor advances its sequence or the digest revision. [unread]
    holds the entry ids whose source is there and did not open: their rows stay
    as they are. Returns how many entries were written and removed, the digest,
    and whether the digest changed. *)

val put
  :  base_path:string
  -> now:float
  -> actor:string
  -> input
  -> (index_entry, World_memory_db.error) result
(** Writes one entry. *)
