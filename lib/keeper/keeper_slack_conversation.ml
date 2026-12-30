let id ~channel_id = "slack:channel:" ^ channel_id

let attention_key ~channel_id ~ts =
  Printf.sprintf "slack:%s:%s" (id ~channel_id) ts

let event_id ~channel_id ~ts =
  Keeper_external_attention.event_id_of_dedupe_key (attention_key ~channel_id ~ts)
