(** The rows of a turn that is running and of a message the server has not recorded yet. *)

val build_stream_rows : theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> keeper_name:string -> width:int -> Masc_tui_store.Chat_transcript.stream_projection -> Keeper_transcript_rows.transcript_row list

val build_pending_tx_rows : theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> keeper:string -> width:int -> Masc_tui_store.Chat_transcript.pending_tx_projection list -> Keeper_transcript_rows.transcript_row list

val build_active_turn_rows : theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> keeper:string -> width:int -> Masc_tui_protocol.Wire_keeper_turns.active_turn -> Keeper_transcript_rows.transcript_row list
