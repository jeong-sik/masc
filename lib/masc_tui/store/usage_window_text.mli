(** Short text for a provider usage window, shared by the Quotas screen and the
    account overlay's operator accounts. *)

open Masc_tui_protocol

val compact_label : Wire_runtime.usage_window_kind -> string
(** ["5h"], ["7d"], ["30m"], or a provider label cut to six columns. *)

val used_pct : Wire_runtime.usage_window -> float option
(** The used share in [0, 100] for a fraction or percent window; [None] for a
    balance, a dollar amount, an unlimited or overage credit, or a retracted
    credit. *)

val format_used_pct : float -> string
(** Show a used percentage without rounding a partially used window to
    empty or exhausted. *)
