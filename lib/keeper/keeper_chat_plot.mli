(** A file for a surface without a chart block. The output is built
    in memory. The numbered axes and legend reference the corresponding
    labels and values in [summary], including non-Latin names. No data
    is sent to a renderer or fetched from a URL. *)

type t = { png : string; summary : string }

val draw : Keeper_chat_blocks.chart_block -> (t, string) result
(** A caller keeps the source if the data cannot be shown faithfully
    at the available resolution. Call outside the event loop. *)
