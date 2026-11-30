(* Which dashboard slice each pushed event type is delivered on.

   The server routes by it and rejects subscriptions to a slice outside its
   image.

   It lived in the WebSocket transport, and a reader that could not link the
   server library kept a copy instead. Two had:

     - the subscription acceptor's own slice list, which drifted from this one
       for a day after #27027 with nothing to catch it
     - the transport test's [mapped_sse_event_types], a hand-kept literal whose
       comment recorded that a new arm had to be added there too

   One table, read by both. The pairs are the definition: the slice
   names are its image rather than a second list, so a slice cannot be
   accepted that no event reaches. *)

type entry = {
  event_type : string;  (** the [type] field the server puts on the wire *)
  slice : string;  (** the subscription slice it is delivered on *)
}

(* "namespace_truth_snapshot" was delivered here alongside the canonical name
   while both were broadcast. Only one is now (#27664). *)
let execution_snapshot_type = "execution_snapshot"

let transport_health_snapshot_type = "transport_health_snapshot"

let entries =
  [
    { event_type = "project_snapshot"; slice = "namespace" };
    { event_type = execution_snapshot_type; slice = "execution" };
    { event_type = "operator_snapshot"; slice = "operator" };
    { event_type = "operator_digest"; slice = "operator" };
    { event_type = transport_health_snapshot_type; slice = "transport" };
    { event_type = "keeper_composite_changed"; slice = "composite" };
  ]

let entry_for event_type =
  List.find_opt (fun entry -> String.equal entry.event_type event_type) entries

let slice_for_sse_type event_type =
  Option.map (fun entry -> entry.slice) (entry_for event_type)

let slices = List.sort_uniq String.compare (List.map (fun entry -> entry.slice) entries)
let valid_slice slice = List.mem slice slices
