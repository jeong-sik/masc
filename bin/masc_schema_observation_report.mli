(** [masc schema-observe]: writes what {!Schema_observation} recorded while a
    server ran. *)

val around
  :  mode:Schema_observation.mode
  -> directory:string
  -> (unit -> 'a)
  -> 'a
(** [around ~mode ~directory serve] creates [directory], which must not exist,
    records the schema work of [serve] and writes [directory/report.json] when
    it ends, also when it ends with an exception.

    When [serve] and the report both fail, the exception that leaves is: the
    one of [serve] if it is reserved ({!Llm_provider.Reserved_exn}) or an
    [EINTR], which the caller reads as an escape of the scheduler; the
    report's if that one is reserved; else both, combined. *)
