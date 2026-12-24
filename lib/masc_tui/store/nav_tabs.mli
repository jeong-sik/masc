(** Steps between the tabs of a workspace and between open documents. *)

open Masc_tui_keymap

val cycle_knowledge_doc_tab :
  Keymap.cycle_dir -> Model.t -> Model.t * Cmd.t list
(** Cycle the active open document tab on [Knowledge_wiki] or
    [Knowledge_artifacts], synchronizing selection and fetching page or
    artifact details when the active document changes. *)

val close_knowledge_doc_tab : Model.t -> Model.t * Cmd.t list
(** Close the active open document tab on [Knowledge_wiki] or
    [Knowledge_artifacts], activating its deterministic neighbor fallback when
    present, clamping detail scroll, and fetching detail when the active
    document changes. *)

val cycle_sub_tab : Model.t -> Keymap.cycle_dir -> Model.t * Cmd.t list
