(** The check that a save runs over the tool cables of the enabled patches: the
    Rocq-extracted {!Tool_cable_laws.check} (RFC
    a-patch-chooses-what-sits-in-an-agent-core-hook §2.3). A tool cable carries a
    Keeper's tool calls from [out.tool_input] through a judge to [in.tool_run]. *)

type wired_keeper = { keeper : string; patch_id : string }
(** A Keeper that a cable names, and the patch whose cable it is. Two are the same
    when [keeper] is: one Keeper's calls are the same calls in every patch. *)

type law_judge = string * Patchbay_first_class.slug
(** A judge as the law names it: the id of the patch that declares it, and its id
    there. A cable names a judge of its own patch. *)

type refusal = (wired_keeper, law_judge) Tool_cable_laws.refusal

val check :
  (string * Patchbay_judges.judge list * Patchbay_signal.cable list) list ->
  refusal list
(** {!Tool_cable_laws.check} over every given patch at once: each entry is a patch
    id with its judges and cables. A cable from [keeper:<k>.out.tool_input] is a
    Keeper's tool input with the judge the cable names, and one to
    [keeper:<k>.in.tool_run] ends at a tool's run. Every other end is elsewhere. *)

val wired : patch_id:string -> Patchbay_signal.cable list -> wired_keeper list
(** The Keepers whose tool calls the cables take. *)

val judges_asked :
  patch_id:string -> Patchbay_signal.cable list -> Patchbay_first_class.slug list
(** The judges that the tool cables name. A patch can declare one that no cable
    names, and that one is asked about nothing. *)

val refused_keeper : refusal -> wired_keeper
(** The Keeper whose jack is plugged wrongly, in the patch of the cable. For
    [Tool_input_twice] that is the later of the two cables in the order {!check}
    was given the patches. *)

val refusal_to_string : refusal -> string
