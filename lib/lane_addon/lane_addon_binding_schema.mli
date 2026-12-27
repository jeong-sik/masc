(** Check the schema when the host reads a package manifest. A top-level
    string property can declare [format] as [iana-time-zone]. *)
val validate_schema : Yojson.Safe.t -> (unit, string) result

(** Check the binding before saving or attaching, against a schema that
    {!validate_schema} accepted. Time zones must be readable from the host's
    zone files. The diagnostic names the field and omits the value and
    filesystem paths. *)
val validate : schema:Yojson.Safe.t -> Yojson.Safe.t -> (unit, string) result
