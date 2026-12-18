let recall ~base_dir ~channel_id =
  Keeper_connector_names.recall ~base_dir ~connector:Channel_gate_slack_state.channel
    ~scope:Keeper_connector_names.Channel ~id:channel_id

(* Public first: the scope it needs ([channels:read]) is the one an app is
   more likely to hold. *)
let conversation_types = Slack_rest_client.[ Public_channel; Private_channel ]

let type_label = function
  | Slack_rest_client.Public_channel -> "public channels"
  | Slack_rest_client.Private_channel -> "private channels"

let learn ~base_dir ~app ~fetch_page =
  List.iter
    (fun types ->
       let rec read_from cursor =
         match fetch_page ~types ~cursor with
         | Error error ->
           Log.Keeper.warn "slack: %s could not read the names of its %s: %s" app
             (type_label types)
             (Format.asprintf "%a" Slack_rest_client.pp_error error)
         | Ok { Slack_rest_client.channels; next_cursor } ->
           Keeper_connector_names.remember_many ~base_dir
             ~connector:Channel_gate_slack_state.channel
             ~scope:Keeper_connector_names.Channel channels;
           (match next_cursor with
            | Some _ -> read_from next_cursor
            | None -> ())
       in
       read_from None)
    conversation_types
