(** The worker of the vst-phrase package. It shows the latest state that the
    native score companion wrote to its snapshot file. The host reads that file
    and sends it as a source; the worker opens nothing and loads no VST. *)

val observe : Addon_worker.source list -> (Yojson.Safe.t, string) result
(** One row per phrase and one coverage entry per source. A source with a kind
    of another package, or without a phrase, is not complete. A phrase whose
    state and evidence contradict each other refuses the whole observation: a
    render without its digests, an export at another place, a failed export that
    cites a file. *)

val server : unit -> Addon_worker.server
