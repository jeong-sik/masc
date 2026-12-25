(** What the conversation says for one step of an approval. *)

open Masc_tui_core
open Masc_tui_protocol

val line : Wire_chat_history.approval_step -> Say.t
(** The step, the tool whose call was asked about, and on the request what the
    call does. *)
