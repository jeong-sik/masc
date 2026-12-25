(** The path of a Keeper's tool calls through the patches (RFC
    a-patch-chooses-what-sits-in-an-agent-core-hook §2.3).

    The engine routes no event through the tool jacks. For each call that
    reaches the Gate, the host reads the patches and follows the one cable
    out of the Keeper's [out.tool_input]. *)

type t = {
  patch : Patchbay_toml.patch_doc;  (** The enabled patch that holds it. *)
  cable : Patchbay_signal.cable;
  judge : Patchbay_judges.judge;
      (** The judge of the same patch that the cable's [judge] line names. *)
  takes : Outside_text_laws.effect_kind list;
      (** The kinds of call it is for. A cable without a filter is for every
          kind a rule may name. *)
}

val read :
  config_root:string ->
  keeper_name:string ->
  does:Outside_text_laws.effect_kind ->
  (t option, unit) result
(** The cable out of [keeper:<keeper_name>.out.tool_input], whether or not it
    takes calls that do [does]. The enabled patches of a scan hold at most one,
    and its judge is declared in its patch
    ([the_check_passes_exactly_the_sound_cables] of [proofs/tool_cable]).

    [Ok None] is a known absence, and the answer for a kind no cable can name.
    [Error ()] if the scan cannot rule out a refused cable that takes such a
    call. A refused cable counts for the Keeper of a tool jack at either end.
    One without a readable end counts for every Keeper, and so does a file that
    is no TOML: nothing there tells whose cable it was to be. One whose only
    readable end is another jack counts for nobody. Blocking. *)

val may_judge : config_root:string -> keeper_name:string -> bool
(** Whether an enabled patch wires this Keeper's tool calls to a judge, or a
    scan cannot rule it out. For what the host settles before there is a call,
    whatever kinds the cable takes. Blocking. *)

val event :
  keeper_name:string ->
  call_id:string ->
  tool_name:string ->
  does:Outside_text_laws.effect_kind ->
  Patchbay_signal.trigger_envelope
(** What the passage record calls one judged call. Its id and its subject are
    [call_id]. It names the tool and the kind of call, and holds nothing of
    the arguments. *)
