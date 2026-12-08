(** Docks a module or a cable onto a patch document with
    {!Patchbay_sticky_dock}, and writes the result back as a document.

    One call is one drop. Nothing is kept between calls and nothing is stored:
    the caller sends the drop again with an answer for every question it was
    shown, defaults included.

    @stability Evolving *)

(** The names outside the patch that a docked module may bind to. *)
type catalog =
  { addons : Patchbay_sticky_dock.addon_catalog_entry list
  ; keepers : string list
  ; groups : Patchbay_first_class.slug list
  ; goals : string list
  ; fusions : Patchbay_first_class.slug list
  ; sub_boards : Patchbay_first_class.slug list
  ; schedules : string list
  ; tools : string list
  }

(** The patch as {!Patchbay_sticky_dock} reads it. [peers] are the other
    patches whose cables take part in the cycle check. *)
val context :
  is_admin:bool ->
  catalog:catalog ->
  peers:Patchbay_toml.patch_doc list ->
  Patchbay_toml.patch_doc ->
  Patchbay_sticky_dock.patch_context

(** Whether each of [targets] takes [subject], in the order given. A drag
    latches only onto the targets that answer [Ok]. *)
val check_targets :
  is_admin:bool ->
  catalog:catalog ->
  peers:Patchbay_toml.patch_doc list ->
  subject:Patchbay_sticky_dock.drag_subject ->
  targets:Patchbay_sticky_dock.snap_target list ->
  Patchbay_toml.patch_doc ->
  (unit, Patchbay_sticky_dock.refusal_reason) result list

(** Why the answers sent with a drop did not dock it. *)
type rejection =
  | Answer_missing of string  (** The [field_id] of a question left open. *)
  | Answer_invalid of
      { field_id : string
      ; detail : string
      }
  | Answers_refused of Patchbay_sticky_dock.refusal_reason
      (** The answers name a drop the patch does not take. *)

val rejection_to_string : rejection -> string

type outcome =
  | Docked of
      { doc : Patchbay_toml.patch_doc
      ; focus : Patchbay_first_class.module_addr option
      }
      (** The document after the drop. It is not stored. *)
  | Needs_answers of
      { questions : Patchbay_sticky_dock.intake_question list
      ; rejected : rejection option
      }
      (** The drop is allowed and waits on [questions]. [rejected] says why the
          answers sent with this call were not enough; it is [None] when none
          were sent. [questions] can be longer than the list the answers were
          written for: answers that close a loop add the questions about how
          the loop wakes. *)
  | Refused of Patchbay_sticky_dock.refusal_reason
      (** The target does not take this subject. *)

(** Drops [subject] on [target].

    A cable the drop adds starts with no [when] filter and no gate. A cable
    spliced in two keeps the old cable's filter and gate on the half that
    leaves the same jack, so the splice does not widen when it fires.

    [Error] when the resulting document is one {!Patchbay_toml.parse_toml}
    would refuse: the drop is then not applied. *)
val dock :
  is_admin:bool ->
  catalog:catalog ->
  peers:Patchbay_toml.patch_doc list ->
  subject:Patchbay_sticky_dock.drag_subject ->
  target:Patchbay_sticky_dock.snap_target ->
  answers:(string * Patchbay_sticky_dock.intake_answer) list ->
  Patchbay_toml.patch_doc ->
  (outcome, string) result
