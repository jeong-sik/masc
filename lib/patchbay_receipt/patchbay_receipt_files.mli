(** The receipt files of one kind of Patchbay request. A request id is a prefix
    and 64 lowercase hex characters, and its receipt is
    [<masc_dir>/patchbay/<noun>-receipts/<64-hex>.json], so the file name never
    holds the [':'] of the prefix. *)

module type Kind = sig
  val noun : string
  (** ["addon"], ["fusion"]: names the directory, and the kind in messages. *)

  val request_id_prefix : string
end

module Make (_ : Kind) : sig
  val hex_digest_of_request_id : string -> (string, string) result
  (** The 64 hex characters of a well-formed request id, which are the stem of
      its receipt file. *)

  val receipts_dir : masc_dir:string -> string

  val receipt_path :
    masc_dir:string -> request_id:string -> (string, string) result

  val receipt_files : masc_dir:string -> ((string * string) list, string) result
  (** The name of every receipt file with the request id it stands for, sorted
      by name. Hidden files and the temporaries of an atomic write are left
      out. A missing directory is an empty list. *)
end
