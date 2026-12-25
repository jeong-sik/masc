(** The body of a {!Authz_records.Subject.t}, as every record that names a
    subject holds it: [{"type":"invite","id":"invite-1"}] or
    [{"type":"principal","principal":{"type":"human","id":"alice"}}].

    The labels are on disk, and renaming one orphans every record written with
    it. They are those of {!Authz_external_store} and
    {!Authz_record.principal_text}; [test_authz_cancel_event] checks that the
    two write the same bytes for every subject. *)

(** The error cannot come from a subject. It is returned because
    {!Authz_body.t} can only be made through functions that check. *)
val to_body : Authz_records.Subject.t -> (Authz_body.t, Authz_body.error) result

(** [None] when the body is not one of the shapes above. *)
val of_body : Authz_body.t -> Authz_records.Subject.t option
