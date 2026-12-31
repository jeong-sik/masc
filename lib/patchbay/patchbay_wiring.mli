(** Every wiring law that the enabled patches keep together: those of walks and
    connector paths ({!Patchbay_walks}) and those of tool cables
    ({!Patchbay_tool_cables}). *)

type patch = {
  patch_id : string;
  walks : Patchbay_walks.walk list;
  judges : Patchbay_judges.judge list;
  utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list;
  cables : Patchbay_signal.cable list;
}

type refusal =
  | Walk_law of Patchbay_walks.refusal
  | Tool_cable_law of Patchbay_tool_cables.refusal

val check : is_operator_keeper:(string -> bool) -> patch list -> refusal list
(** Every refusal of the enabled patches: first of {!Patchbay_walks.check}, then of
    {!Patchbay_tool_cables.check}. No refusal is a sound wiring. *)

val check_written : patch list -> refusal list
(** {!check} with each walk's host taken as an operator Keeper: the laws a patch
    file breaks by what is written in it. A patch that breaks one on its own
    is out before the others are checked together, so a scan or a save refuses
    no sound patch on its account. What such a patch may concern does not go
    past it ({!Patchbay_toml.scan_for_cable}). Whether a walk's host is an
    operator Keeper is not written there, and a Keeper can stop being one while
    the file stays as it is. A save decides it for the patch it writes
    ({!check}), and each run of the walk decides it again. *)

val refused_patch : refusal -> string
(** The id of the patch the refusal is about: the one whose walk it names, or
    whose cable names the Keeper. When two cables take the same writer in
    one direction, or the same tool effect, this names the later patch
    in the order {!check} was given the patches. *)

val refusal_to_string : refusal -> string
