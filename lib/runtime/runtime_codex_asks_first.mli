(** Whether one Codex candidate asks its pre-tool hook before every tool it
    runs.

    A candidate is one Codex executable driving one model over one
    connection. The answer is read from what a measuring run saw
    ({!type:observation}), never from a version string or a document.
    [docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md] §4.4 names the
    conditions. {!val:admit} judges the first nine and returns every one the
    observation breaks.

    This module only judges. It starts no process and reads no file: the
    measuring run fills the observation in, and the caller brings the
    global names of [exec] the operator recorded. Names are compared by
    equality only. *)

(** The observation, the refusals and their wording. *)
include module type of struct
  include Runtime_codex_asks_first_types
end

val calls_to_make : declared_tool list -> exec_view option -> (call_place * string) list
(** The calls a run under a hook that refuses everything, and one under a
    hook that lets the MASC tools through, each have to make once: every
    declared name that is not a session tool, from the top level, and every
    name [exec] lists, from inside it. A run under a broken hook makes some
    of these and no other. *)

(** The name the hook hears for one MASC tool. *)
type heard_tool =
  { tool : string (** The tool's own name, as MASC registered it. *)
  ; heard_as : string
  }

(** A candidate that met every condition {!val:admit} judges. Only
    {!val:admit} makes one. *)
type admitted

val heard_tools : admitted -> heard_tool list
(** One entry per measured MASC tool, in the order of [masc_tools]. The hook
    compares the name it is asked about with these by equality. *)

val admit
  :  recorded_exec_globals:string list
  -> observation
  -> (admitted, refusal list) result
(** Every broken condition, in the order of the checks; [Ok] when none.

    [recorded_exec_globals] is the set of global names of [exec] that was
    read and recorded for the installed Codex (RFC §3.4, §4.4). It is
    compared whole, as a set: a candidate whose [exec] has one name more or
    one fewer is refused, and the refusal names them. An empty set refuses
    every candidate that has [exec]: a candidate whose [exec] lists no
    global name is refused for that alone. *)
