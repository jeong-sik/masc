(* A schedule names a result destination. Other routed stimuli name a
   channel. Only these typed paths carry private continuation metadata. *)
let project_at path json =
  let project = Keeper_continuation_channel.public_yojson_at in
  json
  |> project (path @ [ "payload"; "channel" ])
  |> project (path @ [ "payload"; "result_delivery" ])
;;

let stimulus source = project_at [] (Keeper_event_queue.stimulus_to_yojson source)
