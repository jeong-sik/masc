val release : string
(** The MASC release this shim was built from, for example ["0.33.0"]. Comes
    from [dune-project] through the generating rule in this directory, so a
    build never carries a version somebody forgot to stamp. It is for a person
    to read: every build between two releases has the number of the last one,
    so what the server compares is the source the shim was built from
    ({!Source_identity}).

    The protocol major stays in the probe's [version] field; this is a
    separate field, so {!Exec_ssh_protocol.major_of_probe} is untouched. *)

val suffix : string
(** A build discriminator appended to the probe's version string (for
    example ["+a1b2c3d4"]). Empty for an in-repo build; the static build
    script stamps the committing sha here, so two artifacts of the same
    protocol are distinguishable through the probe. The numeric prefix
    still carries the major: [{!Exec_ssh_protocol.major_of_probe}] parses
    "3.0.0+anything" as 3. *)
