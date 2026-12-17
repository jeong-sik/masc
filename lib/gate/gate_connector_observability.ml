(** Outcome vocabularies every chat connector reports, and their metric
    labels.

    Slack and Discord write to different counters but tag them with the same
    [outcome] values. Keeping one declaration means adding a constructor
    breaks the label function once, for every connector, instead of leaving
    the second one to be noticed by hand. What stays per-connector is what
    genuinely differs: the gateway event vocabulary, and Discord's reconnect
    types.

    Closed sums so a new outcome forces a label decision at compile time. *)

type gateway_route =
  | Control
  | Triggered
  | Ambient

type inbound_outcome =
  | Dropped_unbound
  | Dispatch_unavailable
  | Gate_error
  | Empty_reply
  | Reply_sent
  | Reply_send_error
  | Receipt_reacted
  | Receipt_reaction_error
  | Turn_state_reacted
  | Turn_state_reaction_error
  | Dropped_keeper_has_own_app

type ambient_outcome =
  | Ambient_recorded
  | Ambient_binding_store_error
  | Ambient_dropped_unbound
  | Ambient_dropped_empty
  | Ambient_dropped_too_long
  | Ambient_ignored_by_binding
  | Ambient_recorded_passive
  | Ambient_record_failed
  | Ambient_recorded_reaction

type reply_outcome =
  | Reply_empty
  | Reply_send_ok
  | Reply_send_failed

let gateway_route_label = function
  | Control -> "control"
  | Triggered -> "triggered"
  | Ambient -> "ambient"

let inbound_outcome_label = function
  | Dropped_unbound -> "dropped_unbound"
  | Dispatch_unavailable -> "dispatch_unavailable"
  | Gate_error -> "gate_error"
  | Empty_reply -> "empty_reply"
  | Reply_sent -> "reply_sent"
  | Reply_send_error -> "reply_send_error"
  | Receipt_reacted -> "receipt_reacted"
  | Receipt_reaction_error -> "receipt_reaction_error"
  | Turn_state_reacted -> "turn_state_reacted"
  | Turn_state_reaction_error -> "turn_state_reaction_error"
  | Dropped_keeper_has_own_app -> "dropped_keeper_has_own_app"

let ambient_outcome_label = function
  | Ambient_recorded -> "recorded"
  | Ambient_binding_store_error -> "binding_store_error"
  | Ambient_dropped_unbound -> "dropped_unbound"
  | Ambient_dropped_empty -> "dropped_empty"
  | Ambient_dropped_too_long -> "dropped_too_long"
  | Ambient_ignored_by_binding -> "ignored_by_binding"
  | Ambient_recorded_passive -> "recorded_passive"
  | Ambient_record_failed -> "record_failed"
  | Ambient_recorded_reaction -> "recorded_reaction"

let reply_outcome_label = function
  | Reply_empty -> "empty"
  | Reply_send_ok -> "sent"
  | Reply_send_failed -> "send_error"
