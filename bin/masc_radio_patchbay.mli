(** Private station-side endpoint for a radio package's two host tools.
    It reads one [tool, arguments] pair per line and returns an MCP tool
    result. There is no direct call to a model or a Keeper. *)

val main : string list -> int
(** The arguments after [radio-patchbay]. Only the owning station gives
    this process access to its records. *)
