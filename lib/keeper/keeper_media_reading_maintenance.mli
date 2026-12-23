(** The {!Multimodal.Reference_sweep} of one keeper's stored media readings
    ({!Keeper_media_reading}), under [<masc_dir>/media-readings/<keeper>/].

    A stored reading is derived from an attachment that the canonical history
    keeps as a [Stored] reference, and its record name carries that
    reference's sha256. It stays useful while some durable record still holds
    the reference: a record is live when its digest is among the [Stored]
    digests of one complete scan of {!Tool_blob_maintenance}'s
    durable-consumer registry ({!Tool_blob_maintenance.live_references}). *)

type error = Multimodal.Reference_sweep.error
type report = Multimodal.Reference_sweep.report

val error_to_string : error -> string

val is_record_name : string -> bool
(** [<audio|document>-<64 lowercase hex>-<reading key>.json], the names
    {!Keeper_media_reading} writes. Other entries are left alone. *)

val keeper_dirs : masc_dir:string -> (string list, error) result
(** The per-keeper directories under [<masc_dir>/media-readings], sorted. An
    absent store is an empty list. *)

val run : live:Tool_blob_maintenance.live_references -> dir:string -> (report, error) result
(** Sweep one keeper directory against [live], one scan shared by every
    keeper directory of a pass. An absent [dir] is an empty report. *)
