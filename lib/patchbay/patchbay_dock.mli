(** Docks a module or a cable onto a patch document with {!Patchbay_drop},
    and writes the result back as a document.

    One call is one drop. Nothing is kept between calls and nothing is stored:
    the caller sends the drop again with an answer for every question it was
    shown, defaults included.

    @stability Evolving *)

(** The names outside the patch that a docked module may bind to. *)
type catalog =
  { addons : Patchbay_drop_board.addon_catalog_entry list
  ; keepers : string list
  ; groups : Patchbay_first_class.slug list
  ; goals : string list
  ; fusions : Patchbay_first_class.slug list
  ; sub_boards : Patchbay_first_class.slug list
  ; schedules : string list
  ; tools : string list
  }

(** The patch as {!Patchbay_drop} reads it. [peers] are the other
    patches whose cables take part in the cycle check. *)
val context :
  is_admin:bool ->
  catalog:catalog ->
  peers:Patchbay_toml.patch_doc list ->
  Patchbay_toml.patch_doc ->
  Patchbay_drop_board.patch_context

(** Whether each of [targets] takes [subject], in the order given. A drag
    latches only onto the targets that answer [Ok]. *)
val check_targets :
  is_admin:bool ->
  catalog:catalog ->
  peers:Patchbay_toml.patch_doc list ->
  subject:Patchbay_drop_board.drag_subject ->
  targets:Patchbay_drop_board.snap_target list ->
  Patchbay_toml.patch_doc ->
  (unit, Patchbay_drop_board.refusal_reason) result list

type outcome =
  | Docked of
      { doc : Patchbay_toml.patch_doc
      ; focus : Patchbay_first_class.module_addr option
      }
      (** The document after the drop. It is not stored. *)
  | Needs_answers of
      { questions : Patchbay_drop_intake.intake_question list
      ; rejected : Patchbay_drop.rejection option
      }
      (** The drop is allowed and waits on [questions]. *)
  | Refused of Patchbay_drop_board.refusal_reason
      (** The target does not take this subject. *)

(** Drops [subject] on [target].

    A new cable from [out.owner_mention] takes its [when] filter from an
    explicit channel selection. Other new cables start with [any]. A cable
    spliced in two keeps the old cable's filter and gate on the half that
    leaves the same jack, so the splice does not widen when it fires.

    [Error] when the resulting document is one {!Patchbay_toml.parse_toml}
    would refuse: the drop is then not applied. *)
val dock :
  is_admin:bool ->
  catalog:catalog ->
  peers:Patchbay_toml.patch_doc list ->
  subject:Patchbay_drop_board.drag_subject ->
  target:Patchbay_drop_board.snap_target ->
  answers:(string * Patchbay_drop_intake.intake_answer) list ->
  Patchbay_toml.patch_doc ->
  (outcome, string) result
