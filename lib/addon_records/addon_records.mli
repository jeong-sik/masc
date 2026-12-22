(** What add-on workers that read the workspace's records share: the grants
    a session reads, the pin of each record it can cite, the reads put back
    together, where reading goes next, and the append-only log and kept
    bodies in the package's state folder. Its log lines, body files and
    digests keep the byte form the 0.6.x Python quiz worker wrote. A package
    keeps its own events,
    sessions and rows. *)

module Errors = Addon_records_errors
module Json = Addon_records_json
module Field = Addon_records_field
module Pin = Addon_records_pin
module Grant = Addon_records_grant
module Source = Addon_records_source
module Request = Addon_records_request
module Material = Addon_records_material
module Read_result = Addon_records_read_result
module Read = Addon_records_read
module Writes = Addon_records_writes
module Log = Addon_records_log
module Blobs = Addon_records_blobs
module Pages = Addon_records_pages

val traverse : ('a -> ('b, 'e) result) -> 'a list -> ('b list, 'e) result
(** Read items in order and stop at the first error. *)
