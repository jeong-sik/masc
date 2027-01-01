(** Observe the selected local model's serving window, never its architectural
    maximum. Only [load=true] may preload the selected Ollama model. *)
type props_problem = Http_status of int | No_response | Unexpected_page

type source =
  | Running_model
  | Configured_model
  | Serving_endpoint
  | Not_reported
  | Props_unavailable of props_problem
      (** Failure of the optional properties page. The current model list
          named the model and a window. No serving window has been observed. *)
type observation = {
  model : string;
  context : int option;
  listed_window : int option;
  (** The selected model's listed limit, distinct from a serving observation. *)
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
(** Reports the resolved [protocol] together with the serving observations.
    For OpenAI-compatible servers the selected model must appear exactly once.
    Server-wide template and window information is used only for a single model. *)
