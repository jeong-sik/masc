let id ~channel_id = "slack:channel:" ^ channel_id

let attention_key ~channel_id ~ts =
  Printf.sprintf "slack:%s:%s" (id ~channel_id) ts
