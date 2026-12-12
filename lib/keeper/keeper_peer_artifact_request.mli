type t =
  | Storage_list
  | Host_list of Keeper_host_exchange.location
  | To_host of { folder : Keeper_host_exchange.location; path : string; name : string }
  | From_host of
      { folder : Keeper_host_exchange.location
      ; path : string
      ; name : string
      ; digest : Keeper_peer_artifact_ref.t option
      }
  | Export of { path : string }
  | Materialize of {
      path : string;
      artifact : Keeper_peer_artifact_ref.t;
    }

val of_json : Yojson.Safe.t -> (t, string) result
(** Decode the request shape shared by the peer-artifact handler and its
    durable file-change projection. *)
