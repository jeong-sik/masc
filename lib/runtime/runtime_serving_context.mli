(** Observe the selected local model's serving window, never its architectural
    maximum. Only [load=true] may preload the selected Ollama model. *)
type source = Running_model | Configured_model | Serving_endpoint | Not_reported
type observation = {
  model : string;
  context : int option;
  source : source;
  tools : bool option;
  (** Declared by the selected model's capabilities or supported parameters.
      A template that explicitly cannot take tools rules them out. Template
      support alone does not demonstrate that the model supports tools. *)
  supports_image_input : bool option;
  (** [None] means the selected endpoint did not declare image input support.
      A reported Ollama capabilities list declares [Some false] without [vision]. *)
}
val observe : sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  Runtime_model_discovery.connection -> model:string -> load:bool ->
  (Yojson.Safe.t, Runtime_model_discovery.error) result
(** Reports the resolved [protocol] together with the serving observations so
    consumers need not infer the protocol from a service's name. *)
